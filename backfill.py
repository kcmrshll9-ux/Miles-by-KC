#!/usr/bin/env python3
"""Read-only GPS replay diagnostic. Never rewrites mileage or tax records.

Usage: python3 backfill.py /path/to/mileage.db

The historical --apply mode rewrote manual vehicle odometers as GPS totals.
It is deliberately rejected. Make reviewed, reasoned trip corrections in the
app, preserving the original readings and audit history.
"""
import argparse
import math
from pathlib import Path
import sqlite3

import server


def open_readonly(path):
    target = Path(path).expanduser().resolve(strict=True)
    connection = sqlite3.connect(target.as_uri() + '?mode=ro', uri=True)
    connection.row_factory = sqlite3.Row
    connection.execute('PRAGMA query_only=ON')
    return connection


def replay(rows):
    previous = None
    distance = 0.0
    counts = {'seed': 0, 'stale': 0, 'stationary': 0, 'count': 0, 'reseed': 0, 'invalid': 0}
    for row in rows:
        ts, lat, lon, accuracy, speed = (row[key] for key in ('ts', 'lat', 'lon', 'acc', 'speed'))
        if (any(value is None or not math.isfinite(value) for value in (ts, lat, lon))
                or not -90 <= lat <= 90 or not -180 <= lon <= 180
                or accuracy is not None and (not math.isfinite(accuracy) or not 0 <= accuracy <= server.ACC_MAX)
                or speed is not None and (not math.isfinite(speed) or speed < 0)):
            counts['invalid'] += 1
            continue
        if previous is None:
            previous = (ts, lat, lon, speed)
            counts['seed'] += 1
            continue
        kind, step = server.step_decision(previous, ts, lat, lon, accuracy, speed)
        counts[kind] = counts.get(kind, 0) + 1
        if kind == 'count':
            distance += step
        if kind != 'stale':
            previous = (ts, lat, lon, speed)
    return distance, counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('database', help='Existing mileage database; opened read-only')
    parser.add_argument('--apply', action='store_true', help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.apply:
        parser.error('--apply is disabled: use reviewed trip corrections in the app; no records were changed')
    try:
        with open_readonly(args.database) as connection:
            distance, counts = replay(connection.execute(
                'SELECT ts,lat,lon,acc,speed FROM raw_points ORDER BY ts,id'))
            stored = float(server.sget(connection, 'odometer_m', '0'))
    except (OSError, sqlite3.Error, ValueError) as error:
        parser.exit(1, 'Unable to inspect database: %s\n' % error)
    print('Stored phone distance: %.2f miles' % (stored * server.MI_PER_M))
    print('Replay diagnostic: %.2f miles' % (distance * server.MI_PER_M))
    print('Point decisions:', counts)
    print('Read-only. Replay is not a replacement tax log; manual entries and corrections are unchanged.')


if __name__ == '__main__':
    main()
