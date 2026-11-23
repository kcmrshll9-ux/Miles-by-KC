#!/usr/bin/env python3
"""List possible historical GPS interruptions without changing the database.

Usage: python3 find_gaps.py [path-to-mileage.db]
A gap is evidence of missing fixes, not proof that a vehicle drove or that any
distance was deductible. This tool never adds trips or dismisses review flags.
"""
import argparse
import datetime as dt
import math
import os
from pathlib import Path
import sqlite3

from backfill import open_readonly


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('database', nargs='?', default=os.environ.get('MILEAGE_DB') or
                        str(Path(__file__).resolve().parent / 'mileage.db'))
    parser.add_argument('--min-seconds', type=float, default=120,
                        help='Minimum interval between fixes to list (default: 120)')
    args = parser.parse_args()
    if not math.isfinite(args.min_seconds) or args.min_seconds <= 0:
        parser.error('--min-seconds must be finite and positive')
    count = 0
    previous = None
    try:
        with open_readonly(args.database) as connection:
            for row in connection.execute('SELECT ts FROM raw_points ORDER BY ts,id'):
                timestamp = row['ts']
                if timestamp is None or not math.isfinite(timestamp):
                    continue
                if previous is not None and timestamp - previous >= args.min_seconds:
                    start = dt.datetime.fromtimestamp(previous, dt.timezone.utc).isoformat()
                    end = dt.datetime.fromtimestamp(timestamp, dt.timezone.utc).isoformat()
                    print('%s -> %s: %.1f minutes without a fix' % (start, end, (timestamp-previous)/60))
                    count += 1
                previous = timestamp
    except (OSError, sqlite3.Error, ValueError, OverflowError) as error:
        parser.exit(1, 'Unable to inspect database: %s\n' % error)
    print('%d possible interruptions. Read-only; no mileage inferred or records changed.' % count)


if __name__ == '__main__':
    main()
