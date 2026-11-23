"""Regression tests for mileage evidence, tax reporting and local API boundaries.

All records are synthetic; tests use disposable SQLite databases and loopback.
Run: python -m unittest discover -s tests -v
"""
import datetime as dt
import http.client
import io
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
from contextlib import closing
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import server


class MileageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.http = server.ThreadingHTTPServer(("127.0.0.1",0),server.Handler)
        cls.thread = threading.Thread(target=cls.http.serve_forever,daemon=True)
        cls.thread.start()
        cls.port = cls.http.server_port

    @classmethod
    def tearDownClass(cls):
        cls.http.shutdown()
        cls.http.server_close()
        cls.thread.join()

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.old_db,self.old_pdf = server.DB_PATH,server.PDF_DIR
        server.DB_PATH = os.path.join(self.directory.name,"mileage.db")
        server.PDF_DIR = os.path.join(self.directory.name,"pdfs")
        server.init_db()
        self.now = time.time()-100

    def tearDown(self):
        server.DB_PATH,server.PDF_DIR = self.old_db,self.old_pdf
        self.directory.cleanup()

    def request(self,path,body=None,headers=None,raw=None):
        conn = http.client.HTTPConnection("127.0.0.1",self.port,timeout=10)
        data = raw if raw is not None else json.dumps(body).encode() if body is not None else None
        hdrs = {"Content-Type":"application/json"} if data is not None else {}
        hdrs.update(headers or {})
        conn.request("POST" if data is not None else "GET",path,data,hdrs)
        response = conn.getresponse()
        payload = response.read()
        kind = response.getheader("Content-Type", "")
        result = json.loads(payload) if "application/json" in kind else payload
        status = response.status
        conn.close()
        return status,result

    def manual(self,**override):
        body = {"date":"2026-06-30","start_mi":100,"end_mi":110,"label":"Uber",
                "notes":"Rideshare passengers","start_place":"Visalia","end_place":"Tulare",
                "timezone":"America/Los_Angeles","request_id":"manual-test"}
        body.update(override)
        status,result = self.request("/api/trips",body)
        self.assertEqual(200,status,result)
        return result["trip"]

    def insert_gps(self,start,end,miles=10,**override):
        values = {"start_ts":start,"end_ts":end,"start_m":0,"end_m":miles/server.MI_PER_M,
                  "label":"Uber","notes":"Rideshare passengers","source":"gps","reviewed":1,
                  "start_place":"Visalia","end_place":"Tulare","timezone":"America/Los_Angeles"}
        values.update(override)
        with server.db() as c:
            cur = c.execute("INSERT INTO shifts("+",".join(values)+") VALUES("+",".join("?" for _ in values)+")",list(values.values()))
            return cur.lastrowid

    def report(self,**override):
        qs = {"from":["2026-01-01"],"to":["2026-12-31"],"timezone":["America/Los_Angeles"]}
        qs.update({k:[v] for k,v in override.items()})
        return server.report_data(qs)

    def test_defaults_are_private_and_do_not_infer_business(self):
        status,state = self.request("/api/state?timezone=America%2FLos_Angeles")
        self.assertEqual(200,status)
        self.assertFalse(state["auto_detect"])
        self.assertFalse(state["geocode_enabled"])
        self.assertTrue(state["auto_rate"])
        self.assertEqual("127.0.0.1",server.HOST)

    def test_service_worker_shell_can_be_fetched_completely(self):
        # One missing privacy page or script makes cache.addAll reject the
        # entire install, leaving the phone without its offline interface.
        import re
        worker = (Path(server.BASE) / 'sw.js').read_text()
        shell = re.search(r'const SHELL = \[(.*?)\];', worker, re.S).group(1)
        for path in re.findall(r"'([^']+)'", shell):
            with self.subTest(path=path):
                status, data = self.request(path)
                self.assertEqual(200, status)
                self.assertTrue(data)

    def test_duplicate_retry_does_not_add_point_or_miles_twice(self):
        point = {"point_id":"a","ts":self.now,"lat":36,"lon":-119,"acc":5,"speed":10}
        self.assertEqual(200,self.request("/api/point",point)[0])
        point2 = {**point,"point_id":"b","ts":self.now+3,"lat":36.0003}
        first = self.request("/api/point",point2)[1]
        second = self.request("/api/point",point2)[1]
        self.assertTrue(first["result"]["counted"])
        self.assertTrue(second["duplicate"])
        self.assertEqual(first["result"]["odometer_m"],second["result"]["odometer_m"])
        with server.db() as c:
            self.assertEqual(2,c.execute("SELECT COUNT(*) FROM raw_points").fetchone()[0])
        self.assertEqual(409,self.request("/api/point",{**point2,"lat":37})[0])

    def test_out_of_order_fix_cannot_rewind_position_or_extend_trip(self):
        with server.db() as c:
            server.ingest_point(c,self.now,36,-119,5,10)
            server.ingest_point(c,self.now+5,36.0004,-119,5,10)
            before = {k:server.sget(c,k) for k in ("last_lat","last_ts","last_moving_ts","odometer_m")}
            result = server.ingest_point(c,self.now+2,37,-119,5,30)
            self.assertEqual("out_of_order",result["ignored"])
            self.assertEqual(before,{k:server.sget(c,k) for k in before})

    def test_original_capture_time_is_preserved(self):
        old = time.time()-2*86400
        status,result = self.request("/api/point",{"point_id":"offline","ts":old,"lat":36,"lon":-119,"acc":5})
        self.assertEqual(200,status,result)
        with server.db() as c:
            self.assertEqual(old,c.execute("SELECT ts FROM raw_points").fetchone()[0])
            self.assertEqual(old,float(server.sget(c,"last_ts")))

    def test_long_unmeasured_interval_is_not_straight_line_tax_mileage(self):
        with server.db() as c:
            server.sset(c,"auto_detect",1)
            server.ingest_point(c,self.now,36,-119,5,10)
            result = server.ingest_point(c,self.now+90,36.005,-119,5,10)
            self.assertFalse(result["counted"])
            self.assertEqual(0,result["odometer_m"])
            gap = c.execute("SELECT * FROM gap_events").fetchone()
            self.assertIsNotNone(gap)
            self.assertEqual(0,gap["est_m"])
            self.assertIsNone(server.open_shift_row(c))

    def test_null_speed_small_segments_accumulate_above_accuracy_floor(self):
        with server.db() as c:
            for i in range(11):
                server.ingest_point(c,self.now+i*3,36+i*(10/111194.9266),-119,30,None)
            miles_m = float(server.sget(c,"odometer_m"))
            self.assertGreater(miles_m,80)
            self.assertLess(miles_m,101)

    def test_stationary_fixes_do_not_count_stale_speed_or_spawn_trip(self):
        with server.db() as c:
            server.sset(c,"auto_detect",1)
            for i in range(50):
                server.ingest_point(c,self.now+i,36,-119,5,20)
            self.assertEqual(0,float(server.sget(c,"odometer_m")))
            self.assertIsNone(server.open_shift_row(c))
            self.assertEqual(0,c.execute("SELECT COUNT(*) FROM gap_events").fetchone()[0])

    def test_auto_trip_never_assumes_uber_business(self):
        with server.db() as c:
            server.sset(c,"auto_detect",1)
            server.ingest_point(c,self.now,36,-119,5,10)
            server.ingest_point(c,self.now+5,36.0004,-119,5,10)
            row = server.open_shift_row(c)
            self.assertEqual("Unclassified",row["label"])
            self.assertEqual(0,row["reviewed"])

    def test_start_does_not_count_drive_before_button(self):
        with server.db() as c:
            server.ingest_point(c,self.now,36,-119,5,10)
        _,start = self.request("/api/shift/start",{"label":"Uber","timezone":"America/Los_Angeles"})
        boundary = start["active"]["start_ts"]
        _,old = self.request("/api/point",{"point_id":"before","ts":boundary-1,"lat":36.01,"lon":-119,"acc":5,"speed":10})
        self.assertEqual("before_shift_boundary",old["result"]["ignored"])
        _,fresh = self.request("/api/point",{"point_id":"after","ts":boundary+.01,"lat":36.02,"lon":-119,"acc":5,"speed":10})
        self.assertFalse(fresh["result"]["counted"])

    def test_nonfinite_coordinates_and_invalid_json_do_not_poison_database(self):
        for body in ({"ts":self.now,"lat":float("nan"),"lon":0},
                     {"ts":self.now,"lat":91,"lon":0},
                     {"ts":self.now,"lat":36,"lon":-119,"acc":-1}):
            self.assertEqual(400,self.request("/api/point",body)[0])
        self.assertEqual(400,self.request("/api/point",raw=b"[]")[0])
        self.assertEqual(400,self.request("/api/point",raw=b"{")[0])
        with server.db() as c:
            self.assertEqual(0,c.execute("SELECT COUNT(*) FROM raw_points").fetchone()[0])

    def test_manual_trip_idempotence_validation_and_evidence_type(self):
        first = self.manual()
        second = self.manual()
        self.assertEqual(first["id"],second["id"])
        self.assertEqual("vehicle_odometer",first["measurement_type"])
        self.assertTrue(first["reviewed"])
        self.assertEqual(400,self.request("/api/trips",{"date":"2026-06-30","start_mi":-1,"end_mi":10})[0])
        self.assertEqual(400,self.request("/api/trips",{"date":"2026-06-30","start_mi":200,"end_mi":100})[0])

    def test_only_reviewed_completed_business_counts(self):
        self.manual()
        self.manual(request_id="personal",label="Personal")
        self.manual(request_id="commute",label="Commute")
        self.manual(request_id="unclassified",label="Unclassified")
        self.manual(request_id="missing-purpose",notes="")
        self.insert_gps(self.now,None)
        report = self.report()
        self.assertEqual(10,report["total_business_mi"])
        self.assertEqual(7.25,report["estimated_deduction_usd"])
        self.assertGreaterEqual(report["review_count"],2)

    def test_tax_rates_use_trip_date_and_unknown_year_is_not_guessed(self):
        self.assertEqual(.725,server.rate_for_date(dt.date(2026,6,30)))
        self.assertEqual(.76,server.rate_for_date(dt.date(2026,7,1)))
        self.assertEqual(.70,server.rate_for_date(dt.date(2025,12,31)))
        self.assertIsNone(server.rate_for_date(dt.date(2027,1,1)))
        self.assertIsNone(server.rate_for_date(dt.date(2020,1,1)))

    def test_report_keeps_capture_local_date_after_timezone_change(self):
        start = dt.datetime(2026,7,1,0,30,tzinfo=server.ZoneInfo("America/Los_Angeles")).timestamp()
        self.insert_gps(start,start+600)
        hawaii = self.report(timezone="Pacific/Honolulu",**{"from":"2026-07-01","to":"2026-07-01"})
        self.assertEqual(10,hawaii["total_business_mi"])
        self.assertEqual("2026-07-01",hawaii["rows"][0]["date"])
        self.assertEqual(7.60,hawaii["estimated_deduction_usd"])
        before = self.report(timezone="Pacific/Honolulu",**{"from":"2026-06-30","to":"2026-06-30"})
        self.assertEqual([],before["rows"])

    def test_dst_calendar_interval_is_not_always_86400_seconds(self):
        period = server.parse_period({"from":["2026-03-08"],"to":["2026-03-08"],"timezone":["America/Los_Angeles"]})
        self.assertEqual(23*3600,period[3]-period[2])
        period = server.parse_period({"from":["2026-11-01"],"to":["2026-11-01"],"timezone":["America/Los_Angeles"]})
        self.assertEqual(25*3600,period[3]-period[2])

    def test_trip_crossing_rate_boundary_needs_verified_split(self):
        start = dt.datetime(2026,6,30,23,30,tzinfo=server.ZoneInfo("America/Los_Angeles")).timestamp()
        trip_id = self.insert_gps(start,start+3600)
        self.assertEqual(0,self.report()["total_business_mi"])
        self.assertEqual(400,self.request("/api/trips/"+str(trip_id),{"reviewed":True})[0])

    def test_gap_cannot_be_recorded_twice_or_reviewed_without_verification(self):
        trip_id = self.manual()["id"]
        with server.db() as c:
            row = c.execute("SELECT * FROM shifts WHERE id=?",(trip_id,)).fetchone()
            server.record_gap_event(c,row["start_ts"],row["start_ts"]+60,10,0,trip_id)
            gap_id = c.execute("SELECT id FROM gap_events").fetchone()[0]
        for _ in range(2):
            self.assertEqual(400,self.request("/api/gaps/"+str(gap_id),{"action":"record"})[0])
        self.assertEqual(0,self.report()["total_business_mi"])
        self.assertEqual(400,self.request("/api/trips/"+str(trip_id),{"reviewed":True})[0])
        status,result = self.request("/api/trips/"+str(trip_id),{"correction_miles":11,"correction_reason":"Verified against dashboard odometer","reviewed":True})
        self.assertEqual(200,status,result)
        self.assertEqual(11,self.report()["total_business_mi"])
        with server.db() as c:
            self.assertEqual(1,c.execute("SELECT COUNT(*) FROM shifts").fetchone()[0])

    def test_stop_with_no_fresh_fix_preserves_missing_tail_for_review(self):
        trip_id = self.insert_gps(time.time()-3600,None)
        with server.db() as c:
            server.sset(c,"last_ts",time.time()-600)
            server.sset(c,"odometer_m",1000)
        status,result = self.request("/api/shift/stop",{})
        self.assertEqual(200,status,result)
        with server.db() as c:
            gap = c.execute("SELECT * FROM gap_events").fetchone()
            self.assertEqual(trip_id,gap["shift_id"])
            self.assertGreater(gap["ts_end"]-gap["ts_start"],590)
        self.assertEqual(400,self.request("/api/trips/"+str(trip_id),{"reviewed":True})[0])
        self.assertEqual(0,self.report()["total_business_mi"])

    def test_delayed_first_fix_preserves_missing_head_for_review(self):
        trip_id = self.insert_gps(time.time()-600,None)
        with server.db() as c:
            server.ingest_point(c,time.time()-1,36,-119,5,10)
        self.request("/api/shift/stop",{})
        with server.db() as c:
            gap = c.execute("SELECT * FROM gap_events").fetchone()
            self.assertEqual(trip_id,gap["shift_id"])
            self.assertGreater(gap["ts_end"]-gap["ts_start"],590)
        self.assertEqual(400,self.request("/api/trips/"+str(trip_id),{"reviewed":True})[0])

    def test_edit_preserves_original_measurements_and_audit_soft_delete(self):
        trip = self.manual()
        status,result = self.request("/api/trips/"+str(trip["id"]),{"correction_miles":12,"correction_reason":"Verified road log","reviewed":True})
        self.assertEqual(200,status,result)
        self.assertEqual(100,result["trip"]["start_mi"])
        self.assertEqual(110,result["trip"]["end_mi"])
        self.assertEqual(12,result["trip"]["miles"])
        self.request("/api/trips/"+str(trip["id"]),{"delete":True})
        self.assertEqual(0,self.report()["total_business_mi"])
        with server.db() as c:
            self.assertIsNotNone(c.execute("SELECT deleted_at FROM shifts").fetchone()[0])
            self.assertEqual(3,c.execute("SELECT COUNT(*) FROM audit_log").fetchone()[0])

    def test_manual_date_correction_is_audited(self):
        trip = self.manual()
        status,result = self.request("/api/trips/"+str(trip["id"]),{"date":"2026-07-01","reviewed":True})
        self.assertEqual(200,status,result)
        self.assertEqual("2026-07-01",result["trip"]["recorded_date"])
        self.assertEqual(7.60,self.report()["estimated_deduction_usd"])

    def test_settings_restore_auto_rate_and_reject_bad_override(self):
        self.assertEqual(200,self.request("/api/settings",{"tax_rate":.99})[0])
        state = self.request("/api/state")[1]
        self.assertFalse(state["auto_rate"])
        self.request("/api/settings",{"auto_rate":True})
        self.assertTrue(self.request("/api/state")[1]["auto_rate"])
        self.assertEqual(400,self.request("/api/settings",{"tax_rate":"oops"})[0])
        self.assertEqual(400,self.request("/api/settings",{"auto_rate":"false"})[0])

    def test_migration_preserves_legacy_measurements_and_estimated_provenance(self):
        path = os.path.join(self.directory.name,"legacy.db")
        with sqlite3.connect(path) as c:
            c.execute("CREATE TABLE shifts(id INTEGER PRIMARY KEY,start_ts REAL,end_ts REAL,start_m REAL,end_m REAL,label TEXT,notes TEXT,auto INTEGER)")
            c.execute("INSERT INTO shifts VALUES(1,100,200,10000,20000,'Uber','ESTIMATED from gap',1)")
        server.DB_PATH = path
        server.init_db()
        server.init_db()
        with server.db() as c:
            row = c.execute("SELECT * FROM shifts").fetchone()
            self.assertEqual(10000,row["start_m"])
            self.assertEqual(20000,row["end_m"])
            self.assertEqual("estimated",row["source"])
            self.assertFalse(server.shift_dict(row,20000)["reviewed"])
        status,result = self.request("/api/trips/1",{"notes":"Rideshare passengers","start_place":"A","end_place":"B","reviewed":True})
        self.assertEqual(400,status,result)

    def test_exports_escape_markup_and_formulas_and_do_not_geocode_by_default(self):
        self.manual(notes='=HYPERLINK("bad") <img src="file:///private"> & purpose',start_place="<b>Start</b>",end_place="& End")
        with patch.object(server,"geocode",side_effect=AssertionError("No external lookup")):
            report = self.report()
            csv_data = server.report_csv(report).decode("utf-8-sig")
            self.assertIn("'=HYPERLINK",csv_data)
            pdf_path = os.path.join(self.directory.name,"log.pdf")
            server.make_pdf(pdf_path,report)
            self.assertTrue(Path(pdf_path).read_bytes().startswith(b"%PDF"))

    def test_pdf_long_notes_fit_pages(self):
        self.manual(notes="Verified rideshare business purpose. "*45)
        server.make_pdf(os.path.join(self.directory.name,"long.pdf"),self.report())

    def test_csv_download_and_backup_include_committed_evidence(self):
        self.manual()
        status,data = self.request("/api/export/csv?from=2026-01-01&to=2026-12-31&timezone=America%2FLos_Angeles")
        self.assertEqual(200,status)
        self.assertIn(b"Vehicle odometer start",data)
        status,backup = self.request("/api/backup")
        self.assertEqual(200,status)
        path = os.path.join(self.directory.name,"backup.db")
        Path(path).write_bytes(backup)
        with closing(sqlite3.connect(path)) as c:
            self.assertEqual("ok",c.execute("PRAGMA integrity_check").fetchone()[0])
            self.assertEqual(1,c.execute("SELECT COUNT(*) FROM shifts").fetchone()[0])
            self.assertEqual(1,c.execute("SELECT COUNT(*) FROM audit_log").fetchone()[0])

    def test_review_filter_and_pagination_do_not_hide_older_unreviewed_trip(self):
        first = self.manual(request_id="needs-review",notes="")
        for i in range(4):
            self.manual(request_id="reviewed-"+str(i),date="2026-07-01")
        status,result = self.request("/api/trips?review=1&limit=1")
        self.assertEqual(200,status)
        self.assertEqual(first["id"],result["trips"][0]["id"])
        self.assertFalse(result["has_more"])

    def test_host_origin_and_json_guards_block_cross_site_mutations(self):
        self.assertEqual(403,self.request("/api/state",headers={"Host":"attacker.example"})[0])
        self.assertEqual(403,self.request("/api/settings",{"driver":"bad"},headers={"Origin":"https://attacker.example"})[0])
        self.assertEqual(403,self.request("/api/backup",headers={"Sec-Fetch-Site":"cross-site"})[0])
        self.assertEqual(415,self.request("/api/settings",raw=b'{}',headers={"Content-Type":"text/plain"})[0])
        self.assertEqual(400,self.request("/api/trips?limit=-1")[0])
        self.assertEqual(400,self.request("/api/export/pdf?from=2026-12-01&to=2026-01-01")[0])

    def test_support_link_is_correct_and_can_be_disabled_for_play(self):
        self.assertEqual("https://buymeacoffee.com/run4ourfun",server.support_url())
        with patch.dict(os.environ,{"MILEAGE_DISTRIBUTION":"play"}):
            self.assertIsNone(server.support_url())
        with patch.dict(os.environ,{"MILEAGE_SUPPORT_URL":"javascript:bad"}):
            self.assertIsNone(server.support_url())


if __name__ == "__main__":
    unittest.main()
