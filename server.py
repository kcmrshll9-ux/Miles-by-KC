#!/usr/bin/env python3
"""Miles by KC: a phone-local mileage journal. Run python3 server.py; open localhost:8531.

GPS samples are evidence of movement, not proof of business purpose. Completed
trips must be classified and reviewed before they enter business totals.
"""
import calendar
import csv
import datetime as dt
import hashlib
import io
import json
import math
import os
import re
import sqlite3
import tempfile
import threading
import time
import urllib.request
import uuid
from contextlib import closing, contextmanager
from html import escape
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

BASE = os.path.dirname(os.path.abspath(__file__))
DB_PATH = os.environ.get("MILEAGE_DB") or os.path.join(BASE, "mileage.db")
PDF_DIR = os.environ.get("MILEAGE_PDF_DIR") or os.path.join(BASE, "pdfs")
PORT = int(os.environ.get("MILEAGE_PORT", "8531"))
HOST = "127.0.0.1"
CAP_FILE = os.path.join(BASE, "capability.json")
MI_PER_M = 0.00062137112
ACC_MAX = 40.0
STEP_MIN = 3.0
STEP_MAX = 800.0
SPEED_MAX = 45.0
DENSE_DT = 10.0
MAX_TRACKING_GAP = 30.0
BRIDGE_MAX_GAP = MAX_TRACKING_GAP  # compatibility for local diagnostic scripts
AUTO_START_SPEED = 3.0
MOVING_SPEED = 1.5
IDLE_CLOSE = 240.0
GAP_MIN_GAP = MAX_TRACKING_GAP
GAP_MIN_SPEED = 5.0
TS_CLAMP_BACK = 31 * 86400.0  # acceptance window; timestamps are NEVER clamped
LOCK = threading.Lock()
GEOCODE_LOCK = threading.Lock()
PDF_FONT_LOCK = threading.Lock()
LABELS = {"Uber", "Business", "Personal", "Commute", "Unclassified"}
BUSINESS_LABELS = {"Uber", "Business"}
MAX_BODY = 64 * 1024


class APIError(ValueError):
    def __init__(self, message, code=400):
        super().__init__(message)
        self.code = code


@contextmanager
def db():
    conn = sqlite3.connect(DB_PATH, timeout=20)
    conn.row_factory = sqlite3.Row
    try:
        with conn:
            yield conn
    finally:
        conn.close()


def sget(c, key, default=""):
    row = c.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
    return row["value"] if row is not None else default


def sset(c, key, value):
    c.execute("INSERT INTO settings(key,value) VALUES(?,?) "
              "ON CONFLICT(key) DO UPDATE SET value=excluded.value", (key, str(value)))


def init_db():
    os.makedirs(os.path.dirname(os.path.abspath(DB_PATH)), exist_ok=True)
    os.makedirs(PDF_DIR, exist_ok=True)
    with LOCK, db() as c:
        c.executescript("""
            CREATE TABLE IF NOT EXISTS points(
              id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL,
              lat REAL, lon REAL, acc REAL, speed REAL, step_m REAL);
            CREATE TABLE IF NOT EXISTS raw_points(
              id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL,
              received REAL, lat REAL, lon REAL, acc REAL, speed REAL, accepted INTEGER);
            CREATE TABLE IF NOT EXISTS client_logs(
              id INTEGER PRIMARY KEY AUTOINCREMENT, received REAL, level TEXT, msg TEXT);
            CREATE TABLE IF NOT EXISTS shifts(
              id INTEGER PRIMARY KEY AUTOINCREMENT, start_ts REAL NOT NULL,
              end_ts REAL, start_m REAL NOT NULL, end_m REAL,
              label TEXT DEFAULT 'Unclassified', notes TEXT DEFAULT '', auto INTEGER DEFAULT 0);
            CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE IF NOT EXISTS gap_events(
              id INTEGER PRIMARY KEY AUTOINCREMENT, ts_start REAL NOT NULL,
              ts_end REAL NOT NULL, speed REAL NOT NULL, est_m REAL NOT NULL,
              odo_m REAL NOT NULL, status TEXT DEFAULT 'open', shift_id INTEGER);
            CREATE TABLE IF NOT EXISTS geocache(key TEXT PRIMARY KEY, name TEXT);
            CREATE TABLE IF NOT EXISTS point_receipts(
              point_id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL,
              received REAL NOT NULL, result TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS audit_log(
              id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL,
              trip_id INTEGER, action TEXT NOT NULL, before_json TEXT, after_json TEXT);
        """)
        columns = {r["name"] for r in c.execute("PRAGMA table_info(shifts)")}
        additions = {
            "start_lat": "REAL", "start_lon": "REAL", "end_lat": "REAL", "end_lon": "REAL",
            "source": "TEXT DEFAULT 'legacy'", "reviewed": "INTEGER DEFAULT 0",
            "start_place": "TEXT DEFAULT ''", "end_place": "TEXT DEFAULT ''",
            "recorded_date": "TEXT", "timezone": "TEXT DEFAULT ''", "tz_offset": "INTEGER DEFAULT 0",
            "correction_miles": "REAL", "correction_reason": "TEXT DEFAULT ''",
            "deleted_at": "REAL", "request_id": "TEXT", "vehicle": "TEXT DEFAULT ''",
        }
        for name, kind in additions.items():
            if name not in columns:
                c.execute("ALTER TABLE shifts ADD COLUMN " + name + " " + kind)
        c.executescript("""
            CREATE INDEX IF NOT EXISTS shifts_start_idx ON shifts(start_ts);
            CREATE INDEX IF NOT EXISTS raw_points_ts_idx ON raw_points(ts);
            CREATE INDEX IF NOT EXISTS gap_shift_idx ON gap_events(shift_id,status);
            CREATE UNIQUE INDEX IF NOT EXISTS shifts_request_idx ON shifts(request_id)
              WHERE request_id IS NOT NULL;
        """)
        defaults = {"auto_detect": "0", "tax_rate": "0.70", "auto_rate": "1",
                    "driver": "", "vehicle": "", "odometer_m": "0",
                    "last_lat": "", "last_lon": "", "last_ts": "0",
                    "last_moving_ts": "0", "geocode_enabled": "0", "timezone": ""}
        for key, value in defaults.items():
            c.execute("INSERT OR IGNORE INTO settings(key,value) VALUES(?,?)", (key, value))
        # Preserve old records and amounts. Unknown classifications stay excluded
        # until the owner reviews them; migration never rewrites mileage evidence.
        if not sget(c, "review_migration_v2"):
            c.execute("UPDATE shifts SET label='Unclassified' WHERE label NOT IN "
                      "('Uber','Business','Personal','Commute','Unclassified')")
            c.execute("UPDATE shifts SET source='estimated' WHERE source='legacy' AND UPPER(notes) LIKE '%ESTIMATED%'")
            sset(c, "review_migration_v2", "1")


def finite(value, name, low=None, high=None):
    if isinstance(value, bool):
        raise APIError(name + " must be a number")
    try:
        number = float(value)
    except (TypeError, ValueError, OverflowError):
        raise APIError(name + " must be a number") from None
    if not math.isfinite(number) or (low is not None and number < low) or (high is not None and number > high):
        raise APIError(name + " is outside the allowed range")
    return number


def text_value(value, name, limit=2000):
    if not isinstance(value, str) or len(value) > limit or "\x00" in value:
        raise APIError(name + " must be text of at most " + str(limit) + " characters")
    return value.strip()


