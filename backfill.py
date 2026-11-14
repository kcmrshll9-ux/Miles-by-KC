#!/usr/bin/env python3
"""Replay raw_points through the current odometer logic and rebuild the
odometer, points table, and shift mileages. Run once against a DB copy first.

Usage: python3 backfill.py <path-to-mileage.db> [--apply]
Without --apply it only prints the before/after comparison (dry run).
"""
import importlib.util
import sqlite3
import sys

BASE = "/mnt/android/hermes-workspace/mileage"

spec = importlib.util.spec_from_file_location("msrv", BASE + "/server.py")
msrv = importlib.util.module_from_spec(spec)
spec.loader.exec_module(msrv)

db_path = sys.argv[1]
apply = "--apply" in sys.argv

c = sqlite3.connect(db_path)
c.row_factory = sqlite3.Row

rows = c.execute(
    "SELECT ts, lat, lon, acc, speed FROM raw_points ORDER BY ts, id").fetchall()

old_odo = float(msrv.sget(c, "odometer_m", "0"))
odo = 0.0
prev = None
timeline = []          # (ts, odometer_after) for shift boundary lookups
counted_rows = []      # rows for the rebuilt points table
last_moving = 0.0
stats = {"stale": 0, "stationary": 0, "count": 0, "reseed": 0}

for r in rows:
    ts, lat, lon, acc, speed = r["ts"], r["lat"], r["lon"], r["acc"], r["speed"]
    if acc is not None and acc > msrv.ACC_MAX:
        continue
    if prev is None:
        prev = (ts, lat, lon, speed)
        timeline.append((ts, odo))
        continue
    kind, dist = msrv.step_decision(prev, ts, lat, lon, acc, speed)
    stats[kind] += 1
    implied = 0.0
    if kind == "stale":
        pass
    elif kind == "stationary":
        prev = (prev[0], prev[1], prev[2], speed)  # keep position+pos_ts
    else:
        dt = ts - prev[0]
        implied = dist / dt if dt > 0 else 0.0
        if kind == "count":
            odo += dist
            counted_rows.append((ts, lat, lon, acc, speed, dist))
        prev = (ts, lat, lon, speed)
        timeline.append((ts, odo))
    moving = (speed is not None and speed >= msrv.MOVING_SPEED) or implied >= msrv.MOVING_SPEED
    if moving:
        last_moving = ts


def odo_at(ts):
    v = 0.0
    for t, o in timeline:
        if t <= ts:
            v = o
        else:
            break
    return v


print(f"raw points replayed: {len(rows)}  stats: {stats}")
print(f"odometer before: {old_odo:.1f} m = {old_odo * msrv.MI_PER_M:.2f} mi")
print(f"odometer after : {odo:.1f} m = {odo * msrv.MI_PER_M:.2f} mi")
print("--- shifts ---")
for s in c.execute("SELECT id, start_ts, end_ts, start_m, end_m, label, auto FROM shifts ORDER BY start_ts"):
    sm = odo_at(s["start_ts"])
    em = odo_at(s["end_ts"]) if s["end_ts"] is not None else None
    old_mi = ((s["end_m"] or odo) - (s["start_m"] or 0)) * msrv.MI_PER_M if s["end_m"] is not None else None
    new_mi = (em - sm) * msrv.MI_PER_M if em is not None else None
    print(f"  shift {s['id']} [{s['label']}{'/auto' if s['auto'] else ''}] "
          f"{old_mi if old_mi is not None else 'open'} -> {new_mi if new_mi is not None else 'open'} mi")

if not apply:
    print("(dry run — pass --apply to write)")
    sys.exit(0)

c.execute("DELETE FROM points")
c.executemany(
    "INSERT INTO points(ts, lat, lon, acc, speed, step_m) VALUES(?,?,?,?,?,?)",
    counted_rows)
for s in c.execute("SELECT id, start_ts, end_ts FROM shifts ORDER BY start_ts"):
    sm = odo_at(s["start_ts"])
    if s["end_ts"] is not None:
        c.execute("UPDATE shifts SET start_m=?, end_m=? WHERE id=?", (sm, odo_at(s["end_ts"]), s["id"]))
    else:
        c.execute("UPDATE shifts SET start_m=? WHERE id=?", (sm, s["id"]))

msrv.sset(c, "odometer_m", odo)
msrv.sset(c, "last_lat", prev[1])
msrv.sset(c, "last_lon", prev[2])
msrv.sset(c, "last_ts", prev[0])
msrv.sset(c, "last_pos_ts", prev[0])
msrv.sset(c, "last_speed", "" if prev[3] is None else prev[3])
msrv.sset(c, "last_moving_ts", last_moving)
c.commit()
print("APPLIED.")
