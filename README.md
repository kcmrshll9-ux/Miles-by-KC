# Uber Miles

A self-hosted GPS mileage tracker for rideshare/tax mileage. The phone's browser
acts as the GPS sensor (device odometer), trips are tagged as Uber/Personal,
and IRS-style mileage-log PDFs are generated for tax reporting.

Runs as a local web server + installable PWA (home-screen app) — no cloud, no
accounts, all data stays on the device.

## Quick start

```bash
pip install reportlab          # only external dependency
python3 server.py              # serves http://0.0.0.0:8531
```

Then on the phone open `http://localhost:8531` **in a normal browser tab**
(localhost is a secure context, which the browser requires for GPS; an
IP-address origin blocks geolocation) and use the browser's "Install app"
option for the best experience.

Env overrides: `MILEAGE_DB` (sqlite path), `MILEAGE_PORT` (default 8531).

## How it works

- `server.py` — stdlib `http.server` + `sqlite3` + reportlab. Receives GPS
  fixes, maintains a device odometer with noise/teleport filtering
  (`step_decision`), auto-detects Uber shifts from speed, bridges gaps when
  the browser tab is throttled, flags suspected unmeasured drives for manual
  review (`gap_events` — never auto-counted), reverse-geocodes trip endpoints
  (Nominatim, cached) and exports PDFs with per-trip-date IRS mileage rates.
- `static/app.js` — phone client: `watchPosition` capture, offline point queue
  (localStorage, replayed with original timestamps), wake lock while a shift
  is open, shift/trip/gap review UI.
- `sw.js` / `manifest.json` — service worker (network-first shell) + PWA
  manifest enabling home-screen install.

## Tools

- `start.sh` — idempotent start/verify script.
- `backfill.py` — replays `raw_points` through the current odometer logic and
  rebuilds mileages (dry run by default, `--apply` to write). Back up the DB
  first.
- `find_gaps.py` — scans history for frozen-tab gaps and inserts reviewable
  gap events (run with the server stopped).

## Notes

- Keep the app open (or installed, ideally in split-screen) while driving;
  browser GPS stops when the tab is frozen. Lost-drive gaps are surfaced for
  manual backfill rather than guessed into the log.
- Odometer readings are phone-tracked distances, not the car's dashboard
  odometer — spot-check and correct manually if they drift.
- PDFs land in `pdfs/`; the IRS log includes date, purpose, approximate
  From/To (geocoded), odometer start/end, and business-miles totals.