def label_value(value):
    if value not in LABELS:
        raise APIError("Choose Uber, Business, Personal, Commute or Unclassified")
    return value


def bool_value(value, name):
    if not isinstance(value, bool):
        raise APIError(name + " must be true or false")
    return value


def tz_value(value):
    number = finite(value, "tz", -840, 840)
    if number != int(number):
        raise APIError("tz must be whole minutes east of UTC")
    return int(number)


def timezone_for(name="", tz=0):
    if name:
        try:
            return ZoneInfo(text_value(name, "timezone", 100))
        except (ZoneInfoNotFoundError, ValueError):
            raise APIError("Unknown timezone; use an IANA name such as America/Los_Angeles") from None
    return dt.timezone(dt.timedelta(minutes=tz_value(tz)))


def local_day(ts, tz_min=0, timezone=""):
    return dt.datetime.fromtimestamp(ts, timezone_for(timezone, tz_min)).date()


def local_midnight_epoch(day, tz_min=0, timezone=""):
    return dt.datetime.combine(day, dt.time(), timezone_for(timezone, tz_min)).timestamp()


def audit(c, action, before=None, after=None):
    before = dict(before) if before is not None else None
    after = dict(after) if after is not None else None
    c.execute("INSERT INTO audit_log(ts,trip_id,action,before_json,after_json) VALUES(?,?,?,?,?)",
              (time.time(), (after or before or {}).get("id"), action,
               json.dumps(before, allow_nan=False), json.dumps(after, allow_nan=False)))


def open_shift_row(c):
    return c.execute("SELECT * FROM shifts WHERE end_ts IS NULL AND deleted_at IS NULL "
                     "ORDER BY start_ts DESC LIMIT 1").fetchone()


def hav_m(lat1, lon1, lat2, lon2):
    p1, p2 = math.radians(lat1), math.radians(lat2)
    a = math.sin((p2-p1)/2)**2 + math.cos(p1)*math.cos(p2)*math.sin(math.radians(lon2-lon1)/2)**2
    return 2 * 6371000.0 * math.asin(math.sqrt(min(1.0, a)))


def step_decision(prev, ts, lat, lon, acc, speed):
    """Never turn a long blind interval into measured road mileage."""
    p_ts, p_lat, p_lon, p_speed = prev
    elapsed = ts - p_ts
    if elapsed <= 0:
        return "stale", 0.0
    distance = hav_m(p_lat, p_lon, lat, lon)
    if elapsed > MAX_TRACKING_GAP:
        return "reseed", distance
    if distance < STEP_MIN:
        return "stationary", distance
    implied = distance / elapsed
    if implied > SPEED_MAX or distance > SPEED_MAX * elapsed:
        return "reseed", distance
    if elapsed <= DENSE_DT and distance > STEP_MAX:
        return "reseed", distance
    accurate = acc is None or distance >= 0.6 * acc
    moving = (speed is not None and speed >= 0.8) or (speed is None and implied >= 1.0)
    return ("count", distance) if accurate and moving else ("stationary", distance)


def record_gap_event(c, ts_start, ts_end, speed, odo_m, shift_id=None):
    """Record an unmeasured interval, not a speculative distance."""
    if ts_end - ts_start <= MAX_TRACKING_GAP:
        return
    near = c.execute("SELECT id FROM gap_events WHERE ts_start=? AND ts_end=?", (ts_start, ts_end)).fetchone()
    if near is None:
        c.execute("INSERT INTO gap_events(ts_start,ts_end,speed,est_m,odo_m,shift_id) VALUES(?,?,?,?,?,?)",
                  (ts_start, ts_end, speed or 0, 0, odo_m, shift_id))
    if shift_id:
        c.execute("UPDATE shifts SET reviewed=0 WHERE id=?", (shift_id,))


def close_auto_shift(c, active, odometer, end_ts, end_lat=None, end_lon=None):
    # A short trip is still evidence. Keep it for review rather than deleting it.
    if end_lat is None:
        end_lat = float(sget(c, "last_lat")) if sget(c, "last_lat") else None
        end_lon = float(sget(c, "last_lon")) if sget(c, "last_lon") else None
    c.execute("UPDATE shifts SET end_ts=?,end_m=?,end_lat=?,end_lon=? WHERE id=?",
              (max(active["start_ts"], end_ts), odometer, end_lat, end_lon, active["id"]))


def dist_ok_for_auto(counted, step):
    return counted and step >= 20.0


def ingest_point(c, ts, lat, lon, acc, speed):
    """Process original capture timestamps, in order; no receipt-time substitution."""
    now = time.time()
    ts = finite(ts, "ts", now-TS_CLAMP_BACK, now+60)
    lat, lon = finite(lat, "lat", -90, 90), finite(lon, "lon", -180, 180)
    acc = None if acc is None else finite(acc, "acc", 0, 100000)
    speed = None if speed is None else finite(speed, "speed", 0, 1000)
    odometer = float(sget(c, "odometer_m", "0"))
    last_ts = float(sget(c, "last_ts", "0"))
    result = {"odometer_m": odometer, "step_m": 0.0, "counted": False}
    if ts <= last_ts:
        return {**result, "ignored": "out_of_order"}
    if ts < float(sget(c,"tracking_boundary_ts","0")):
        return {**result, "ignored": "before_shift_boundary"}
    if acc is not None and acc > ACC_MAX:
        return {**result, "ignored": "poor_accuracy"}
    last_lat, last_lon = sget(c, "last_lat"), sget(c, "last_lon")
    position_ts = float(sget(c, "last_pos_ts", "0")) or last_ts
    active = open_shift_row(c)
    last_speed = float(sget(c, "last_speed")) if sget(c, "last_speed") else None
    last_moving = float(sget(c, "last_moving_ts", "0"))
    step = 0.0
    distance = 0.0
    kind = "reseed"
    previous_ts = last_ts
    if last_lat and last_lon:
        # A fresh sample can be too small to clear its accuracy radius. Retain
        # that anchor so genuine small segments accumulate, while last_ts is
        # always the timestamp of the last valid heartbeat.
        decision_ts = max(position_ts, ts-MAX_TRACKING_GAP) if ts-last_ts <= MAX_TRACKING_GAP else position_ts
        kind, distance = step_decision((decision_ts, float(last_lat), float(last_lon), last_speed), ts, lat, lon, acc, speed)
        if ts-last_ts > MAX_TRACKING_GAP and (active or sget(c, "auto_detect", "0") == "1"):
            record_gap_event(c, last_ts, ts, last_speed, odometer, active["id"] if active else None)
        if kind == "count":
            step = distance
            odometer += distance
            # A queued fix from before an explicitly started shift must not
            # assign its earlier travel to that newly opened business period.
            if active is not None and previous_ts < active["start_ts"]:
                c.execute("UPDATE shifts SET start_m=start_m+? WHERE id=?",(distance,active["id"]))
        if kind == "reseed" and active is not None and active["auto"]:
            close_auto_shift(c, active, odometer, last_ts, float(last_lat), float(last_lon))
            active = None
    elif active is not None:
        # Starting a shift does not mean the browser already has a GPS fix.
        # Retain any unmeasured head if permission/acquisition is delayed.
        record_gap_event(c,active["start_ts"],ts,0,odometer,active["id"])
    keep_anchor = kind == "stationary" and (
        (speed is not None and speed >= .8) or
        (speed is None and distance/max(ts-position_ts,.001) >= 1.0))
    for key, value in (("last_ts", ts),
                       ("last_speed", "" if speed is None else speed),
                       ("odometer_m", odometer)):
        sset(c, key, value)
    if not keep_anchor:
        for key,value in (("last_pos_ts",ts),("last_lat",lat),("last_lon",lon)):
            sset(c,key,value)
    moving = step > 0 and ((speed is not None and speed >= MOVING_SPEED)
                           or step/max(ts-previous_ts, 0.001) >= MOVING_SPEED)
    if moving:
        last_moving = ts
        sset(c, "last_moving_ts", ts)
    if active is None and sget(c, "auto_detect", "0") == "1" and dist_ok_for_auto(step > 0, step):
        fast = (speed is not None and speed >= AUTO_START_SPEED) or step/max(ts-previous_ts, .001) >= AUTO_START_SPEED
        if fast:
            # Capture begins before the triggering segment. No business use is inferred.
            c.execute("INSERT INTO shifts(start_ts,start_m,label,notes,auto,start_lat,start_lon,source,timezone,vehicle) "
                      "VALUES(?,?,?,?,?,?,?,?,?,?)",
                      (previous_ts or ts, odometer-step, "Unclassified", "", 1,
                       float(last_lat) if last_lat else lat, float(last_lon) if last_lon else lon,
                       "gps", sget(c, "timezone"), sget(c, "vehicle")))
    elif active is not None and active["auto"] and ts-last_moving > IDLE_CLOSE:
        close_auto_shift(c, active, odometer, max(active["start_ts"], last_moving))
    c.execute("INSERT INTO points(ts,lat,lon,acc,speed,step_m) VALUES(?,?,?,?,?,?)", (ts, lat, lon, acc, speed, step))
    return {"odometer_m": odometer, "step_m": step, "counted": step > 0}


