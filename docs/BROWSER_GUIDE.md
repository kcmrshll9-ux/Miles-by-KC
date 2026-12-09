# Run Miles by KC in a browser

The browser edition runs a Python server on your phone and opens the mileage
journal in a local browser tab. It stores saved trips in SQLite. If you use the
signed Android app, follow the [phone app guide](../mobile/README.md). To move an
existing browser journal to the phone app, use the [migration guide](../mobile/MIGRATION.md).

## Start the browser app

You need Python 3.10 or newer with SQLite and a modern Android browser. From the
repository directory on your phone, install the requirements and start the server.

```bash
python3 -m pip install -r requirements.txt
python3 server.py
```

On the same phone, open [localhost:8531](http://localhost:8531). Chrome can
add the app to the home screen. Keep the Python process running when you use it.
The server listens on the phone's loopback address, and the browser can request
location access on `localhost`.

For a background start, run `bash start.sh`. It checks whether the app is
already running. If Hermes uses a Python interpreter outside your `PATH`, set
`MILEAGE_PYTHON` to that executable.

### Configuration

| Variable | Purpose |
| --- | --- |
| `MILEAGE_DB` | Path to the SQLite database. Defaults to `mileage.db` beside the server. |
| `MILEAGE_PORT` | Local port. Defaults to `8531`. |
| `MILEAGE_PDF_DIR` | Folder for exported PDFs. Defaults to `pdfs/` beside the server. |
| `MILEAGE_PYTHON` | Python executable used by `start.sh`. |
| `MILEAGE_SUPPORT_URL` | HTTPS Buy Me a Coffee profile. Defaults to [KC's support page](https://buymeacoffee.com/run4ourfun). |
| `MILEAGE_SUPPORT_ENABLED=0` | Hides the optional support button in Settings. |
| `MILEAGE_DISTRIBUTION=play` | Hides the external support button in this distribution. |

## Record, review and export

1. **Start while parked.** Open **Track**, check GPS and server status, and
   start the shift. Keep the page visible. Android can suspend browser GPS when
   the screen locks or you switch apps. A screen wake lock helps while the page
   is visible. If you need to switch away, record your vehicle odometer readings.
2. **End the shift.** Check the saved-point status and let pending captures
   sync. Captures retain their original times, and retrying a saved capture
   preserves a single copy.
3. **Review in Trips.** Choose Uber business, other business, personal, commute
   or unclassified. Add the route, business purpose and vehicle. Automatic
   drive detection is off on a new installation, and detected trips start
   unclassified. You can also enter trips using vehicle odometer readings.
4. **Check any missing GPS interval.** If your records support a correction,
   edit the existing trip's **whole-trip total** and record the reason. The
   original readings and edit history stay in the journal. You can restore a
   deleted trip.
5. **Export in Reports.** Choose a date range and download a PDF or CSV.
   Completed, reviewed business trips contribute to the business total. Rates
   use each trip's date by default. Unsupported dates remain unresolved. Under
   **Settings**, you can select a custom rate or switch back to automatic
   rates. [Mileage records and rate details](TAX_RECORDS.md)

## Back up and restore

In **Reports → Protect your records**, choose **Download database backup**.
Wait for pending captures to sync first. The SQLite snapshot contains saved
trips, location records, settings, corrections and audit history. Browser-queued
captures, exported PDF files and Hermes capability credentials are stored
separately. Back up regularly and before moving or updating the installation.

To restore, stop the server and preserve a copy of the current database and any
SQLite sidecar files. Place the backup at the configured `MILEAGE_DB` path,
with the old database's sidecar files kept separately, then restart the server
and check the restored trips. Store backups privately because they contain
precise location history.

## Upgrade an existing installation

Finish the shift, sync pending captures, make a database backup and stop the
old server before replacing the source files. Keep the same database path,
browser host and port, including on older installations named `uber-miles`.
Existing storage and recorder identifiers continue to work under the new name.
Restart the server and reload the app. Keep browser site data intact while any
captured points are waiting to sync.

At startup, the server adds any missing tables and columns in place. Existing
distances and vehicle odometer values are preserved. Older records with
insufficient measurement or review history are marked for review. Notes,
distances and prior labels are retained, with ambiguous classifications shown
as Unclassified. Review these trips to include eligible miles in business totals.

## Privacy

By default, trips are stored in the phone's SQLite database and pending
captures in browser storage. Place lookup is off. Enabling it allows report
generation to send trip endpoint coordinates to OpenStreetMap's Nominatim
service for approximate place names. You can also enter places manually.
The support button opens Buy Me a Coffee without including mileage records
in the link. Keep any exported reports and backups in a location you control.
[Browser data handling](PRIVACY.md)

## Maintenance and checks

From the repository root, run the browser and server checks with synthetic
records and temporary databases.

```bash
python3 -m unittest discover -s tests -p 'test_*.py' -v
node --test tests/test_client.cjs
node --check static/app.js
node --check sw.js
bash -n start.sh
```

Use these read-only diagnostics to inspect a database. `backfill.py` replays
recorded points and compares the result with the stored GPS counter.
`find_gaps.py` lists capture interruptions. Enter supported corrections through
the app so the original readings and the reason remain in its audit history.

```bash
python3 backfill.py /path/to/mileage.db
python3 find_gaps.py /path/to/mileage.db
```

See the [Android release plan](ANDROID_RELEASE.md) for device testing, the
[browser review](REVIEW.md) for implementation findings, and the
[original import notes](../IMPORT_NOTES.md) for the source history.
