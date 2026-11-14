#!/usr/bin/env python3
"""Uber Miles — records the miles this phone travels, tags Uber shifts, and
exports IRS-style mileage-log PDFs for tax reporting.

Run:   python3 server.py          (serves on 0.0.0.0:8531)
Env:   MILEAGE_DB   override sqlite path
       MILEAGE_PORT override port
"""
import calendar
import datetime as dt
import json
import math
import os
import re
import sqlite3
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

BASE = os.path.dirname(os.path.abspath(__file__))
DB_PATH = os.environ.get("MILEAGE_DB") or os.path.join(BASE, "mileage.db")
PDF_DIR = os.path.join(BASE, "pdfs")
PORT = int(os.environ.get("MILEAGE_PORT", "8531"))
CAP_FILE = os.path.join(BASE, "capability.json")  # snapshot of Android capability creds

MI_PER_M = 0.00062137112
ACC_MAX = 40.0          # ignore GPS fixes worse than this (m)
STEP_MIN = 3.0          # noise floor (m)
STEP_MAX = 800.0        # jump cap for DENSE fixes (dt <= DENSE_DT) = GPS teleport
SPEED_MAX = 45.0        # m/s implied-speed cap (~100 mph)
DENSE_DT = 10.0         # fixes arriving within this of the last position = live tab
BRIDGE_MAX_GAP = 7200.0 # bridge throttled/frozen-tab gaps up to 2 h
BRIDGE_MIN_DIST = 150.0 # min displacement to count a bridged gap (m)
BRIDGE_MIN_IMPLIED = 0.5
AUTO_START_SPEED = 3.0  # m/s (~6.7 mph) sustained -> auto-open a shift
MOVING_SPEED = 1.5      # m/s considered "still driving"
IDLE_CLOSE = 240.0      # seconds idle before an auto-shift closes
GAP_MIN_GAP = 120.0     # gap length that makes a frozen-tab gap worth flagging (s)
GAP_MIN_SPEED = 5.0     # m/s (~11 mph) cached device speed that makes a gap suspicious
TS_CLAMP_BACK = 14400.0 # accept client-buffered points up to 4 h old

LOCK = threading.Lock()


def db():
    conn = sqlite3.connect(DB_PATH, timeout=20)
    conn.row_factory = sqlite3.Row
    return conn


def init_db():
    os.makedirs(PDF_DIR, exist_ok=True)
    with LOCK, db() as c:
        c.executescript(
            """
            CREATE TABLE IF NOT EXISTS points(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              ts REAL NOT NULL, lat REAL, lon REAL, acc REAL, speed REAL, step_m REAL);
            CREATE TABLE IF NOT EXISTS raw_points(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              ts REAL NOT NULL, received REAL, lat REAL, lon REAL, acc REAL, speed REAL,
              accepted INTEGER);
            CREATE TABLE IF NOT EXISTS client_logs(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              received REAL, level TEXT, msg TEXT);
            CREATE TABLE IF NOT EXISTS shifts(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              start_ts REAL NOT NULL, end_ts REAL,
              start_m REAL NOT NULL, end_m REAL,
              label TEXT DEFAULT 'Uber', notes TEXT DEFAULT '',
              auto INTEGER DEFAULT 0);
            CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE IF NOT EXISTS gap_events(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              ts_start REAL NOT NULL, ts_end REAL NOT NULL,
              speed REAL NOT NULL, est_m REAL NOT NULL, odo_m REAL NOT NULL,
              status TEXT DEFAULT 'open', shift_id INTEGER);
            CREATE TABLE IF NOT EXISTS geocache(key TEXT PRIMARY KEY, name TEXT);
            """
        )
        cols = {r["name"] for r in c.execute("PRAGMA table_info(shifts)")}
        for col in ("start_lat", "start_lon", "end_lat", "end_lon"):
            if col not in cols:
                c.execute("ALTER TABLE shifts ADD COLUMN %s REAL" % col)
        defaults = {
            "auto_detect": "1",
            "tax_rate": "0.70",
            "auto_rate": "1",
            "driver": "",
            "vehicle": "",
            "odometer_m": "0",
            "last_lat": "",
            "last_lon": "",
            "last_ts": "0",
            "last_moving_ts": "0",
        }
        for k, v in defaults.items():
            c.execute("INSERT OR IGNORE INTO settings(key,value) VALUES(?,?)", (k, v))


