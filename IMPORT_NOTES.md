# Source import

Imported from `uber-miles-source-20261114.zip` supplied by the owner from Hermes mobile.

Source ZIP SHA-256: `7dc80522770c622430976bbfcbf566884d71cff6222bbdfbdb03dbf58e29feb0`

All overlapping source files matched the full backup byte-for-byte before import changes. Application source is preserved unchanged. The import extends `.gitignore` to exclude credentials, database files, archives, and other private runtime outputs. The full backup, personal databases, logs, generated PDFs, and Android capability credentials are not included in this repository.

## Verification scope

- Python source parses; JavaScript files pass `node --check`.
- Manifest JSON parses.
- Isolated loopback HTTP smoke test covers the page, health, state, trips, gaps, manifest, service worker, JavaScript, and CSS.
- A synthetic manual trip is created in a disposable test database.
- These checks are not a phone GPS, background tracking, PDF generation, or tax-correctness certification.

## Existing limitations to review before deployment

- `start.sh` contains a phone-specific Python interpreter path; `backfill.py` contains a phone-specific workspace path. Use `python3 server.py` for the basic server; review helper paths before use elsewhere.
- The standard entry point binds to `0.0.0.0` and does not implement application authentication. Do not expose it to an untrusted network or the public Internet.
- Reverse geocoding sends coordinates to Nominatim. The original README's claim that all data stays on-device is therefore not absolute.
- The embedded mileage-rate table has not been independently validated in this import. Verify rates before relying on deduction estimates.
- Browser background-GPS behavior and mileage accuracy require real-device testing.

No open-source license has been assigned by this import.
