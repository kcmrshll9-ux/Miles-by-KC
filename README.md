# Miles by KC

**Business mileage & trip records**

This private repository contains the app source and Android release materials.
The native app lives in [mobile/](mobile/README.md). The
[downloads folder](downloads/README.md) contains installation instructions,
release notes, previews, and the historical publishing tools. Android users can
download versioned installers from the [public releases page](https://github.com/kcmrshll9-ux/miles-by-kc-downloads/releases).

A phone-focused mileage log for independent rideshare drivers. Record a driving
session, review its business purpose and route, enter vehicle-odometer trips when
needed, and export a PDF or CSV for your records.

**Phone app:** the new [Android and iPhone app](mobile/README.md) lives in
`mobile/`. It uses on-device SQLite and native location recording, with no
Python server or Hermes dependency. Native build and test workflows are included;
see the [test evidence](docs/MOBILE_TEST_REPORT.md) and
[release requirements](docs/MOBILE_RELEASE.md) for what is verified and what is
still needed before store distribution. It is not yet published on Google Play
or the App Store.

**[Download Miles by KC Test 0.1.3 for Android](https://github.com/kcmrshll9-ux/miles-by-kc-downloads/releases/download/v0.1.3-test.4/Miles-by-KC-0.1.3-Android-test.apk)**

This direct APK supports Android 8.0 and newer. Version 0.1.3 filters isolated
GPS spikes and flags sustained outages. The simulated drive with 117 isolated
spikes finished with the expected mileage and zero gap alerts. Physical-phone
road accuracy and locked-screen behavior still need field testing.

These test builds use temporary signing keys. Save a full JSON backup before
uninstalling an older version if you want to keep its trips. The optional
**Buy Me a Coffee** button is under **Settings** in the direct-download build.
[Release notes and checksum](https://github.com/kcmrshll9-ux/miles-by-kc-downloads/releases/tag/v0.1.3-test.4)

**Existing browser version:** Android can suspend a browser when another app is open
or the screen is locked. Keep this page visible for this version. A screen wake
lock helps while visible but does not provide native background GPS. Review gaps
against vehicle records before relying on a trip. See the
[Android release plan](docs/ANDROID_RELEASE.md). The instructions below retain
support for this existing Python/PWA version. Native phone setup, backups and
installation are documented separately in [mobile/README.md](mobile/README.md).

## What is improved

- Four phone screens: **Track, Trips, Reports and Settings**, with large controls
  and separate GPS, local-server and saved-point status.
- Explicit **Uber, Business, Personal, Commute and Unclassified** categories.
  Automatically detected drives start unclassified; detection is off on a new
  installation. Review completed trips before they enter business totals.
- Business-purpose and start/end place fields, vehicle identity, and an explicit
  distinction between phone GPS distance and actual vehicle odometer readings.
- Offline location captures retain their original timestamps and stable IDs.
  Retries do not add the same capture twice. Missing GPS segments are flagged,
  never converted from a speed estimate into deductible miles.
- Reviewed mileage corrections with a reason, original readings retained, an
  audit log, and recoverable trip deletion.
- Date-range PDF and CSV exports, effective-date IRS rates, a selectable manual
  rate, and a way back to automatic rates. Unsupported rate years remain
  unresolved instead of silently using an old rate.
- A downloadable SQLite backup, local-only server binding, and optional place
  lookup that is off until enabled.
- An optional [Buy Me a Coffee](https://buymeacoffee.com/run4ourfun) button in
  Settings. No app features require a contribution.

These changes improve records; they do not certify a deduction or prove actual
road distance. [Tax record guidance and remaining work](docs/TAX_RECORDS.md)
explains the distinction.

## Run the existing browser version

Requires Python 3.10 or newer with SQLite, and a modern Android browser.

```bash
cd /path/to/uber-miles
python3 -m pip install -r requirements.txt
python3 server.py
```

On **that same phone**, open **http://localhost:8531**. Chrome can install the app
to the home screen. The Python process must remain running; installing the PWA
does not install or start its server.

Use `localhost`, because browser location access requires a secure context.
An ordinary LAN IP over HTTP does not meet that requirement. The server binds
to `127.0.0.1` and is intended for this device only.

For an idempotent background start:

```bash
bash start.sh
```

If Hermes uses a Python executable outside PATH, set `MILEAGE_PYTHON` to that
executable when calling the script. There is no hard-coded phone filesystem path.

### Configuration

| Variable | Purpose |
| --- | --- |
| `MILEAGE_DB` | Database path; defaults to `mileage.db` beside the server. |
| `MILEAGE_PORT` | Local port; defaults to `8531`. |
| `MILEAGE_PDF_DIR` | Folder for generated PDFs; defaults to `pdfs/`. |
| `MILEAGE_PYTHON` | Python executable used by `start.sh`. |
| `MILEAGE_SUPPORT_URL` | Optional HTTPS Buy Me a Coffee profile override. Default: `https://buymeacoffee.com/run4ourfun`. |
| `MILEAGE_SUPPORT_ENABLED=0` | Hide the optional support button. |
| `MILEAGE_DISTRIBUTION=play` | Hide the external support button pending the Play release policy decision. |

The distribution setting only controls the link. It does **not** create an
Android build or establish Play compliance.

## A useful driving routine

1. While parked, open **Track**, check GPS and server status, and start the shift.
2. Keep the browser visible during this version's recording. If it cannot remain
   visible, use physical odometer readings as your independent record.
3. End the shift while parked. Check for pending captures or missing GPS periods.
4. In **Trips**, set the classification, business purpose and route. Verify the
   mileage and mark the completed record reviewed.
5. In **Reports**, choose the date range and download the PDF or CSV. Back up the
   database regularly and before replacing or updating your phone.

A lost GPS interval is not evidence of how far you drove. Correct the existing
trip's **total** from verifiable records; do not add the same trip again as
another business entry.

## Upgrading an existing installation

**Back up your real database before starting the new code.** Stop the old server
before replacing source files. The first start adds columns and tables in place;
it does not rewrite stored mileage or vehicle odometer amounts.

Imported records are marked for review because the old schema cannot establish
their original measurement source and business verification. Their prior label,
notes and distance remain available, except ambiguous classifications are shown
as Unclassified. Totals can therefore be lower until you review those records.
This is an intentional change, not a missing-data migration.

If the browser still shows the previous interface, reload after the new server
starts. Do not clear browser site data while captured points are still queued.

### Updating to the new name

The app is now called **Miles by KC**. Upgrade in the existing project directory
and keep the same database path and `localhost` port so the app can continue to
find saved trips and pending browser captures. Finish the active shift and sync
pending captures before closing the old app tabs and reopening the updated app.

The GitHub repository and setup folder retain the `uber-miles` name. Internal
storage, recorder coordination and backup-format identifiers also retain their
original names for compatibility. The public name change does not require a new
database or clearing browser site data.

## Backups and restoring

Use **Reports → Download backup** to obtain a consistent SQLite snapshot. It
includes trips, location records, settings, corrections and audit history.
It does not include queued captures still in the browser, previously exported
PDF files or Hermes capability credentials. Let pending captures save first.

To restore, stop the server, preserve the current database separately, and place
the chosen backup at the configured `MILEAGE_DB` path before restarting. Do not
overwrite a database while its server is running. Keep the backup private; it
contains precise location history. A guided in-app restore workflow remains
future Android work.

## Privacy

Records stay in the local SQLite database and browser queue by default. No
account, analytics script, advertising SDK or cloud sync is included.

If you enable **place lookup**, trip endpoint coordinates are sent to
OpenStreetMap's Nominatim service to obtain approximate place names. You can
leave lookup off and enter the places yourself. Tapping Buy Me a Coffee opens
an external site; no mileage record is included in that link.

Downloaded reports and backups are independent copies you control. See
[Data handling](docs/PRIVACY.md) for storage, retention and deletion details.

## Checks

```bash
python3 -m unittest discover -s tests -p 'test_*.py' -v
node --test tests/test_client.cjs
node --check static/app.js
node --check sw.js
bash -n start.sh
```

The checks use synthetic records and temporary databases. They do not exercise
GPS on a physical phone, Android battery policies, Hermes file handoff or
Google Play submission. The Android plan includes the necessary device tests.

## Maintenance diagnostics

```bash
python3 backfill.py /path/to/mileage.db
python3 find_gaps.py /path/to/mileage.db
```

Both commands open the database read-only. The former `backfill.py --apply`
mode is disabled because its GPS rebuild could overwrite manual vehicle
odometer entries. Make documented corrections in the app instead.
`find_gaps.py` lists capture interruptions; it neither guesses mileage nor
dismisses a review flag.

## Project status and support

[Review findings](docs/REVIEW.md) · [Android release plan](docs/ANDROID_RELEASE.md) ·
[Tax records](docs/TAX_RECORDS.md) · [Original import notes](IMPORT_NOTES.md)

Miles by KC is an independent project and is not affiliated with Uber or the IRS.
The owner selected this public name; it has not received comprehensive trademark
clearance. Review the final name, icon and store listing before public release.
The original project source is proprietary; see [COPYRIGHT.md](COPYRIGHT.md).
Third-party dependencies keep their own licenses. A private repository and
copyright notice do not make distributed binaries impossible to reverse engineer.

[☕ Buy Me a Coffee](https://buymeacoffee.com/run4ourfun) — optional support for
development; all current app features remain available.