def sget(c, k, default=""):
    r = c.execute("SELECT value FROM settings WHERE key=?", (k,)).fetchone()
    return r["value"] if r is not None else default


def sset(c, k, v):
    c.execute(
        "INSERT INTO settings(key,value) VALUES(?,?) "
        "ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        (k, str(v)),
    )


def hav_m(lat1, lon1, lat2, lon2):
    R = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(min(1.0, a)))


def open_shift_row(c):
    return c.execute("SELECT * FROM shifts WHERE end_ts IS NULL ORDER BY start_ts DESC LIMIT 1").fetchone()


def step_decision(prev, ts, lat, lon, acc, speed):
    """Classify the move from the last unique fix to this fix.

    prev = (pos_ts, lat, lon, speed) of the last unique fix.
    Returns (kind, dist_m):
      stale      cached re-send (identical position+speed): ignore, keep prev
      stationary sub-noise jitter: keep position, refresh heartbeat only
      count      real displacement: add dist to the odometer
      reseed     implausible jump / gap too long: restart tracking here
    """
    p_ts, p_lat, p_lon, p_speed = prev
    if (speed is not None and p_speed is not None
            and abs(lat - p_lat) < 1e-9 and abs(lon - p_lon) < 1e-9
            and abs(speed - p_speed) < 1e-9):
        return "stale", 0.0
    dt = ts - p_ts
    if dt < 0:
        return "stale", 0.0
    dist = hav_m(p_lat, p_lon, lat, lon)
    if dt > BRIDGE_MAX_GAP:
        return "reseed", dist
    if dist < STEP_MIN:
        return "stationary", dist
    implied = dist / dt if dt > 0 else 0.0
    if implied > SPEED_MAX:
        return "reseed", dist
    if dt <= DENSE_DT:
        acc_ok = acc is None or dist >= 0.6 * acc
        moving_ok = (speed is not None and speed >= 0.8) or (speed is None and implied >= 1.0)
        if dist <= STEP_MAX and moving_ok and acc_ok:
            return "count", dist
        return "reseed", dist
    # Bridged gap: tab was throttled/frozen while the phone travelled.
    # Straight-line displacement is a lower bound; it never overcounts.
    if dist < max(BRIDGE_MIN_DIST, 0.6 * (acc or 0.0)) or implied < BRIDGE_MIN_IMPLIED:
        return "reseed", dist
    ends_moving = ((speed is not None and speed >= 0.8)
                   or (p_speed is not None and p_speed >= 0.8))
    if not ends_moving and dist < 1000.0:
        return "reseed", dist
    return "count", dist