def shift_dict(row, odometer_m):
    row = dict(row)
    end_m = row["end_m"] if row["end_m"] is not None else odometer_m
    measured = max(0.0, end_m-row["start_m"]) * MI_PER_M
    miles = row.get("correction_miles")
    if miles is None:
        miles = measured
    complete_details = bool(row.get("notes", "").strip() and row.get("start_place", "").strip() and row.get("end_place", "").strip())
    boundary = crosses_tax_boundary(row)
    reviewed = bool(row.get("reviewed")) and row["label"] != "Unclassified" and not boundary
    if row["label"] in BUSINESS_LABELS:
        reviewed = reviewed and complete_details
    return {"id": row["id"], "start_ts": row["start_ts"], "end_ts": row["end_ts"] or time.time(),
            "open": row["end_ts"] is None, "start_mi": round(row["start_m"]*MI_PER_M, 2),
            "end_mi": round(end_m*MI_PER_M, 2), "miles": round(miles, 2),
            "measured_miles": round(measured, 2), "label": row["label"], "notes": row["notes"] or "",
            "auto": row["auto"], "source": row.get("source", "legacy"),
            "measurement_type": "vehicle_odometer" if row.get("source") == "manual" else "gps_distance" if row.get("source") == "gps" else "legacy_unknown",
            "reviewed": reviewed, "review_required": not reviewed,
            "tax_boundary_review": boundary,
            "start_place": row.get("start_place") or "", "end_place": row.get("end_place") or "",
            "recorded_date": row.get("recorded_date"), "timezone": row.get("timezone", ""),
            "correction_miles": row.get("correction_miles"), "correction_reason": row.get("correction_reason") or "",
            "vehicle": row.get("vehicle") or ""}


def trip_day(row, fallback_zone="", fallback_offset=0, end=False):
    row = dict(row)
    if row.get("recorded_date"):
        return dt.date.fromisoformat(row["recorded_date"])
    zone = row.get("timezone") or ""
    offset = row.get("tz_offset") or 0
    if row.get("source") in ("legacy","estimated") and not zone:
        zone,offset = fallback_zone,fallback_offset
    timestamp = row["end_ts"] if end and row.get("end_ts") is not None else row["start_ts"]
    return local_day(timestamp,offset,zone)


def crosses_tax_boundary(row):
    row = dict(row)
    if row.get("end_ts") is None or row.get("recorded_date"):
        return False
    first,last = trip_day(row),trip_day(row,end=True)
    return first.year != last.year or rate_for_date(first) != rate_for_date(last)


# Official IRS rates verified 2026-11-14, including Announcement 2026-11.
# https://www.irs.gov/tax-professionals/standard-mileage-rates
# https://www.irs.gov/irb/2026-29_irb
IRS_RATES = [(dt.date(2026,7,1), .76), (dt.date(2026,1,1), .725),
             (dt.date(2025,1,1), .70), (dt.date(2024,1,1), .67),
             (dt.date(2023,1,1), .655), (dt.date(2022,7,1), .625),
             (dt.date(2022,1,1), .585), (dt.date(2021,1,1), .56)]


def rate_for_date(day):
    if not 2021 <= day.year <= 2026:
        return None
    return next((rate for start, rate in IRS_RATES if day >= start), None)


def support_url():
    if os.environ.get("MILEAGE_DISTRIBUTION", "").lower() == "play" or os.environ.get("MILEAGE_SUPPORT_ENABLED", "1") == "0":
        return None
    value = os.environ.get("MILEAGE_SUPPORT_URL", "https://buymeacoffee.com/run4ourfun")
    try:
        parsed = urlparse(value)
        if parsed.scheme != "https" or parsed.hostname not in {"buymeacoffee.com", "www.buymeacoffee.com"} or parsed.username or parsed.password or parsed.port:
            return None
    except ValueError:
        return None
    return value


def geocode(lat, lon):
    """Reverse-geocode a shift endpoint to 'road, place' via Nominatim (cached)."""
    if lat is None or lon is None:
        return ""
    key = "%.4f,%.4f" % (lat, lon)
    with db() as c:
        r = c.execute("SELECT name FROM geocache WHERE key=?", (key,)).fetchone()
        if r is not None:
            return r["name"]
    try:
        url = ("https://nominatim.openstreetmap.org/reverse?lat=%.5f&lon=%.5f"
               "&format=jsonv2&zoom=14&addressdetails=1" % (lat, lon))
        req = urllib.request.Request(
            url, headers={"User-Agent": "MilesByKC/2.0 (personal mileage journal)"})
        with urllib.request.urlopen(req, timeout=8) as res:
            j = json.loads(res.read().decode("utf-8"))
        time.sleep(1.1)  # Nominatim usage policy: max 1 req/s
    except Exception as e:
        print("Optional place lookup unavailable", flush=True)
        return ""
    a = j.get("address") or {}
    place = (a.get("city") or a.get("town") or a.get("village") or a.get("hamlet")
             or a.get("suburb") or a.get("county") or "")
    parts = [p for p in (a.get("road"), place) if p]
    name = ", ".join(parts)
    if not name and j.get("display_name"):
        name = ", ".join(j["display_name"].split(", ")[:2])
    with db() as c:
        c.execute("INSERT OR REPLACE INTO geocache(key,name) VALUES(?,?)", (key, name))
    return name


# ------------------------------------------------- push files to phone Downloads

