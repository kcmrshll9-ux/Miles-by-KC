#!/usr/bin/env python3
"""One-time scan: replay raw_points through step_decision to find historical
frozen-tab gaps (long gaps where the device reported speed but the GPS position
never moved) and insert them into gap_events for the user to review.

Run with the server stopped:  python3 find_gaps.py
"""
import importlib.util
import os
import sqlite3
import sys

BASE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, BASE)
spec = importlib.util.spec_from_file_location('srv', os.path.join(BASE, 'server.py'))
srv = importlib.util.module_from_spec(spec)
spec.loader.exec_module(srv)

DB = os.environ.get('MILEAGE_DB') or os.path.join(BASE, 'mileage.db')
srv.init_db()  # creates gap_events / geocache tables + shifts position columns
c = sqlite3.connect(DB, timeout=20)
c.row_factory = sqlite3.Row

odo = 0.0
prev = None  # (pos_ts, lat, lon, speed) — last unique fix
events = 0
for r in c.execute('SELECT ts,lat,lon,acc,speed FROM raw_points ORDER BY ts'):
    if r['acc'] is not None and r['acc'] > srv.ACC_MAX:
        continue
    if prev is None:
        prev = (r['ts'], r['lat'], r['lon'], r['speed'])
        continue
    kind, dist = srv.step_decision(prev, r['ts'], r['lat'], r['lon'], r['acc'], r['speed'])
    gap = r['ts'] - prev[0]
    sp = prev[3] or 0.0
    if kind == 'stale':
        if gap > srv.GAP_MIN_GAP and sp >= srv.GAP_MIN_SPEED:
            before = c.execute('SELECT COUNT(*) n FROM gap_events').fetchone()['n']
            srv.record_gap_event(c, prev[0], r['ts'], sp, odo)
            if c.execute('SELECT COUNT(*) n FROM gap_events').fetchone()['n'] > before:
                events += 1
        # keep prev entirely (mirrors ingest_point)
    elif kind == 'stationary':
        prev = (prev[0], prev[1], prev[2], r['speed'])
    else:
        if kind == 'count':
            odo += dist
        prev = (r['ts'], r['lat'], r['lon'], r['speed'])

c.commit()

# Auto-dismiss events whose miles were already recovered:
#  - the window's own counted steps cover >=50% of the estimate, or
#  - the window sits inside a closed shift AND some miles were counted there
#    (the shift total already includes the bridged displacement).
for g in c.execute("SELECT * FROM gap_events WHERE status='open'").fetchall():
    counted = c.execute("SELECT COALESCE(SUM(step_m),0) s FROM points WHERE ts>=? AND ts<=?",
                        (g['ts_start'], g['ts_end'] + 300)).fetchone()['s']
    ov = c.execute("SELECT id FROM shifts WHERE start_ts<? AND end_ts IS NOT NULL AND end_ts>? "
                   "AND (end_m-start_m)*0.00062137112>=5",
                   (g['ts_end'], g['ts_start'])).fetchone()
    if counted >= 0.5 * g['est_m'] or (ov is not None and counted > 0):
        c.execute("UPDATE gap_events SET status='dismissed' WHERE id=?", (g['id'],))
c.commit()

print('replayed odometer: %.2f mi' % (odo * srv.MI_PER_M))
open_events = c.execute("SELECT COUNT(*) n FROM gap_events WHERE status='open'").fetchone()['n']
print('gap events open for review:', open_events)
for g in c.execute('SELECT id,ts_start,ts_end,est_m FROM gap_events WHERE status=\'open\' ORDER BY ts_start'):
    import datetime as dt
    print('  #%d %s -> %s  ~%.2f mi' % (
        g['id'],
        dt.datetime.fromtimestamp(g['ts_start'], dt.timezone.utc).strftime('%m-%d %H:%M'),
        dt.datetime.fromtimestamp(g['ts_end'], dt.timezone.utc).strftime('%m-%d %H:%M'),
        g['est_m'] * srv.MI_PER_M))
c.close()