def ingest_point(c, ts, lat, lon, acc, speed):
    """Filter a GPS fix, advance the device odometer, run auto-shift logic."""
    now = time.time()
    ts = min(max(ts, now - TS_CLAMP_BACK), now + 60)
    if lat is None or lon is None:
        return None
    if acc is not None and acc > ACC_MAX:
        return None

    odometer = float(sget(c, "odometer_m", "0"))
    last_lat = sget(c, "last_lat")
    last_lon = sget(c, "last_lon")
    last_ts = float(sget(c, "last_ts", "0"))
    last_pos_ts = float(sget(c, "last_pos_ts", "0") or sget(c, "last_ts", "0"))
    ls = sget(c, "last_speed")
    last_speed = float(ls) if ls != "" else None
    last_moving = float(sget(c, "last_moving_ts", "0"))
    step = 0.0
    counted = False
    implied = 0.0
    auto_on = sget(c, "auto_detect", "1") == "1"
    active = open_shift_row(c)

    def set_last_pos():
        sset(c, "last_lat", lat)
        sset(c, "last_lon", lon)
        sset(c, "last_pos_ts", ts)
        sset(c, "last_speed", "" if speed is None else speed)

    if last_lat == "" or last_lon == "":
        set_last_pos()
        sset(c, "last_ts", ts)
    else:
        kind, dist = step_decision(
            (last_pos_ts, float(last_lat), float(last_lon), last_speed),
            ts, lat, lon, acc, speed)
        if kind == "stale":
            # cached re-send from a throttled tab: keep the last unique fix
            # AND its timestamp so the real gap stays measurable
            gap = ts - last_pos_ts
            if gap > GAP_MIN_GAP and last_speed is not None and last_speed >= GAP_MIN_SPEED:
                record_gap_event(c, last_pos_ts, ts, last_speed, odometer)
        elif kind == "stationary":
            sset(c, "last_ts", ts)
            sset(c, "last_speed", "" if speed is None else speed)
        else:
            if kind == "count":
                odometer += dist
                counted = True
                step = dist
                implied = dist / (ts - last_pos_ts) if ts > last_pos_ts else 0.0
            sset(c, "odometer_m", odometer)
            set_last_pos()
            sset(c, "last_ts", ts)
            if kind == "reseed":
                # NB: a reseed with a high cached speed is NOT flagged as a gap:
                # GPS still produced fresh (nearly identical) positions, so the
                # phone was parked and the speed was stale. Only byte-identical
                # re-sends (the 'stale' branch) prove the tab was frozen.
                if active is not None and active["auto"] == 1:
                    # phone parked/jumped: don't let the auto-shift swallow all
                    # future miles into one multi-hour Uber shift. The shift ends
                    # at the last position BEFORE the gap, not the reseed point.
                    close_auto_shift(
                        c, active, odometer,
                        last_moving if last_moving > active["start_ts"] else last_pos_ts,
                        end_lat=float(last_lat), end_lon=float(last_lon))
                    active = None

    implied_all = implied
    moving = (speed is not None and speed >= MOVING_SPEED) or implied_all >= MOVING_SPEED
    if moving:
        last_moving = ts
        sset(c, "last_moving_ts", ts)

    if active is None:
        fast = (speed is not None and speed >= AUTO_START_SPEED) or implied >= AUTO_START_SPEED
        if auto_on and fast and dist_ok_for_auto(counted, step):
            # start_m is BEFORE the triggering step so the drive that opened
            # the shift is counted inside it, not lost between shifts
            c.execute(
                "INSERT INTO shifts(start_ts,end_ts,start_m,end_m,label,notes,auto,"
                "start_lat,start_lon) VALUES(?,?,?,?,?,?,?,?,?)",
                (ts, None, odometer - step, None, "Uber", "auto-detected drive", 1, lat, lon),
            )
            sset(c, "last_moving_ts", ts)
    elif active["auto"] == 1 and (ts - last_moving) > IDLE_CLOSE:
        close_auto_shift(
            c, active, odometer,
            last_moving if last_moving > active["start_ts"] else ts)

    c.execute(
        "INSERT INTO points(ts,lat,lon,acc,speed,step_m) VALUES(?,?,?,?,?,?)",
        (ts, lat, lon, acc, speed, step if counted else 0.0),
    )
    return {"odometer_m": odometer, "step_m": step, "counted": counted}


def dist_ok_for_auto(counted, step):
    return counted and step >= 20.0


def shift_dict(s, odometer_m):
    end_m = s["end_m"] if s["end_m"] is not None else odometer_m
    end_ts = s["end_ts"] if s["end_ts"] is not None else time.time()
    miles = max(0.0, (end_m - s["start_m"])) * MI_PER_M
    return {
        "id": s["id"],
        "start_ts": s["start_ts"],
        "end_ts": end_ts,
        "open": s["end_ts"] is None,
        "start_mi": round(s["start_m"] * MI_PER_M, 2),
        "end_mi": round(end_m * MI_PER_M, 2),
        "miles": round(miles, 2),
        "label": s["label"],
        "notes": s["notes"] or "",
        "auto": s["auto"],
    }


def local_day(ts, tz_min):
    return dt.date.fromtimestamp(ts + tz_min * 60)


def local_midnight_epoch(d, tz_min):
    return calendar.timegm(d.timetuple()) - tz_min * 60


# ------------------------------------------------- IRS rates & gap bookkeeping

IRS_RATES = [  # business standard mileage rate by trip date (irs.gov)
    (dt.date(2026, 7, 1), 0.76),
    (dt.date(2026, 1, 1), 0.725),
    (dt.date(2025, 1, 1), 0.70),
    (dt.date(2024, 1, 1), 0.67),
    (dt.date(2023, 1, 1), 0.655),
    (dt.date(2022, 7, 1), 0.625),
    (dt.date(2022, 1, 1), 0.585),
    (dt.date(2021, 1, 1), 0.56),
]


def rate_for_date(d):
    for frm, r in IRS_RATES:
        if d >= frm:
            return r
    return 0.70


