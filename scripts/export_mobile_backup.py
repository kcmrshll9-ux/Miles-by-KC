#!/usr/bin/env python3
"""Export a CLOSED Hermes/Python mileage log into a Miles by KC native backup.

The source SQLite connection is strictly read-only. Original trip rows become
audit evidence, all imported trips require review, and unknown/estimated source
counters never become dashboard odometers or verified GPS by inference.

Usage:
  python scripts/export_mobile_backup.py mileage.db --output miles-by-kc-import.json \
      --timezone America/Los_Angeles

Keep the original database: raw GPS histories and old diagnostic/credential
settings are not migrated. The command prints their exact omission counts.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import math
from pathlib import Path
import sqlite3
import sys
from urllib.parse import quote
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

UTC = dt.timezone.utc
METERS_PER_MILE = 1609.344
# The Python app used this exact conversion. Preserve its recorded readings,
# including minor historical round-off; do not silently recalculate them.
LEGACY_MI_PER_M = 0.00062137112


class ExportError(ValueError):
    pass


def finite(value, name, *, minimum=0, maximum=10_000_000):
    if isinstance(value, bool):
        raise ExportError(f"{name} is not a valid number.")
    try:
        value = float(value)
    except (TypeError, ValueError, OverflowError):
        raise ExportError(f"{name} is not a valid number.") from None
    if not math.isfinite(value) or not minimum <= value <= maximum:
        raise ExportError(f"{name} is outside the supported range.")
    return value


def timestamp(value, name):
    number = finite(value, name, minimum=946684800, maximum=4133980799)
    return dt.datetime.fromtimestamp(number, UTC)


def iso(value):
    return value.astimezone(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def text(value, name, maximum=2000):
    result = "" if value is None else str(value).strip()
    if len(result) > maximum or "\x00" in result:
        raise ExportError(f"{name} exceeds {maximum} characters or contains invalid data.")
    return result


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False)


def _date(row, name, instant, fallback):
    if name == "start" and row.get("recorded_date"):
        try:
            return dt.date.fromisoformat(row["recorded_date"]).isoformat()
        except (ValueError, TypeError):
            raise ExportError(f"Trip {row['id']} has an invalid recorded date.") from None
    if name == "end" and row.get("recorded_date"):
        return _date(row, "start", instant, fallback)
    if row.get("timezone"):
        try:
            zone = ZoneInfo(row["timezone"])
        except (ZoneInfoNotFoundError, ValueError, TypeError):
            raise ExportError(f"Trip {row['id']} has an unknown recorded timezone.") from None
    elif row.get("source") in ("gps", "manual") and row.get("tz_offset") is not None:
        offset = finite(row["tz_offset"], "UTC offset", minimum=-840, maximum=840)
        if int(offset) != offset:
            raise ExportError("UTC offsets must use whole minutes.")
        zone = dt.timezone(dt.timedelta(minutes=int(offset)))
    else:
        zone = fallback
    return instant.astimezone(zone).date().isoformat()


def export_database(database_path, *, fallback_timezone, source_id="python-mileage", now=None):
    path = Path(database_path).expanduser().resolve()
    if not path.is_file():
        raise ExportError("The source mileage database does not exist.")
    try:
        fallback = ZoneInfo(fallback_timezone)
    except (ZoneInfoNotFoundError, ValueError):
        raise ExportError("Use an IANA timezone, for example America/Los_Angeles.") from None
    source_id = text(source_id, "Source identity", 100)
    if not source_id:
        raise ExportError("Source identity cannot be blank.")
    namespace = hashlib.sha256(source_id.encode()).hexdigest()[:16]
    exported = (now or dt.datetime.now(UTC)).astimezone(UTC)
    connection = sqlite3.connect(f"file:{quote(str(path), safe='/')}?mode=ro", uri=True)
    connection.row_factory = sqlite3.Row
    try:
        connection.execute("PRAGMA query_only = ON")
        connection.execute("BEGIN")
        tables = {r[0] for r in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if "shifts" not in tables:
            raise ExportError("This database does not contain the Python app's shifts table.")
        originals = [dict(r) for r in connection.execute("SELECT * FROM shifts ORDER BY start_ts,id")]
        active = [r["id"] for r in originals if r.get("end_ts") is None]
        if active:
            raise ExportError(f"Finish all active trips in the Python app before exporting (trip IDs: {', '.join(map(str, active))}).")
        settings = {r["key"]: r["value"] for r in connection.execute("SELECT key,value FROM settings")} if "settings" in tables else {}
        old_gaps = [dict(r) for r in connection.execute("SELECT * FROM gap_events WHERE status='open'")] if "gap_events" in tables else []
        omissions = {}
        for table in ("points", "raw_points", "point_receipts", "client_logs", "geocache", "audit_log"):
            if table in tables:
                omissions[table] = connection.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]
    finally:
        connection.close()

    trips, gaps, audits = [], [], []
    legacy_count = 0
    for original in originals:
        old_id = original.get("id")
        if not isinstance(old_id, int) or old_id < 0:
            raise ExportError("A legacy trip has an invalid ID.")
        trip_id = f"legacy_{namespace}_trip_{old_id}"
        start = timestamp(original.get("start_ts"), f"Trip {old_id} start")
        end = timestamp(original.get("end_ts"), f"Trip {old_id} end")
        if end < start:
            raise ExportError(f"Trip {old_id} ends before it starts; correct it in the Python app first.")
        start_m = finite(original.get("start_m"), f"Trip {old_id} starting counter", maximum=20_000_000_000)
        end_m = finite(original.get("end_m"), f"Trip {old_id} ending counter", minimum=start_m, maximum=20_000_000_000)
        start_mi, end_mi = start_m * LEGACY_MI_PER_M, end_m * LEGACY_MI_PER_M
        if end_mi - start_mi > 5000 or end_mi > 10_000_000:
            raise ExportError(f"Trip {old_id} has implausible counter readings; review it first.")
        raw_source = str(original.get("source") or "legacy")
        source = raw_source if raw_source in ("gps", "manual") else "legacy"
        if "ESTIMATED" in str(original.get("notes") or "").upper() and source != "manual":
            source = "legacy"
        legacy_count += source == "legacy"
        category = {"Uber": "uber", "Business": "business", "Personal": "personal", "Commute": "commute"}.get(original.get("label"), "unclassified")
        correction = original.get("correction_miles")
        reason = text(original.get("correction_reason"), f"Trip {old_id} correction reason", 500)
        if correction is not None:
            correction = finite(correction, "Corrected mileage", maximum=5000)
            if len(reason) < 3:
                # Preserve the original numeric field in audit, but do not turn
                # an unsupported historical correction into verified distance.
                correction = None
                source = "legacy"
        deleted = timestamp(original["deleted_at"], "Deletion time") if original.get("deleted_at") is not None else None
        trip = {
            "id": trip_id, "startedAt": iso(start), "endedAt": iso(end),
            "date": _date(original, "start", start, fallback),
            "endDate": _date(original, "end", end, fallback),
            "category": category, "source": source,
            "purpose": text(original.get("notes"), f"Trip {old_id} purpose"),
            "startPlace": text(original.get("start_place"), "Start place", 300),
            "endPlace": text(original.get("end_place"), "End place", 300),
            "vehicle": text(original.get("vehicle") or settings.get("vehicle"), "Vehicle", 160),
            "odometerStart": start_mi if source == "manual" else None,
            "odometerEnd": end_mi if source == "manual" else None,
            "gpsMeters": (end_mi-start_mi) * METERS_PER_MILE if source == "gps" else 0,
            "legacyStartMiles": start_mi if source == "legacy" else None,
            "legacyEndMiles": end_mi if source == "legacy" else None,
            "legacySource": raw_source if source == "legacy" else "",
            "correctedMiles": correction, "correctionReason": reason,
            "reviewed": False, "deletedAt": iso(deleted) if deleted else None,
            "createdAt": iso(start), "updatedAt": iso(end), "unresolvedGapCount": 0,
        }
        for old_gap in old_gaps:
            gap_start = timestamp(old_gap.get("ts_start"), "GPS gap start")
            gap_end = timestamp(old_gap.get("ts_end"), "GPS gap end")
            if gap_end < gap_start:
                raise ExportError("A legacy GPS gap ends before it starts.")
            linked = old_gap.get("shift_id") == old_id
            overlaps = old_gap.get("shift_id") is None and gap_start <= end and gap_end >= start
            if not linked and not overlaps:
                continue
            gap_id = f"legacy_{namespace}_gap_{old_gap['id']}_trip_{old_id}"
            gaps.append({"id": gap_id, "tripId": trip_id, "startedAt": iso(gap_start),
                         "endedAt": iso(gap_end), "reason": "Unresolved GPS interval from the Python app; no estimated miles were added.",
                         "status": "open", "createdAt": iso(gap_start)})
            trip["unresolvedGapCount"] += 1
        trips.append(trip)
        fingerprint = hashlib.sha256(canonical(original).encode()).hexdigest()[:20]
        audits.append({"id": f"legacy_{namespace}_audit_{old_id}_{fingerprint}", "tripId": trip_id,
                       "action": "python_trip_imported_for_review", "at": iso(end),
                       "before": None, "after": trip,
                       "detail": {"origin": "Hermes Python SQLite", "sourceId": source_id,
                                  "originalTrip": original,
                                  "dateFallbackTimezone": fallback_timezone,
                                  "rawGpsHistoryRetainedInOriginalDatabase": True}})
    try:
        manual_rate = finite(settings.get("tax_rate", .70), "Manual mileage rate", maximum=10)
    except ExportError:
        manual_rate = None
    document = {
        "format": "miles-by-kc-backup", "schemaVersion": 1, "exportedAt": iso(exported),
        "settings": {"driverName": text(settings.get("driver"), "Driver name", 160),
                     "vehicle": text(settings.get("vehicle"), "Vehicle", 160),
                     "autoRate": settings.get("auto_rate", "1") == "1" or manual_rate is None,
                     "manualRate": manual_rate, "geocodeEnabled": False},
        "trips": trips, "gaps": gaps, "audit": audits, "records": [], "trackingStates": [],
    }
    canonical(document)  # Reject NaN and unsupported SQLite values before file creation.
    summary = {"trips": len(trips), "unverifiedSources": legacy_count,
               "openGaps": len(gaps), "unlinkedOpenGaps": sum(1 for g in old_gaps if not any(
                   gap["id"].startswith(f"legacy_{namespace}_gap_{g['id']}_") for gap in gaps)),
               "retainedOnlyInOriginalDatabase": omissions, "sourceId": source_id}
    return document, summary


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("database", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--timezone", required=True, help="IANA timezone used for old trips that lack timezone metadata")
    parser.add_argument("--source-id", default="python-mileage", help="Keep this identity unchanged for repeat exports of the same database; use distinct identities for separate databases")
    args = parser.parse_args(argv)
    try:
        if args.database.expanduser().resolve() == args.output.expanduser().resolve():
            raise ExportError("Output must not be the source database.")
        document, summary = export_database(args.database, fallback_timezone=args.timezone, source_id=args.source_id)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with args.output.open("x", encoding="utf-8") as handle:
            handle.write(canonical(document) + "\n")
        print(f"Created {args.output}: {summary['trips']} trips, all requiring review.")
        print(f"Unknown/estimated sources: {summary['unverifiedSources']}; open GPS intervals: {summary['openGaps']}.")
        print("Original database was opened read-only and must be retained as the source archive.")
        print("Not migrated (retained in original database): " + json.dumps(summary["retainedOnlyInOriginalDatabase"], sort_keys=True))
        if summary["unlinkedOpenGaps"]:
            print(f"Also retained only in the original database: {summary['unlinkedOpenGaps']} GPS gaps with no matching trip.")
        print(f"For future exports of this database, keep --source-id {summary['sourceId']!r} unchanged.")
    except (ExportError, sqlite3.Error, OSError, ValueError) as exc:
        print(f"Export failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