def push_to_downloads(rel_path, name=None):
    """Save a workspace-relative file into the phone's Downloads folder via the
    Hermes Android capability server. Creds come from env (normal start) or
    capability.json (snapshot written at startup, survives env-less restarts)."""
    port = os.environ.get("HERMES_ANDROID_CAPABILITY_PORT", "")
    token = os.environ.get("HERMES_ANDROID_CAPABILITY_TOKEN", "")
    if not (port and token) and os.path.exists(CAP_FILE):
        try:
            with open(CAP_FILE) as f:
                snap = json.load(f)
            port = port or str(snap.get("port", ""))
            token = token or snap.get("token", "")
        except Exception:
            pass
    if not (port and token):
        return False
    payload = {"path": rel_path, "destination": "downloads"}
    if name:
        payload["name"] = name
    req = urllib.request.Request(
        "http://127.0.0.1:%s/file/save" % port,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json",
                 "Authorization": "Bearer " + token},
        method="POST")
    try:
        with urllib.request.urlopen(req, timeout=30) as res:
            out = json.loads(res.read().decode("utf-8"))
        return bool(out.get("success"))
    except Exception as e:
        print("Phone Downloads handoff unavailable", flush=True)
        return False


def parse_period(qs):
    zone_name = qs.get("timezone", [""])[0]
    offset = tz_value(qs.get("tz", [0])[0])
    zone = timezone_for(zone_name, offset)
    today = dt.datetime.now(zone).date()
    try:
        start = dt.date.fromisoformat(qs.get("from", [today.replace(day=1).isoformat()])[0])
        end = dt.date.fromisoformat(qs.get("to", [today.isoformat()])[0])
    except (ValueError, TypeError):
        raise APIError("Use valid YYYY-MM-DD export dates") from None
    if start > end or start.year < 2000 or end.year > 2100:
        raise APIError("The export date range is invalid")
    start_epoch = local_midnight_epoch(start, offset, zone_name)
    end_epoch = local_midnight_epoch(end+dt.timedelta(days=1), offset, zone_name)
    return start, end, start_epoch, end_epoch, zone_name, offset


def report_data(qs):
    start, end, first, last, timezone_name, offset = parse_period(qs)
    with LOCK, db() as c:
        odometer = float(sget(c, "odometer_m", "0"))
        auto_rate = sget(c, "auto_rate", "1") == "1"
        fixed_rate = float(sget(c, "tax_rate", "0.70"))
        driver, vehicle = sget(c, "driver"), sget(c, "vehicle")
        geocode_enabled = sget(c, "geocode_enabled", "0") == "1"
        # Manual records carry the actual selected date, independent of the
        # viewing timezone; captured GPS records use the requested tax timezone.
        shifts = c.execute("SELECT * FROM shifts WHERE deleted_at IS NULL AND "
                           "((recorded_date IS NOT NULL AND recorded_date>=? AND recorded_date<=?) OR "
                           "(recorded_date IS NULL AND start_ts>=? AND start_ts<?)) ORDER BY start_ts",
                           (start.isoformat(), end.isoformat(), first-2*86400, last+2*86400)).fetchall()
        gap_rows = c.execute("SELECT shift_id FROM gap_events WHERE status='open' AND ts_start<? AND ts_end>=?",(last,first)).fetchall()
        linked_gaps = {r["shift_id"] for r in c.execute("SELECT shift_id FROM gap_events WHERE status='open' AND shift_id IS NOT NULL")}
    rows, total, deduction, incomplete, unknown = [], 0.0, 0.0, 0, 0
    for row in shifts:
        trip = shift_dict(row, odometer)
        day = trip_day(row,timezone_name,offset)
        if not start <= day <= end:
            continue
        has_gap = trip["id"] in linked_gaps
        included = not trip["open"] and trip["reviewed"] and not has_gap and trip["label"] in BUSINESS_LABELS
        rate = rate_for_date(day) if auto_rate else fixed_rate
        business = trip["miles"] if included else 0.0
        total += business
        if included and rate is None:
            unknown += 1
        elif included:
            deduction += business*rate
        if trip["open"] or trip["review_required"] or has_gap:
            incomplete += 1
        start_place, end_place = trip["start_place"], trip["end_place"]
        if geocode_enabled and (not start_place or not end_place):
            with GEOCODE_LOCK:
                start_place = start_place or geocode(row["start_lat"], row["start_lon"])
                end_place = end_place or geocode(row["end_lat"], row["end_lon"])
        status = "active - excluded" if trip["open"] else "split at tax boundary - excluded" if trip["tax_boundary_review"] else "GPS gap - excluded" if has_gap else "review needed - excluded" if trip["review_required"] else "business" if included else "nonbusiness"
        rows.append({**trip, "date": day.isoformat(), "day": day.strftime("%a"),
                     "start_place": start_place, "end_place": end_place,
                     "business_mi": business, "rate": rate, "status": status,
                     "deduction": business*rate if included and rate is not None else None,
                     "vehicle": trip["vehicle"] or vehicle})
    return {"rows": rows, "driver": driver, "vehicle": vehicle, "from": start.isoformat(),
            "to": end.isoformat(), "timezone": timezone_name or "UTC offset %d minutes" % offset,
            "total_business_mi": round(total, 2),
            "estimated_deduction_usd": None if unknown else round(deduction, 2),
            "review_count": incomplete, "unknown_rate_count": unknown,
            "unresolved_gap_count": len(gap_rows),
            "rate_mode": "IRS per trip date" if auto_rate else "manual rate override"}


def csv_cell(value):
    # Neutralize spreadsheet formulas in user-controlled text. Do not corrupt
    # actual numeric values (negative coordinates, for example).
    if isinstance(value, str) and value.lstrip().startswith(("=", "+", "-", "@")):
        return "'"+value
    return value


def report_csv(report):
    out = io.StringIO(newline="")
    writer = csv.writer(out)
    writer.writerow(["Trip ID", "Date", "Classification", "Status", "Source", "Measurement",
                     "Business purpose / notes", "From", "To", "Vehicle", "Recorded miles",
                     "Vehicle odometer start", "Vehicle odometer end", "GPS counter start",
                     "GPS counter end", "Corrected total miles", "Correction reason", "Business miles",
                     "Rate USD per mile", "Estimated deduction USD", "Rate mode", "Report timezone"])
    for r in report["rows"]:
        actual = r["measurement_type"] == "vehicle_odometer"
        gps = r["measurement_type"] == "gps_distance"
        values = [r["id"], r["date"], r["label"], r["status"], r["source"], r["measurement_type"],
                  r["notes"], r["start_place"], r["end_place"], r["vehicle"], r["miles"],
                  r["start_mi"] if actual else "", r["end_mi"] if actual else "",
                  r["start_mi"] if gps else "", r["end_mi"] if gps else "",
                  r["correction_miles"], r["correction_reason"], r["business_mi"],
                  r["rate"], round(r["deduction"], 2) if r["deduction"] is not None else "",
                  report["rate_mode"], report["timezone"]]
        writer.writerow([csv_cell(value) for value in values])
    return ("\ufeff"+out.getvalue()).encode("utf-8")