def record_gap_event(c, ts_start, ts_end, speed, odo_m):
    """Flag a long gap where the device reported speed but the GPS position
    never moved: the tab was frozen while the phone travelled. The miles are
    NEVER counted silently — the user reviews the estimate and records or
    dismisses it in the UI."""
    gap = ts_end - ts_start
    est = min(speed, SPEED_MAX) * gap
    if est < 200.0:  # < 0.12 mi: noise
        return
    near = c.execute(
        "SELECT id FROM gap_events WHERE status='open' AND ts_start>? AND ts_start<?",
        (ts_start - 60.0, ts_start + 60.0)).fetchone()
    if near is None:
        c.execute(
            "INSERT INTO gap_events(ts_start,ts_end,speed,est_m,odo_m) VALUES(?,?,?,?,?)",
            (ts_start, ts_end, speed, est, odo_m))


def close_auto_shift(c, active, odometer, end_ts, end_lat=None, end_lon=None):
    """Close an auto-shift; delete it outright when it is duration/distance noise
    (micro-shifts created by a single fast fix)."""
    miles_mi = (odometer - active["start_m"]) * MI_PER_M
    if miles_mi < 0.15 and (end_ts - active["start_ts"]) < 300.0:
        c.execute("DELETE FROM shifts WHERE id=?", (active["id"],))
        return
    if end_lat is None:
        la, lo = sget(c, "last_lat"), sget(c, "last_lon")
        end_lat = float(la) if la != "" else None
        end_lon = float(lo) if lo != "" else None
    c.execute("UPDATE shifts SET end_ts=?, end_m=?, end_lat=?, end_lon=? WHERE id=?",
              (end_ts, odometer, end_lat, end_lon, active["id"]))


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
            url, headers={"User-Agent": "UberMilesTracker/1.0 (personal mileage log)"})
        with urllib.request.urlopen(req, timeout=8) as res:
            j = json.loads(res.read().decode("utf-8"))
        time.sleep(1.1)  # Nominatim usage policy: max 1 req/s
    except Exception as e:
        print("geocode failed:", e, flush=True)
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
        print("push_to_downloads failed:", e, flush=True)
        return False


# ---------------------------------------------------------------- PDF export

def make_pdf(path, rows, period_label, driver, vehicle, total_business_mi, total_deduction_usd):
    from reportlab.lib import colors
    from reportlab.lib.pagesizes import letter, landscape
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import inch
    from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

    styles = getSampleStyleSheet()
    title = ParagraphStyle("t", parent=styles["Title"], fontSize=16, spaceAfter=2)
    sub = ParagraphStyle("s", parent=styles["Normal"], fontSize=9, textColor=colors.HexColor("#444444"), spaceAfter=10)
    cell = ParagraphStyle("c", parent=styles["Normal"], fontSize=8.5, leading=10)
    note = ParagraphStyle("n", parent=styles["Normal"], fontSize=7.5, textColor=colors.HexColor("#666666"), leading=9.5)

    story = [
        Paragraph("Business Mileage Log &mdash; Uber", title),
        Paragraph(
            "Driver: %s &nbsp;|&nbsp; Vehicle: %s &nbsp;|&nbsp; Period: %s &nbsp;|&nbsp; Generated: %s UTC"
            % (driver or "—", vehicle or "—", period_label,
               dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M")),
            sub,
        ),
    ]

    data = [["Date", "Day", "Purpose / Notes", "From → To", "Start Odometer (mi)", "End Odometer (mi)", "Business Miles"]]
    for r in rows:
        data.append(
            [
                r["date"],
                r["day"],
                Paragraph(r["purpose"], cell),
                Paragraph(r.get("from_to", "—"), cell),
                "%.1f" % r["start_mi"],
                "%.1f" % r["end_mi"],
                ("%.1f" % r["business_mi"]) if r["business_mi"] is not None else "—",
            ]
        )
    data.append(["", "", Paragraph("<b>Total business miles</b>", cell), "", "", "",
                 Paragraph("<b>%.1f</b>" % total_business_mi, cell)])

    tbl = Table(data, repeatRows=1, colWidths=[0.8 * inch, 0.5 * inch, 2.7 * inch, 2.9 * inch, 1.1 * inch, 1.1 * inch, 0.9 * inch])
    tbl.setStyle(
        TableStyle(
            [
                ("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#1f6feb")),
                ("TEXTCOLOR", (0, 0), (-1, 0), colors.white),
                ("FONTNAME", (0, 0), (-1, 0), "Helvetica-Bold"),
                ("FONTSIZE", (0, 0), (-1, -1), 8.5),
                ("VALIGN", (0, 0), (-1, -1), "TOP"),
                ("GRID", (0, 0), (-1, -2), 0.4, colors.HexColor("#c8c8c8")),
                ("LINEABOVE", (0, -1), (-1, -1), 0.8, colors.HexColor("#333333")),
                ("ROWBACKGROUNDS", (0, 1), (-1, -2), [colors.white, colors.HexColor("#f4f6f9")]),
                ("TOPPADDING", (0, 0), (-1, -1), 4),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
            ]
        )
    )
    story.append(tbl)
    story.append(Spacer(1, 10))
    story.append(
        Paragraph(
            "Estimated deduction (IRS standard mileage rate applied per trip date): <b>$%s</b>"
            % format(total_deduction_usd, ",.2f"),
            ParagraphStyle("d", parent=styles["Normal"], fontSize=10),
        )
    )
    story.append(Spacer(1, 8))
    story.append(
        Paragraph(
            "Notes: Odometer readings are phone-tracked distances (GPS device odometer), not the car's dashboard "
            "odometer — spot-check against the vehicle odometer and correct manually if they drift. Personal trips "
            "are listed but excluded from the business total. Keep this log with your tax records; the IRS requires "
            "date, destination, business purpose, and odometer start/end for each trip. From/To places are "
            "reverse-geocoded from each shift's GPS endpoints and are approximate; add the exact destination in "
            "the notes. Estimated-gap trips are flagged in their notes and should be verified against your own "
            "recollection. Generated by Hermes Miles Tracker.",
            note,
        )
    )
    SimpleDocTemplate(path, pagesize=landscape(letter), leftMargin=0.5 * inch, rightMargin=0.5 * inch,
                      topMargin=0.5 * inch, bottomMargin=0.5 * inch).build(story)


