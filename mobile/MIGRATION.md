# Bring an existing Python mileage log into Miles by KC

The native Android/iPhone app uses its own SQLite database. Installing it does **not** automatically read the Hermes/Python app's database. The supplied exporter creates a native JSON backup that you can import through **Reports → Import a backup**.

The migration preserves records for review. It does not automatically turn historical labels, estimates, or GPS counters into verified tax mileage.

## Before exporting

1. Finish every active trip in the Python app. The exporter refuses to invent an end time for an open trip.
2. Keep a complete original database backup as your source archive. If copying SQLite files yourself, stop the old server before copying; copying only a live main database file can miss changes still in its WAL file. Use a consistent database-backup export if your installed version provides one.
3. Make the repository's migration script available on a computer or the Hermes environment that can read that backup. The script uses Python's standard library plus IANA timezone data. On systems without timezone data, install the repository's Python requirements or `tzdata`.
4. Choose the timezone that applies to old records lacking timezone information. For KC's California records, use `America/Los_Angeles`. Trips with a saved date or valid capture timezone keep that recorded information.

## Create the import file

From the repository root, replace the example database path with your actual backup path:

```bash
python scripts/export_mobile_backup.py "/path/to/mileage.db" \
  --output "./miles-by-kc-import.json" \
  --timezone America/Los_Angeles
```

PowerShell example for a database downloaded into your Downloads folder:

```powershell
py .\scripts\export_mobile_backup.py "$env:USERPROFILE\Downloads\mileage.db" --output "$env:USERPROFILE\Downloads\miles-by-kc-import.json" --timezone America/Los_Angeles
```

The source database is opened with SQLite `mode=ro` and `PRAGMA query_only`. The command refuses to overwrite the source database or an existing output file. It prints the number of exported trips, unknown/estimated sources, open gaps, and records retained only in the original database.

If it reports an active trip, invalid readings, an unknown recorded timezone, or another inconsistency, correct or investigate that record in the source app before trying again. Do not change the database to bypass a failed validation merely to obtain a successful export.

### Keep the migration identity stable

By default, the exporter uses `--source-id python-mileage`. Keep that value unchanged when exporting the **same original database** again. Stable trip IDs let the native app recognize repeated imports instead of creating duplicates.

If you intentionally combine two separate source databases, give each a distinct identity and keep using it for later exports of that source:

```bash
python scripts/export_mobile_backup.py "second-car.db" \
  --output "second-car-import.json" \
  --timezone America/Los_Angeles \
  --source-id second-car-python
```

Renaming the output JSON does not change its trip identities. Changing `--source-id` does, so do not use a new identity as a workaround for an import conflict.

## Import and verify on the phone

1. Save the generated JSON somewhere the phone's file picker can access.
2. In Miles by KC, open **Reports → Import a backup** and select the file.
3. Read the result. New IDs are merged; repeated IDs are skipped. Existing conflicting records are preserved and reported instead of being replaced.
4. Open **Trips → Needs review**. Compare imported dates, categories, original readings, purpose, endpoints, and vehicle against your original records.
5. For a known manual trip, confirm the actual vehicle odometers and business details before marking it verified.
6. For an imported unknown or estimated source, enter the independently verified **total** miles and explain the evidence used. Original counters remain visible as unverified imported data. A missing GPS interval is not added as mileage automatically.
7. Resolve any reported GPS gaps. A trip that crosses a tax year or effective-rate boundary needs separately verified dated records; the app cannot invent the distance split.
8. Compare the resulting report against your source archive, then export a fresh native backup. Keep the original Python archive as well.

All imported trips start **unreviewed**, even if the old database had a reviewed flag or an Uber label. Reviewed business totals remain zero for those records until the native app's review requirements are satisfied. This is deliberate protection against carrying old assumptions directly into tax totals.

## What is preserved

| Source information | Native representation |
| --- | --- |
| Completed trip start/end timestamps | Original UTC timestamps |
| Saved manual date | Original date, independent of the viewer's timezone |
| Known GPS capture timezone or UTC offset | Original local dates derived from that metadata |
| Older records without timezone metadata | Dates derived using your explicit `--timezone` selection; the choice is recorded in audit evidence |
| Known manual vehicle readings | Vehicle odometer start and end |
| Known GPS measurements | GPS distance, kept separate from vehicle odometers |
| Unknown or estimated counters | `legacy` source, original counter start/end, original source label, and a requirement to verify distance before business review |
| Existing corrections with a usable reason | Corrected total and reason, still unreviewed after import |
| Original Python trip row | Audit detail containing the original fields, including original measurements and provenance |
| Uber/business/personal/commute classification | The corresponding category, with no automatic verification |
| Unsupported/ambiguous classifications such as historical “Other” | Unclassified |
| Soft-deleted trips | Remain deleted and available for restoration |
| Open GPS gaps linked to a trip or overlapping an unlinked interval | Reviewable gaps; no speculative distance is added |
| Driver, vehicle, rate preferences | Imported into an empty/default native profile; an existing configured profile is preserved |

## Deliberate limits

- **Raw GPS point histories and old point receipts are not converted into new native capture records.** They remain in the original database. The exporter prints their table counts; the native import does not claim those points were captured by the new app.
- **The old audit trail is not reconstructed as native edit history.** Each imported trip has a migration audit entry with the original row. Retain the Python database for its complete existing audit table and diagnostics.
- Existing PDF files, server logs, reverse-geocoding caches, capability credentials, and unrelated settings are not imported.
- Open gaps with no matching trip remain in the original database; their omission count is printed. Review them in the source log instead of assuming they were resolved.
- A historical correction lacking a usable reason is preserved in the original audit snapshot but is not accepted as verified corrected mileage. The native record requires conservative review.
- Previously hard-deleted records that are absent from the supplied database cannot be reconstructed.
- The importer validates structure, references, number ranges, and conflicts. It does not establish that a user-supplied backup accurately describes a real drive or makes an expense deductible.
- Imports do not overwrite current conflicting trip revisions or replace an active native session. Resolve the reported differences using the original archive and the current log.
- Importing a native backup containing an active trip does not authorize automatic background tracking. Resume is an explicit user action and missing capture intervals remain reviewable.
- The native version-1 format accepts at most **100 MiB (104,857,600 bytes)** of UTF-8 JSON, **50,000 trips**, **500,000 capture/event records**, **100,000 GPS gaps**, **200,000 audit entries**, and **50,000 tracking-state records** per full backup. Native export enforces the same limits and refuses an unsupported file instead of presenting it as restorable. The Python source database must still be retained if its converted history exceeds the native bounds. Bulk/segmented archives are not implemented in this snapshot; a PDF or CSV does not replace the complete source archive.

## Verification evidence

`tests/test_mobile_export.py` contains seven passing tests for read-only behavior, preservation, stable identities, date handling, and failure paths. `mobile/test/data/fixtures/python_legacy_backup.json` is synthetic output from that exporter. A Flutter data test imports that exact fixture, verifies that all records start unreviewed, checks preserved unknown provenance/deleted state/audit, and confirms that unknown business distance cannot be verified without a documented total.

See [the mobile validation report](../docs/MOBILE_TEST_REPORT.md) for the executed coverage and the phone acceptance work still required.