def make_pdf(path, report):
    import reportlab
    from reportlab.lib import colors
    from reportlab.lib.pagesizes import letter, landscape
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import inch
    from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.ttfonts import TTFont
    # Embed portable fonts rather than relying on each phone/PDF viewer's
    # substitute for the PDF base fonts. ReportLab distributes these fonts.
    with PDF_FONT_LOCK:
        if "MilesByKCSans" not in pdfmetrics.getRegisteredFontNames():
            font_dir = os.path.join(os.path.dirname(reportlab.__file__),"fonts")
            for name,file in (("MilesByKCSans","Vera.ttf"),("MilesByKCSansBold","VeraBd.ttf"),
                              ("MilesByKCSansItalic","VeraIt.ttf"),("MilesByKCSansBoldItalic","VeraBI.ttf")):
                pdfmetrics.registerFont(TTFont(name,os.path.join(font_dir,file)))
            pdfmetrics.registerFontFamily("MilesByKCSans",normal="MilesByKCSans",bold="MilesByKCSansBold",
                                          italic="MilesByKCSansItalic",boldItalic="MilesByKCSansBoldItalic")
    styles = getSampleStyleSheet()
    for name in styles.byName:
        styles[name].fontName = "MilesByKCSansBold" if name.startswith("Heading") or name == "Title" else "MilesByKCSans"
    cell = ParagraphStyle("cell", parent=styles["Normal"], fontSize=7.5, leading=9)
    note = ParagraphStyle("note", parent=cell, textColor=colors.HexColor("#444444"))
    def para(value, style=cell):
        return Paragraph(escape(str(value or "")).replace("\n", "<br/>"), style)
    story = [Paragraph("Miles by KC - Mileage journal", styles["Title"]),
             para("Driver: %s | Vehicle: %s | Period: %s to %s" %
                  (report["driver"] or "Not supplied", report["vehicle"] or "See trip rows", report["from"], report["to"])),
             para("Timezone: %s | Rate: %s | Generated: %s UTC" %
                  (report["timezone"], report["rate_mode"], dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M"))), Spacer(1, 10)]
    data = [[para(x) for x in ["Date", "Category / status", "Purpose / notes", "From / To", "Distance evidence", "Business mi", "Rate / estimate"]]]
    for row in report["rows"]:
        actual = row["measurement_type"] == "vehicle_odometer"
        evidence_label = "Vehicle odo" if actual else "GPS counter" if row["measurement_type"] == "gps_distance" else "Legacy counter (type unverified)"
        evidence = "%s %.2f to %.2f" % (evidence_label,row["start_mi"], row["end_mi"])
        evidence += "\nSource: "+row["source"]
        if row["correction_miles"] is not None:
            evidence += "\nCorrected total: %.2f mi\n%s" % (row["correction_miles"], row["correction_reason"])
        notes = row["notes"]+("\nVehicle: "+row["vehicle"] if row["vehicle"] else "")
        rate = "Unknown" if row["rate"] is None else "$%.3f/mi" % row["rate"]
        if row["deduction"] is not None:
            rate += "\n$%.2f" % row["deduction"]
        data.append([para(x) for x in [row["date"], row["label"]+"\n"+row["status"], notes,
                     (row["start_place"] or "Not supplied")+"\nto "+(row["end_place"] or "Not supplied"),
                     evidence, "%.2f" % row["business_mi"], rate]])
    widths = [0.90, 1.35, 2.15, 2.10, 1.75, .75, 1.0]
    table = Table(data, repeatRows=1, colWidths=[x*inch for x in widths], splitByRow=1, splitInRow=1)
    table.setStyle(TableStyle([("BACKGROUND", (0,0),(-1,0),colors.HexColor("#e4edf7")),
                              ("VALIGN",(0,0),(-1,-1),"TOP"),
                              ("GRID",(0,0),(-1,-1),.35,colors.HexColor("#cbd5e1")),
                              ("TOPPADDING",(0,0),(-1,-1),5), ("BOTTOMPADDING",(0,0),(-1,-1),5)]))
    story += [table, Spacer(1,10), para("Reviewed business miles: %.2f" % report["total_business_mi"], styles["Heading3"])]
    if report["estimated_deduction_usd"] is None:
        estimate = "Deduction estimate unavailable: a business trip has no verified rate for its date."
    else:
        estimate = "Estimated mileage deduction: $%.2f (deduction amount, not tax savings)." % report["estimated_deduction_usd"]
    story += [para(estimate), Spacer(1,8), para(
        "Active, unclassified and unreviewed trips are excluded from business totals. "
        "Review needed: %d. Unresolved GPS intervals: %d. Personal and commuting trips are not business miles. "
        "GPS counters are cumulative phone measurements, not vehicle dashboard odometers. "
        "Corrections retain the original measurements. Record date, destination, business purpose and distance; "
        "keep supporting records and vehicle annual totals. Classification is the driver's responsibility. "
        "Trips crossing a tax year or mileage-rate change must be replaced with separately verified records for each date; "
        "the app cannot allocate unmeasured distance across that boundary. "
        "This journal does not determine deductibility or certify tax compliance." % (report["review_count"],report["unresolved_gap_count"]), note)]
    SimpleDocTemplate(path, title="Miles by KC - Mileage journal", author="Miles by KC",
                      pagesize=landscape(letter), leftMargin=.5*inch, rightMargin=.5*inch,
                      topMargin=.5*inch, bottomMargin=.5*inch).build(story)


STATIC = {"/": ("index.html", "text/html; charset=utf-8"),
          "/index.html": ("index.html", "text/html; charset=utf-8"),
          "/privacy.html": ("privacy.html", "text/html; charset=utf-8"),
          "/manifest.json": ("manifest.json", "application/manifest+json"),
          "/sw.js": ("sw.js", "application/javascript"),
          "/static/app.js": ("static/app.js", "application/javascript"),
          "/static/mileage-core.js": ("static/mileage-core.js", "application/javascript"),
          "/static/style.css": ("static/style.css", "text/css"),
          "/static/icon.svg": ("static/icon.svg", "image/svg+xml"),
          "/static/icons/icon-192.png": ("static/icons/icon-192.png", "image/png"),
          "/static/icons/icon-512.png": ("static/icons/icon-512.png", "image/png"),
          "/static/icons/icon-maskable-512.png": ("static/icons/icon-maskable-512.png", "image/png")}


class Handler(BaseHTTPRequestHandler):
    timeout = 15
    def log_message(self, fmt, *args):
        # Avoid putting trip/date query contents or driver data in server logs.
        pass

    def _send(self, code, body, ctype="application/json; charset=utf-8", disposition=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        if disposition:
            self.send_header("Content-Disposition", disposition)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _json(self, obj, code=200):
        self._send(code, json.dumps(obj, allow_nan=False).encode("utf-8"))

    def _guard(self):
        host = self.headers.get("Host", "")
        port = self.server.server_port
        allowed = {"localhost:%d" % port, "127.0.0.1:%d" % port, "[::1]:%d" % port}
        if port == 80:
            allowed.update({"localhost", "127.0.0.1", "[::1]"})
        if host.lower() not in allowed:
            raise APIError("Use this app through localhost on your phone", 403)
        origin = self.headers.get("Origin")
        if origin and origin != "http://"+host:
            raise APIError("Cross-origin access is not allowed", 403)
        if self.headers.get("Sec-Fetch-Site") == "cross-site":
            raise APIError("Cross-site access is not allowed", 403)

    def _body(self):
        if self.headers.get_content_type() != "application/json":
            raise APIError("Content-Type must be application/json", 415)
        if self.headers.get("Transfer-Encoding"):
            raise APIError("Chunked request bodies are not supported")
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            raise APIError("Invalid request length") from None
        if not 0 <= length <= MAX_BODY:
            raise APIError("Request body too large", 413)
        try:
            def reject(value):
                raise ValueError("non-finite number")
            value = json.loads(self.rfile.read(length) or b"{}", parse_constant=reject)
        except (ValueError, UnicodeDecodeError):
            raise APIError("Request must contain valid JSON") from None
        if not isinstance(value, dict):
            raise APIError("Request must be a JSON object")
        return value

    def _run(self, method):
        try:
            self._guard()
            method()
        except APIError as exc:
            self._json({"ok": False, "error": str(exc)}, exc.code)
        except (ValueError, TypeError, OverflowError):
            self._json({"ok": False, "error": "Invalid request value"}, 400)
        except ImportError:
            self._json({"ok": False, "error": "PDF export needs reportlab; install the project requirements"}, 503)
        except sqlite3.Error:
            self._json({"ok": False, "error": "Could not save or read the mileage database. Retry; your pending points remain on this device."}, 503)

    def do_GET(self):
        self._run(self._get)

    def do_POST(self):
        self._run(self._post)

    def _get(self):
        parsed = urlparse(self.path)
        path, qs = parsed.path, parse_qs(parsed.query)
        if path in STATIC:
            file, ctype = STATIC[path]
            try:
                with open(os.path.join(BASE, file), "rb") as fh:
                    self._send(200, fh.read(), ctype)
            except FileNotFoundError:
                raise APIError("File not found", 404) from None
            return
        if path == "/healthz":
            return self._json({"ok": True, "app": "uber-miles", "ts": time.time(), "version": 2})
        if path == "/api/state":
            return self._state(qs)
        if path == "/api/trips":
            limit = int(finite(qs.get("limit", [60])[0], "limit", 1, 500))
            offset = int(finite(qs.get("offset", [0])[0], "offset", 0, 1000000))
            where, params = "deleted_at IS NULL", []
            if "from" in qs or "to" in qs:
                start, end, first, last, zone, tz = parse_period(qs)
                where += " AND ((recorded_date>=? AND recorded_date<=?) OR (recorded_date IS NULL AND start_ts>=? AND start_ts<?))"
                params += [start.isoformat(), end.isoformat(), first-2*86400, last+2*86400]
            if "label" in qs and qs["label"][0] not in ("", "all"):
                where += " AND label=?"
                params.append(label_value(qs["label"][0]))
            with LOCK, db() as c:
                odometer = float(sget(c, "odometer_m", "0"))
                if "from" in qs or "to" in qs or qs.get("review",[""])[0] == "1":
                    rows = c.execute("SELECT * FROM shifts WHERE "+where+" ORDER BY start_ts DESC,id DESC",params).fetchall()
                    if "from" in qs or "to" in qs:
                        rows = [row for row in rows if start <= trip_day(row,zone,tz) <= end]
                    if qs.get("review",[""])[0] == "1":
                        rows = [row for row in rows if shift_dict(row,odometer)["review_required"]]
                    rows = rows[offset:offset+limit+1]
                else:
                    rows = c.execute("SELECT * FROM shifts WHERE "+where+" ORDER BY start_ts DESC,id DESC LIMIT ? OFFSET ?",params+[limit+1,offset]).fetchall()
                trips = [shift_dict(row, odometer) for row in rows[:limit]]
            return self._json({"ok": True, "trips": trips, "has_more": len(rows)>limit})
        if path == "/api/gaps":
            with LOCK, db() as c:
                rows = c.execute("SELECT * FROM gap_events WHERE status='open' ORDER BY ts_start").fetchall()
            return self._json({"ok": True, "gaps": [{"id": r["id"], "ts_start": r["ts_start"], "ts_end": r["ts_end"],
                               "est_mi": None, "shift_id": r["shift_id"], "message": "Distance was not measured; verify against vehicle records."} for r in rows]})
        if path == "/api/backup":
            return self._backup()
        if path in ("/api/export/csv", "/api/export/pdf"):
            report = report_data(qs)
            stem = "Miles-by-KC-Mileage-%s-to-%s" % (report["from"], report["to"])
            if path.endswith("csv"):
                return self._send(200, report_csv(report), "text/csv; charset=utf-8", 'attachment; filename="'+stem+'.csv"')
            name = stem+"-"+uuid.uuid4().hex[:8]+".pdf"
            make_pdf(os.path.join(PDF_DIR, name), report)
            # The browser download works on every host. Hermes' optional handoff
            # is used only when this is its original workspace layout.
            saved = push_to_downloads("mileage/pdfs/"+name) if os.path.basename(BASE) == "mileage" else False
            return self._json({"ok": True, "url": "/pdfs/"+name, "file": "pdfs/"+name,
                               "downloads": saved, "trips": len(report["rows"]),
                               **{k: report[k] for k in ("total_business_mi", "estimated_deduction_usd", "review_count", "unknown_rate_count", "unresolved_gap_count", "rate_mode")}})
        if path == "/api/pdfs":
            files = [{"name": name, "size": os.path.getsize(os.path.join(PDF_DIR,name)), "mtime": os.path.getmtime(os.path.join(PDF_DIR,name))}
                     for name in os.listdir(PDF_DIR) if re.fullmatch(r"[A-Za-z0-9._-]+\.pdf", name)]
            return self._json({"ok": True, "pdfs": sorted(files, key=lambda r: -r["mtime"])})
        if path.startswith("/pdfs/"):
            name = path[len("/pdfs/"):]
            if not re.fullmatch(r"[A-Za-z0-9._-]+\.pdf", name):
                raise APIError("File not found", 404)
            try:
                with open(os.path.join(PDF_DIR,name), "rb") as fh:
                    return self._send(200, fh.read(), "application/pdf", 'inline; filename="'+name+'"')
            except FileNotFoundError:
                raise APIError("File not found", 404) from None
        raise APIError("Not found", 404)

    def _state(self, qs):
        tz = tz_value(qs.get("tz", [0])[0])
        zone = qs.get("timezone", [""])[0]
        today = local_day(time.time(), tz, zone)
        with LOCK, db() as c:
            odometer = float(sget(c,"odometer_m","0"))
            active = open_shift_row(c)
            last_ts = float(sget(c,"last_ts","0"))
            today_mi = month_mi = 0.0
            review_count = 0
            linked_gaps = {r["shift_id"] for r in c.execute("SELECT shift_id FROM gap_events WHERE status='open' AND shift_id IS NOT NULL")}
            for row in c.execute("SELECT * FROM shifts WHERE deleted_at IS NULL"):
                trip = shift_dict(row, odometer)
                review_count += int(trip["review_required"] and not trip["open"])
                if trip["open"] or trip["review_required"] or trip["id"] in linked_gaps or trip["label"] not in BUSINESS_LABELS:
                    continue
                day = trip_day(row,zone,tz)
                if day.year == today.year and day.month == today.month:
                    month_mi += trip["miles"]
                if day == today:
                    today_mi += trip["miles"]
            gaps = c.execute("SELECT COUNT(*) FROM gap_events WHERE status='open'").fetchone()[0]
            self._json({"ok": True, "odometer_mi": round(odometer*MI_PER_M,2), "today_mi": round(today_mi,2),
                        "month_mi": round(month_mi,2), "review_count": review_count, "gaps_open": gaps,
                        "gaps_est_mi": None, "active": shift_dict(active,odometer) if active else None,
                        "auto_detect": sget(c,"auto_detect","0") == "1", "auto_rate": sget(c,"auto_rate","1") == "1",
                        "tax_rate": float(sget(c,"tax_rate","0.70")), "current_rate": rate_for_date(today),
                        "gps_age_s": round(max(0,time.time()-last_ts),1) if last_ts else None,
                        "gps_stale": not last_ts or time.time()-last_ts > MAX_TRACKING_GAP,
                        "driver": sget(c,"driver"), "vehicle": sget(c,"vehicle"),
                        "timezone": sget(c,"timezone") or zone, "geocode_enabled": sget(c,"geocode_enabled","0") == "1",
                        "support_url": support_url()})

    def _backup(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = os.path.join(directory,"mileage-backup.db")
            # SQLite's online backup API includes a consistent snapshot; raw
            # file copying can lose uncheckpointed transactions.
            with LOCK, db() as source, closing(sqlite3.connect(destination)) as target:
                source.backup(target)
            with open(destination,"rb") as fh:
                body = fh.read()
        name = "Miles-by-KC-backup-"+dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d-%H%M%S")+".db"
        self._send(200,body,"application/vnd.sqlite3",'attachment; filename="'+name+'"')

    def _post(self):
        path = urlparse(self.path).path
        body = self._body()
        if path == "/api/point":
            return self._point(body)
        if path == "/api/clientlog":
            level = text_value(body.get("level", "info"), "level", 40)
            message = text_value(body.get("msg", ""), "msg", 500)
            with LOCK, db() as c:
                c.execute("INSERT INTO client_logs(received,level,msg) VALUES(?,?,?)", (time.time(),level,message))
                c.execute("DELETE FROM client_logs WHERE id < (SELECT COALESCE(MAX(id),0)-1000 FROM client_logs)")
            return self._json({"ok": True})
        if path == "/api/settings":
            return self._settings(body)
        if path in ("/api/shift/start", "/api/shift/stop"):
            return self._shift(path.endswith("start"), body)
        if path == "/api/trips":
            return self._manual(body)
        match = re.fullmatch(r"/api/trips/(\d+)", path)
        if match:
            return self._edit(int(match[1]), body)
        match = re.fullmatch(r"/api/gaps/(\d+)", path)
        if match:
            if body.get("action") != "dismiss":
                raise APIError("Verify the trip's TOTAL distance using vehicle records and edit that trip, or add a manual trip. A GPS-gap estimate cannot be recorded as business miles.")
            with LOCK, db() as c:
                gap = c.execute("SELECT * FROM gap_events WHERE id=?", (int(match[1]),)).fetchone()
                if gap is None:
                    raise APIError("Gap not found", 404)
                if gap["status"] == "open":
                    c.execute("UPDATE gap_events SET status='dismissed' WHERE id=?", (gap["id"],))
            return self._json({"ok": True})
        raise APIError("Not found", 404)

    def _point(self, body):
        now = time.time()
        ts = finite(body.get("ts"), "ts", now-TS_CLAMP_BACK, now+60)
        lat = finite(body.get("lat"), "lat", -90, 90)
        lon = finite(body.get("lon"), "lon", -180, 180)
        acc = finite(body["acc"], "acc", 0, 100000) if body.get("acc") is not None else None
        speed = finite(body["speed"], "speed", 0, 1000) if body.get("speed") is not None else None
        canonical = json.dumps([ts,lat,lon,acc,speed], separators=(",", ":"), allow_nan=False)
        fingerprint = hashlib.sha256(canonical.encode()).hexdigest()
        point_id = text_value(body.get("point_id", "legacy-"+fingerprint), "point_id", 160)
        if not point_id:
            raise APIError("point_id cannot be empty")
        duplicate = False
        with LOCK, db() as c:
            receipt = c.execute("SELECT * FROM point_receipts WHERE point_id=?", (point_id,)).fetchone()
            if receipt:
                if receipt["fingerprint"] != fingerprint:
                    raise APIError("point_id was already used for a different capture", 409)
                result, duplicate = json.loads(receipt["result"]), True
            else:
                result = ingest_point(c,ts,lat,lon,acc,speed)
                c.execute("INSERT INTO raw_points(ts,received,lat,lon,acc,speed,accepted) VALUES(?,?,?,?,?,?,?)",
                          (ts,now,lat,lon,acc,speed,int(result["counted"])))
                c.execute("INSERT INTO point_receipts(point_id,fingerprint,received,result) VALUES(?,?,?,?)",
                          (point_id,fingerprint,now,json.dumps(result,allow_nan=False)))
        self._json({"ok": True, "result": result, "duplicate": duplicate})

    def _settings(self, body):
        changes = {}
        for key in ("driver", "vehicle"):
            if key in body:
                changes[key] = text_value(body[key],key,160)
        for key in ("auto_detect", "auto_rate", "geocode_enabled"):
            if key in body:
                changes[key] = "1" if bool_value(body[key],key) else "0"
        if "tax_rate" in body:
            changes["tax_rate"] = finite(body["tax_rate"],"tax_rate",0,10)
            if "auto_rate" not in body:
                changes["auto_rate"] = "0"
        if "timezone" in body:
            timezone_for(body["timezone"])
            changes["timezone"] = body["timezone"]
        with LOCK, db() as c:
            for key,value in changes.items():
                sset(c,key,value)
            if changes.get("auto_detect") == "0":
                active = open_shift_row(c)
                if active is not None and active["auto"]:
                    now = time.time()
                    last_fix = max(active["start_ts"],float(sget(c,"last_ts","0")))
                    record_gap_event(c,last_fix,now,0,float(sget(c,"odometer_m","0")),active["id"])
                    close_auto_shift(c,active,float(sget(c,"odometer_m","0")),time.time())
        self._json({"ok": True})

    def _shift(self, start, body):
        label = label_value(body.get("label", "Uber")) if start else None
        zone = body.get("timezone", "")
        tz = tz_value(body.get("tz",0))
        timezone_for(zone,tz)
        notes = text_value(body.get("notes", ""), "notes")
        with LOCK, db() as c:
            active = open_shift_row(c)
            odometer = float(sget(c,"odometer_m","0"))
            lat = float(sget(c,"last_lat")) if sget(c,"last_lat") else None
            lon = float(sget(c,"last_lon")) if sget(c,"last_lon") else None
            if start and active is None:
                cur = c.execute("INSERT INTO shifts(start_ts,start_m,label,notes,auto,start_lat,start_lon,source,timezone,tz_offset,vehicle) "
                                "VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                                (time.time(),odometer,label,notes,0,lat,lon,"gps",zone,tz,sget(c,"vehicle")))
                active = c.execute("SELECT * FROM shifts WHERE id=?",(cur.lastrowid,)).fetchone()
                audit(c,"start",after=active)
                # The first post-start fix establishes a fresh anchor; never
                # count the path from a position captured before Start.
                sset(c,"last_lat","")
                sset(c,"last_lon","")
                sset(c,"tracking_boundary_ts",active["start_ts"])
            elif not start and active is not None:
                before = active
                stopped_at = time.time()
                # A frozen browser may be stopped before another GPS callback
                # arrives. Preserve the missing tail even without a later fix.
                last_fix = max(active["start_ts"],float(sget(c,"last_ts","0")))
                record_gap_event(c,last_fix,stopped_at,0,odometer,active["id"])
                c.execute("UPDATE shifts SET end_ts=?,end_m=?,end_lat=?,end_lon=? WHERE id=?",
                          (stopped_at,odometer,lat,lon,active["id"]))
                active = c.execute("SELECT * FROM shifts WHERE id=?",(active["id"],)).fetchone()
                audit(c,"stop",before,active)
            if zone:
                sset(c,"timezone",zone)
            result = shift_dict(active,odometer) if active else None
        self._json({"ok": True, "active" if start else "stopped": result})

    def _manual(self, body):
        try:
            day = dt.date.fromisoformat(body.get("date", ""))
        except (TypeError,ValueError):
            raise APIError("Enter a valid trip date") from None
        zone, tz = body.get("timezone", ""), tz_value(body.get("tz",0))
        if day.year < 2000 or day > local_day(time.time(),tz,zone):
            raise APIError("Trip date must be between 2000 and today")
        start_mi = finite(body.get("start_mi"),"starting odometer",0,10000000)
        end_mi = finite(body.get("end_mi"),"ending odometer",start_mi,10000000)
        if end_mi-start_mi > 5000:
            raise APIError("Check the odometer readings; a single trip cannot exceed 5,000 miles")
        label = label_value(body.get("label", "Unclassified"))
        notes = text_value(body.get("notes", ""),"notes")
        start_place = text_value(body.get("start_place", ""),"start_place",300)
        end_place = text_value(body.get("end_place", ""),"end_place",300)
        request_id = text_value(body["request_id"],"request_id",160) if body.get("request_id") else None
        # Noon in the selected timezone, rather than UTC date arithmetic across DST.
        ts = dt.datetime.combine(day,dt.time(12),timezone_for(zone,tz)).timestamp()
        reviewed = label != "Unclassified" and (label not in BUSINESS_LABELS or bool(notes and start_place and end_place))
        with LOCK, db() as c:
            existing = c.execute("SELECT * FROM shifts WHERE request_id=?",(request_id,)).fetchone() if request_id else None
            if existing:
                # A retry of the same manual save is idempotent; reject reusing
                # the ID for edited input instead of silently discarding changes.
                same = (existing["recorded_date"]==day.isoformat() and existing["label"]==label and existing["notes"]==notes
                        and existing["start_place"]==start_place and existing["end_place"]==end_place
                        and abs(existing["start_m"]*MI_PER_M-start_mi)<.00001
                        and abs(existing["end_m"]*MI_PER_M-end_mi)<.00001)
                if not same:
                    raise APIError("This save ID already belongs to a different trip",409)
                result = shift_dict(existing,end_mi/MI_PER_M)
            else:
                cur = c.execute("INSERT INTO shifts(start_ts,end_ts,start_m,end_m,label,notes,auto,source,reviewed,start_place,end_place,recorded_date,timezone,tz_offset,request_id,vehicle) "
                                "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                                (ts,ts,start_mi/MI_PER_M,end_mi/MI_PER_M,label,notes,0,"manual",int(reviewed),start_place,end_place,day.isoformat(),zone,tz,request_id,sget(c,"vehicle")))
                row = c.execute("SELECT * FROM shifts WHERE id=?",(cur.lastrowid,)).fetchone()
                audit(c,"manual_create",after=row)
                result = shift_dict(row,end_mi/MI_PER_M)
        self._json({"ok": True, "trip": result})

    def _edit(self, trip_id, body):
        with LOCK, db() as c:
            row = c.execute("SELECT * FROM shifts WHERE id=?",(trip_id,)).fetchone()
            if row is None or (row["deleted_at"] is not None and not body.get("restore")):
                raise APIError("Trip not found",404)
            if row["end_ts"] is None:
                raise APIError("End this trip before reviewing, correcting or deleting it",409)
            if body.get("delete"):
                bool_value(body["delete"],"delete")
                c.execute("UPDATE shifts SET deleted_at=? WHERE id=?",(time.time(),trip_id))
                after = c.execute("SELECT * FROM shifts WHERE id=?",(trip_id,)).fetchone()
                audit(c,"delete",row,after)
                result = {"ok": True,"deleted":trip_id}
            elif body.get("restore"):
                bool_value(body["restore"],"restore")
                c.execute("UPDATE shifts SET deleted_at=NULL WHERE id=?",(trip_id,))
                after = c.execute("SELECT * FROM shifts WHERE id=?",(trip_id,)).fetchone()
                audit(c,"restore",row,after)
                result = {"ok": True,"trip":shift_dict(after,float(sget(c,"odometer_m","0")))}
            else:
                updates = {}
                if "label" in body:
                    updates["label"] = label_value(body["label"])
                for key,limit in (("notes",2000),("start_place",300),("end_place",300),("vehicle",160)):
                    if key in body:
                        updates[key] = text_value(body[key],key,limit)
                if "date" in body:
                    if row["source"] != "manual":
                        raise APIError("GPS capture dates cannot be overwritten; add a documented manual replacement if needed")
                    try:
                        day = dt.date.fromisoformat(body["date"])
                    except (TypeError,ValueError):
                        raise APIError("Enter a valid trip date") from None
                    if day.year < 2000 or day > local_day(time.time(),row["tz_offset"],row["timezone"]):
                        raise APIError("Trip date must be between 2000 and today")
                    timestamp = dt.datetime.combine(day,dt.time(12),timezone_for(row["timezone"],row["tz_offset"])).timestamp()
                    updates.update(recorded_date=day.isoformat(),start_ts=timestamp,end_ts=timestamp)
                if "timezone" in body:
                    timezone_for(body["timezone"])
                    updates["timezone"] = body["timezone"]
                if "correction_miles" in body:
                    updates["correction_miles"] = None if body["correction_miles"] is None else finite(body["correction_miles"],"corrected total miles",0,5000)
                    reason = text_value(body.get("correction_reason", ""),"correction_reason",500)
                    if len(reason)<3:
                        raise APIError("Explain the source/reason for this mileage correction")
                    updates["correction_reason"] = reason
                if updates:
                    updates["reviewed"] = 0  # edits require a fresh explicit review
                if "reviewed" in body:
                    updates["reviewed"] = int(bool_value(body["reviewed"],"reviewed"))
                merged = {**dict(row),**updates}
                if updates.get("reviewed"):
                    if merged["label"] == "Unclassified":
                        raise APIError("Choose a trip classification before marking reviewed")
                    if merged["label"] in BUSINESS_LABELS and not all(merged[key].strip() for key in ("notes","start_place","end_place")):
                        raise APIError("Business trips need a purpose, start place and destination before review")
                    if merged["source"] == "estimated" and merged["correction_miles"] is None:
                        raise APIError("Verify and enter the total miles and a correction reason for this old estimated trip")
                    if crosses_tax_boundary(merged):
                        raise APIError("This trip crosses a tax year or mileage-rate change. Replace it with separate verified manual records for each date; do not guess the split.")
                    has_gap = c.execute("SELECT 1 FROM gap_events WHERE shift_id=? AND status='open'",(trip_id,)).fetchone()
                    if has_gap and merged["correction_miles"] is None:
                        raise APIError("Review this trip's GPS gap first: verify the TOTAL miles and enter a correction, or dismiss the gap after checking your records")
                    if has_gap and merged["correction_miles"] is not None:
                        c.execute("UPDATE gap_events SET status='resolved' WHERE shift_id=? AND status='open'",(trip_id,))
                if updates:
                    c.execute("UPDATE shifts SET "+",".join(key+"=?" for key in updates)+" WHERE id=?",[*updates.values(),trip_id])
                after = c.execute("SELECT * FROM shifts WHERE id=?",(trip_id,)).fetchone()
                if updates:
                    audit(c,"edit",row,after)
                result = {"ok": True,"trip":shift_dict(after,float(sget(c,"odometer_m","0")))}
        self._json(result)


def main():
    init_db()
    port = os.environ.get("HERMES_ANDROID_CAPABILITY_PORT", "")
    token = os.environ.get("HERMES_ANDROID_CAPABILITY_TOKEN", "")
    if port and token:
        try:
            descriptor = os.open(CAP_FILE,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
            os.chmod(CAP_FILE,0o600)
            with os.fdopen(descriptor,"w") as file:
                json.dump({"port":port,"token":token},file)
        except OSError:
            print("Optional phone Downloads credentials could not be saved",flush=True)
    server = ThreadingHTTPServer((HOST,PORT),Handler)
    print("Miles by KC on http://localhost:%d (this device only)" % server.server_port,flush=True)
    try:
        server.serve_forever()
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