# ---------------------------------------------------------------- HTTP layer

SAFE_NAME = re.compile(r"[^A-Za-z0-9._-]")

STATIC = {
    "/": ("index.html", "text/html"),
    "/index.html": ("index.html", "text/html"),
    "/manifest.json": ("manifest.json", "application/json"),
    "/sw.js": ("sw.js", "application/javascript"),
    "/static/app.js": ("static/app.js", "application/javascript"),
    "/static/style.css": ("static/style.css", "text/css"),
    "/static/icon.svg": ("static/icon.svg", "image/svg+xml"),
    "/static/icons/icon-192.png": ("static/icons/icon-192.png", "image/png"),
    "/static/icons/icon-512.png": ("static/icons/icon-512.png", "image/png"),
    "/static/icons/icon-maskable-512.png": ("static/icons/icon-maskable-512.png", "image/png"),
}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        try:
            print("%s %s" % (self.log_date_time_string(), fmt % args), flush=True)
        except Exception:
            pass

    def _send(self, code, body, ctype="application/json", disposition=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        if disposition:
            self.send_header("Content-Disposition", disposition)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _json(self, obj, code=200):
        self._send(code, json.dumps(obj).encode())

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            return json.loads(raw or b"{}")
        except Exception:
            return {}

    # ---- GET
    def do_GET(self):
        u = urlparse(self.path)
        path = u.path
        qs = parse_qs(u.query)

        if path in STATIC:
            f, ctype = STATIC[path]
            try:
                with open(os.path.join(BASE, f), "rb") as fh:
                    self._send(200, fh.read(), ctype)
            except FileNotFoundError:
                self._json({"ok": False, "error": "not found"}, 404)
            return

        if path == "/healthz":
            self._json({"ok": True, "ts": time.time()})
            return

        if path == "/api/state":
            tz = int(qs.get("tz", ["0"])[0])
            with LOCK, db() as c:
                odometer = float(sget(c, "odometer_m", "0"))
                last_ts = float(sget(c, "last_ts", "0"))
                active = open_shift_row(c)
                now = time.time()
                month_start = local_midnight_epoch(local_day(now, tz).replace(day=1), tz)
                today_start = local_midnight_epoch(local_day(now, tz), tz)
                today_mi = month_mi = 0.0
                for s in c.execute("SELECT * FROM shifts WHERE start_ts>=? ORDER BY start_ts", (month_start,)):
                    if s["label"] == "Personal":
                        continue
                    end_m = s["end_m"] if s["end_m"] is not None else odometer
                    mi = max(0.0, end_m - s["start_m"]) * MI_PER_M
                    month_mi += mi
                    if s["start_ts"] >= today_start:
                        today_mi += mi
                g = c.execute("SELECT COUNT(*) n, COALESCE(SUM(est_m), 0.0) m "
                              "FROM gap_events WHERE status='open'").fetchone()
                self._json({
                    "ok": True,
                    "odometer_mi": round(odometer * MI_PER_M, 2),
                    "today_mi": round(today_mi, 2),
                    "month_mi": round(month_mi, 2),
                    "gaps_open": g["n"],
                    "gaps_est_mi": round(g["m"] * MI_PER_M, 2),
                    "active": shift_dict(active, odometer) if active else None,
                    "auto_detect": sget(c, "auto_detect", "1") == "1",
                    "gps_age_s": round(now - last_ts, 1),
                    "gps_stale": (now - last_ts) > 120,
                    "tax_rate": float(sget(c, "tax_rate", "0.70")),
                    "driver": sget(c, "driver"),
                    "vehicle": sget(c, "vehicle"),
                })
            return

        if path == "/api/trips":
            limit = int(qs.get("limit", ["60"])[0])
            with LOCK, db() as c:
                odometer = float(sget(c, "odometer_m", "0"))
                rows = [shift_dict(s, odometer) for s in
                        c.execute("SELECT * FROM shifts ORDER BY start_ts DESC LIMIT ?", (limit,))]
            self._json({"ok": True, "trips": rows})
            return

        if path == "/api/pdfs":
            files = []
            if os.path.isdir(PDF_DIR):
                for name in os.listdir(PDF_DIR):
                    if name.lower().endswith(".pdf"):
                        st = os.stat(os.path.join(PDF_DIR, name))
                        files.append({"name": name, "size": st.st_size, "mtime": st.st_mtime})
            files.sort(key=lambda f: -f["mtime"])
            self._json({"ok": True, "pdfs": files})
            return

        if path == "/api/gaps":
            with LOCK, db() as c:
                gaps = [{"id": r["id"], "ts_start": r["ts_start"], "ts_end": r["ts_end"],
                         "est_mi": round(r["est_m"] * MI_PER_M, 2)}
                        for r in c.execute(
                            "SELECT * FROM gap_events WHERE status='open' ORDER BY ts_start")]
            self._json({"ok": True, "gaps": gaps})
            return

        if path.startswith("/pdfs/"):
            name = SAFE_NAME.sub("", os.path.basename(path))
            fp = os.path.join(PDF_DIR, name)
            if os.path.isfile(fp):
                with open(fp, "rb") as fh:
                    self._send(200, fh.read(), "application/pdf",
                               'inline; filename="%s"' % name)
            else:
                self._json({"ok": False, "error": "not found"}, 404)
            return

        if path == "/api/export/pdf":
            self._export(qs)
            return

        self._json({"ok": False, "error": "not found"}, 404)

    def _export(self, qs):
        frm = (qs.get("from") or [""])[0]
        to = (qs.get("to") or [""])[0]
        tz = int((qs.get("tz") or ["0"])[0])
        try:
            d_from = dt.date.fromisoformat(frm)
        except ValueError:
            d_from = dt.date.today().replace(day=1)
        try:
            d_to = dt.date.fromisoformat(to)
        except ValueError:
            d_to = dt.date.today()
        start_ep = local_midnight_epoch(d_from, tz)
        end_ep = local_midnight_epoch(d_to, tz) + 86400
        with LOCK, db() as c:
            odometer = float(sget(c, "odometer_m", "0"))
            auto_rate = sget(c, "auto_rate", "1") == "1"
            fixed_rate = float(sget(c, "tax_rate", "0.70"))
            driver = sget(c, "driver")
            vehicle = sget(c, "vehicle")
            shifts = c.execute(
                "SELECT * FROM shifts WHERE start_ts>=? AND start_ts<? ORDER BY start_ts",
                (start_ep, end_ep),
            ).fetchall()
        rows = []
        total_mi = 0.0
        deduction = 0.0
        for s in shifts:
            d = shift_dict(s, odometer)
            business = None if d["label"] == "Personal" else d["miles"]
            trip_date = dt.date.fromtimestamp(d["start_ts"] + tz * 60)
            rate = rate_for_date(trip_date) if auto_rate else fixed_rate
            if business is not None:
                total_mi += business
                deduction += business * rate
            purpose = d["label"] + (" — " + d["notes"] if d["notes"] else "")
            from_to = ""
            if s["start_lat"] is not None or s["end_lat"] is not None:
                frm = geocode(s["start_lat"], s["start_lon"])
                to = geocode(s["end_lat"], s["end_lon"])
                if frm or to:
                    from_to = (frm or "?") + " → " + (to or "?")
            rows.append({
                "date": trip_date.isoformat(),
                "day": trip_date.strftime("%a"),
                "purpose": purpose,
                "from_to": from_to or "—",
                "start_mi": d["start_mi"],
                "end_mi": d["end_mi"],
                "business_mi": business,
            })
        name = "Uber-Mileage-%s-to-%s.pdf" % (d_from.isoformat(), d_to.isoformat())
        path = os.path.join(PDF_DIR, name)
        make_pdf(path, rows, "%s → %s" % (d_from.isoformat(), d_to.isoformat()),
                 driver, vehicle, total_mi, deduction)
        saved_dl = push_to_downloads("mileage/pdfs/" + name)
        self._json({
            "ok": True,
            "url": "/pdfs/" + name,
            "file": "mileage/pdfs/" + name,
            "downloads": saved_dl,
            "trips": len(rows),
            "total_business_mi": round(total_mi, 2),
            "estimated_deduction_usd": round(deduction, 2),
        })

    # ---- POST
    def do_POST(self):
        path = urlparse(self.path).path
        body = self._body()

        if path == "/api/point":
            try:
                ts = float(body.get("ts") or time.time())
                lat = float(body["lat"])
                lon = float(body["lon"])
            except (KeyError, TypeError, ValueError):
                self._json({"ok": False, "error": "bad point"}, 400)
                return
            acc = body.get("acc")
            speed = body.get("speed")
            acc = float(acc) if acc is not None else None
            speed = float(speed) if speed is not None and speed == speed else None  # NaN-safe
            with LOCK, db() as c:
                r = ingest_point(c, ts, lat, lon, acc, speed)
                c.execute(
                    "INSERT INTO raw_points(ts,received,lat,lon,acc,speed,accepted) VALUES(?,?,?,?,?,?,?)",
                    (ts, time.time(), lat, lon, acc, speed, 1 if (r and r.get("counted")) else 0),
                )
            self._json({"ok": True, "result": r})
            return

        if path == "/api/clientlog":
            with LOCK, db() as c:
                c.execute("INSERT INTO client_logs(received,level,msg) VALUES(?,?,?)",
                          (time.time(), str(body.get("level") or "info"), str(body.get("msg") or "")[:500]))
            self._json({"ok": True})
            return

        if path == "/api/shift/start":
            label = str(body.get("label") or "Uber")
            with LOCK, db() as c:
                active = open_shift_row(c)
                if active is None:
                    odometer = float(sget(c, "odometer_m", "0"))
                    la, lo = sget(c, "last_lat"), sget(c, "last_lon")
                    cur = c.execute(
                        "INSERT INTO shifts(start_ts,end_ts,start_m,end_m,label,notes,auto,"
                        "start_lat,start_lon) VALUES(?,?,?,?,?,?,?,?,?)",
                        (time.time(), None, odometer, None, label, "", 0,
                         float(la) if la != "" else None, float(lo) if lo != "" else None),
                    )
                    active = c.execute("SELECT * FROM shifts WHERE id=?", (cur.lastrowid,)).fetchone()
                self._json({"ok": True, "active": shift_dict(active, float(sget(c, "odometer_m", "0")))})
            return

        if path == "/api/shift/stop":
            with LOCK, db() as c:
                active = open_shift_row(c)
                if active is not None:
                    odometer = float(sget(c, "odometer_m", "0"))
                    la, lo = sget(c, "last_lat"), sget(c, "last_lon")
                    c.execute("UPDATE shifts SET end_ts=?, end_m=?, end_lat=?, end_lon=? WHERE id=?",
                              (time.time(), odometer, float(la) if la != "" else None,
                               float(lo) if lo != "" else None, active["id"]))
                    active = c.execute("SELECT * FROM shifts WHERE id=?", (active["id"],)).fetchone()
                self._json({"ok": True, "stopped": shift_dict(active, float(sget(c, "odometer_m", "0"))) if active else None})
            return

        if path == "/api/settings":
            with LOCK, db() as c:
                if "auto_detect" in body:
                    sset(c, "auto_detect", "1" if body["auto_detect"] else "0")
                    if not body["auto_detect"]:
                        # turning auto off also closes any open auto-shift
                        a = open_shift_row(c)
                        if a is not None and a["auto"] == 1:
                            c.execute("UPDATE shifts SET end_ts=?, end_m=? WHERE id=?",
                                      (time.time(), float(sget(c, "odometer_m", "0")), a["id"]))
                for k in ("tax_rate", "driver", "vehicle"):
                    if k in body:
                        sset(c, k, str(body[k]))
                if "tax_rate" in body:
                    sset(c, "auto_rate", "0")  # manual rate overrides the IRS date table
                if body.get("auto_rate"):
                    sset(c, "auto_rate", "1")
            self._json({"ok": True})
            return

        m = re.match(r"^/api/gaps/(\d+)$", path)
        if m:
            gid = int(m.group(1))
            with LOCK, db() as c:
                g = c.execute("SELECT * FROM gap_events WHERE id=?", (gid,)).fetchone()
                if g is None:
                    self._json({"ok": False, "error": "no such gap"}, 404)
                    return
                action = body.get("action")
                if action == "record":
                    cur = c.execute(
                        "INSERT INTO shifts(start_ts,end_ts,start_m,end_m,label,notes,auto) "
                        "VALUES(?,?,?,?,?,?,?)",
                        (g["ts_start"], g["ts_end"], g["odo_m"], g["odo_m"] + g["est_m"],
                         "Uber", "ESTIMATED from GPS gap (tab frozen) — verify", 1),
                    )
                    c.execute("UPDATE gap_events SET status='recorded', shift_id=? WHERE id=?",
                              (cur.lastrowid, gid))
                elif action == "dismiss":
                    c.execute("UPDATE gap_events SET status='dismissed' WHERE id=?", (gid,))
                else:
                    self._json({"ok": False, "error": "action record|dismiss required"}, 400)
                    return
            self._json({"ok": True})
            return

        m = re.match(r"^/api/trips/(\d+)$", path)
        if m:
            tid = int(m.group(1))
            with LOCK, db() as c:
                s = c.execute("SELECT * FROM shifts WHERE id=?", (tid,)).fetchone()
                if s is None:
                    self._json({"ok": False, "error": "no such trip"}, 404)
                    return
                if body.get("delete"):
                    c.execute("DELETE FROM shifts WHERE id=?", (tid,))
                    self._json({"ok": True, "deleted": tid})
                    return
                if "label" in body:
                    c.execute("UPDATE shifts SET label=? WHERE id=?", (str(body["label"]), tid))
                if "notes" in body:
                    c.execute("UPDATE shifts SET notes=? WHERE id=?", (str(body["notes"]), tid))
                s = c.execute("SELECT * FROM shifts WHERE id=?", (tid,)).fetchone()
                self._json({"ok": True, "trip": shift_dict(s, float(sget(c, "odometer_m", "0")))})
            return

        if path == "/api/trips":
            # manual trip from car-odometer readings
            try:
                d = dt.date.fromisoformat(str(body.get("date")))
                start_mi = float(body["start_mi"])
                end_mi = float(body["end_mi"])
            except (KeyError, TypeError, ValueError):
                self._json({"ok": False, "error": "bad manual trip (date, start_mi, end_mi required)"}, 400)
                return
            if end_mi < start_mi:
                self._json({"ok": False, "error": "end odometer < start odometer"}, 400)
                return
            tz = int(body.get("tz") or 0)
            ts = local_midnight_epoch(d, tz) + 43200
            label = str(body.get("label") or "Uber")
            notes = str(body.get("notes") or "")
            with LOCK, db() as c:
                cur = c.execute(
                    "INSERT INTO shifts(start_ts,end_ts,start_m,end_m,label,notes,auto) VALUES(?,?,?,?,?,?,?)",
                    (ts, ts, start_mi / MI_PER_M, end_mi / MI_PER_M, label, notes, 0),
                )
                s = c.execute("SELECT * FROM shifts WHERE id=?", (cur.lastrowid,)).fetchone()
            self._json({"ok": True, "trip": shift_dict(s, end_mi / MI_PER_M)})
            return

        self._json({"ok": False, "error": "not found"}, 404)


def main():
    init_db()
    port = os.environ.get("HERMES_ANDROID_CAPABILITY_PORT", "")
    token = os.environ.get("HERMES_ANDROID_CAPABILITY_TOKEN", "")
    if port and token:  # snapshot so env-less watchdog restarts can still push to Downloads
        try:
            with open(CAP_FILE, "w") as f:
                json.dump({"port": port, "token": token}, f)
        except Exception:
            pass
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    print("Uber Miles server on 0.0.0.0:%d  db=%s" % (PORT, DB_PATH), flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
