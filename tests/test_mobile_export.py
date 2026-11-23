"""Read-only Python-to-native migration checks using synthetic records only."""
import contextlib
import datetime as dt
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("mobile_export", ROOT / "scripts" / "export_mobile_backup.py")
exporter = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(exporter)
UTC = dt.timezone.utc


def create_source(path):
    """Also used to regenerate the Dart cross-language import fixture."""
    with sqlite3.connect(path) as connection:
        connection.executescript("""
          CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT);
          CREATE TABLE shifts(id INTEGER PRIMARY KEY,start_ts REAL,end_ts REAL,start_m REAL,end_m REAL,
            label TEXT,notes TEXT,auto INTEGER,source TEXT,reviewed INTEGER,start_place TEXT,end_place TEXT,
            recorded_date TEXT,timezone TEXT,tz_offset INTEGER,correction_miles REAL,correction_reason TEXT,
            deleted_at REAL,vehicle TEXT,start_lat REAL,start_lon REAL,end_lat REAL,end_lon REAL);
          CREATE TABLE gap_events(id INTEGER PRIMARY KEY,ts_start REAL,ts_end REAL,speed REAL,est_m REAL,
            odo_m REAL,status TEXT,shift_id INTEGER);
          CREATE TABLE raw_points(id INTEGER PRIMARY KEY,ts REAL,lat REAL,lon REAL);
          CREATE TABLE audit_log(id INTEGER PRIMARY KEY,trip_id INTEGER,action TEXT);
        """)
        connection.executemany("INSERT INTO settings VALUES(?,?)",[("driver","KC demo"),("vehicle","Synthetic car"),
            ("auto_rate","1"),("tax_rate","0.70"),("auto_detect","0"),("geocode_enabled","1")])
        def add(trip_id,start,end,start_mi,end_mi,source,**extra):
            row = {"id":trip_id,"start_ts":start.timestamp(),"end_ts":end.timestamp(),
                "start_m":start_mi/exporter.LEGACY_MI_PER_M,"end_m":end_mi/exporter.LEGACY_MI_PER_M,
                "label":"Uber","notes":"Synthetic rideshare work","auto":0,"source":source,
                "reviewed":1,"start_place":"Visalia","end_place":"Tulare","recorded_date":None,
                "timezone":"America/Los_Angeles","tz_offset":-420,"correction_miles":None,
                "correction_reason":"","deleted_at":None,"vehicle":"Synthetic car",
                "start_lat":36.0,"start_lon":-119.0,"end_lat":36.01,"end_lon":-119.01}
            row.update(extra)
            connection.execute("INSERT INTO shifts("+",".join(row)+") VALUES("+",".join("?" for _ in row)+")",list(row.values()))
        add(1,dt.datetime(2026,6,30,19,tzinfo=UTC),dt.datetime(2026,6,30,19,tzinfo=UTC),100,110,"manual",recorded_date="2026-06-30")
        add(2,dt.datetime(2026,7,1,7,30,tzinfo=UTC),dt.datetime(2026,7,1,8,15,tzinfo=UTC),200,220,"gps")
        add(3,dt.datetime(2026,6,29,19,tzinfo=UTC),dt.datetime(2026,6,29,20,tzinfo=UTC),50,60,"estimated",
            notes="ESTIMATED from frozen GPS",correction_miles=12.0,correction_reason="Vehicle trip log checked")
        add(4,dt.datetime(2026,1,1,7,30,tzinfo=UTC),dt.datetime(2026,1,1,7,45,tzinfo=UTC),1000,1003,"legacy",
            label="Other",timezone="",tz_offset=0,deleted_at=dt.datetime(2026,11,1,tzinfo=UTC).timestamp())
        connection.execute("INSERT INTO gap_events VALUES(1,?,?,?,?,?,?,?)",(
            dt.datetime(2026,7,1,7,40,tzinfo=UTC).timestamp(),dt.datetime(2026,7,1,7,50,tzinfo=UTC).timestamp(),10,6000,0,"open",2))
        connection.execute("INSERT INTO raw_points VALUES(1,?,36,-119)",(dt.datetime(2026,7,1,7,30,tzinfo=UTC).timestamp(),))
        connection.execute("INSERT INTO audit_log VALUES(1,1,'old edit')")


class MobileExportTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.path = Path(self.directory.name)/"mileage.db"
        create_source(self.path)
        self.now = dt.datetime(2026,11,14,18,tzinfo=UTC)

    def tearDown(self):
        self.directory.cleanup()

    def export(self):
        return exporter.export_database(self.path,fallback_timezone="America/Los_Angeles",now=self.now)

    def test_database_unchanged_and_no_trip_is_automatically_reviewed(self):
        before = hashlib.sha256(self.path.read_bytes()).digest()
        document,summary = self.export()
        self.assertEqual(before,hashlib.sha256(self.path.read_bytes()).digest())
        self.assertEqual(4,len(document["trips"]))
        self.assertTrue(all(not trip["reviewed"] for trip in document["trips"]))
        self.assertEqual([],document["records"])
        self.assertEqual(1,summary["retainedOnlyInOriginalDatabase"]["raw_points"])
        self.assertEqual(1,summary["retainedOnlyInOriginalDatabase"]["audit_log"])

    def test_original_measurement_sources_corrections_and_deleted_records_survive(self):
        document,_ = self.export()
        manual,gps,estimated,legacy = sorted(document["trips"],key=lambda t:t["id"])
        self.assertEqual("manual",manual["source"])
        self.assertAlmostEqual(100,manual["odometerStart"])
        self.assertAlmostEqual(110,manual["odometerEnd"])
        self.assertEqual("gps",gps["source"])
        self.assertAlmostEqual(20,gps["gpsMeters"]/exporter.METERS_PER_MILE)
        self.assertIsNone(gps["odometerStart"])
        self.assertEqual("legacy",estimated["source"])
        self.assertEqual("estimated",estimated["legacySource"])
        self.assertAlmostEqual(50,estimated["legacyStartMiles"])
        self.assertEqual(12,estimated["correctedMiles"])
        self.assertEqual("Vehicle trip log checked",estimated["correctionReason"])
        self.assertEqual("unclassified",legacy["category"])
        self.assertIsNotNone(legacy["deletedAt"])
        self.assertTrue(all(a["detail"]["originalTrip"]["reviewed"]==1 for a in document["audit"]))

    def test_dates_respect_original_capture_zone_and_legacy_fallback(self):
        document,_ = self.export()
        by_id = {t["id"].rsplit("_",1)[1]:t for t in document["trips"]}
        self.assertEqual("2026-06-30",by_id["1"]["date"])
        self.assertEqual("2026-07-01",by_id["2"]["date"])
        self.assertEqual("2025-12-31",by_id["4"]["date"])
        self.assertEqual(1,by_id["2"]["unresolvedGapCount"])

    def test_repeat_exports_keep_entity_ids_and_contents_stable(self):
        original,_ = self.export()
        self.now += dt.timedelta(days=1)
        again,_ = self.export()
        for field in ("trips","gaps","audit","settings"):
            self.assertEqual(original[field],again[field])
        self.assertNotEqual(original["exportedAt"],again["exportedAt"])

    def test_active_trip_refuses_export_without_manufacturing_stop_time(self):
        with sqlite3.connect(self.path) as connection:
            connection.execute("UPDATE shifts SET end_ts=NULL WHERE id=2")
        with self.assertRaisesRegex(exporter.ExportError,"Finish all active trips"):
            self.export()

    def test_invalid_readings_fail_before_creating_output(self):
        with sqlite3.connect(self.path) as connection:
            connection.execute("UPDATE shifts SET end_m=-1 WHERE id=1")
        output = Path(self.directory.name)/"invalid.json"
        with contextlib.redirect_stderr(io.StringIO()):
            result = exporter.main([str(self.path),"--output",str(output),"--timezone","America/Los_Angeles"])
        self.assertEqual(1,result)
        self.assertFalse(output.exists())

    def test_output_never_overwrites_source_database_or_existing_backup(self):
        original = self.path.read_bytes()
        with contextlib.redirect_stderr(io.StringIO()):
            result = exporter.main([str(self.path),"--output",str(self.path),"--timezone","America/Los_Angeles"])
        self.assertEqual(1,result)
        self.assertEqual(original,self.path.read_bytes())
        output = Path(self.directory.name)/"existing.json"
        output.write_text("existing backup")
        with contextlib.redirect_stderr(io.StringIO()):
            result = exporter.main([str(self.path),"--output",str(output),"--timezone","America/Los_Angeles"])
        self.assertEqual(1,result)
        self.assertEqual("existing backup",output.read_text())


if __name__ == "__main__":
    unittest.main()
