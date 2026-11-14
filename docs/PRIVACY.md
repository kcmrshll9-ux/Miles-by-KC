# Data handling in the current app

This describes the current local Python/PWA implementation. It is a technical
disclosure, not a published Google Play privacy policy. A Play release still
needs a public policy URL, a developer privacy contact and accurate Data safety
declarations for its final native code and dependencies.

## What is recorded

- Location captures: timestamp, latitude/longitude, reported accuracy and speed,
  whether distance was counted, and identifiers used to prevent duplicate retry
  processing.
- Trips: dates/times, classification, mileage, endpoints, purpose/notes, vehicle,
  review state, corrections and correction reasons.
- Optional driver name and vehicle description for reports, app settings, and
  limited diagnostic messages.
- Edit history with original and updated trip values. Recoverably deleted trips
  remain in the database and backup.

Location is used to measure driving distance. Browser permission alone does not
make background tracking reliable. The app shows interruptions for review.

## Where data is stored

The server stores records in the SQLite file selected by `MILEAGE_DB` (default
`mileage.db`). Captures awaiting delivery remain in browser local storage. The
service worker stores interface assets; it does not cache API responses,
reports or backups. PDFs are saved under `MILEAGE_PDF_DIR` (default `pdfs/`).

The server listens only on this device's loopback address. Local storage is not
application-level encryption. The device lock, operating system and filesystem
protections matter; other software with access to these files can read them.

## External requests

The default app includes no account system, analytics, ad network or automatic
cloud synchronization. No remote font, support widget or donation image is
required to render its interface.

**Optional place lookup:** if enabled, report generation can send trip endpoint
coordinates to OpenStreetMap Nominatim. That service also receives normal network
request metadata, such as an IP address. Approximate names are cached locally.
Leave lookup disabled to enter places manually. Previously sent data cannot be
recalled by turning the switch off. [OpenStreetMap privacy policy](https://osmfoundation.org/wiki/Privacy_Policy)

**Optional support link:** tapping Buy Me a Coffee visits
<https://buymeacoffee.com/run4ourfun>. The link contains no trip data. The external
site handles its own cookies, accounts and payment information; no purchase is
required to use this app. [Buy Me a Coffee privacy policy](https://www.buymeacoffee.com/privacy-policy)

**Hermes Downloads handoff:** in the supported Hermes workspace, the server may
ask the on-device Hermes capability service to copy a generated PDF to Downloads.
Capability credentials are runtime-only files, excluded from Git and backups.

## Retention, deletion and backups

Trip/location records and audit history remain until their database is removed;
there is no automatic expiry of the tax ledger. Deleting a trip in the interface
removes it from ordinary lists and totals but retains it for recovery and audit.
That is a recoverable deletion, not permanent erasure.

To erase local data completely, stop the server, remove its database and SQLite
sidecar files, remove exported PDFs and backup copies you no longer want, and
clear this site's browser data. Clearing site data also erases any queued
captures that have not reached the server. Uninstalling the PWA alone may leave
the Hermes workspace and downloaded files intact.

A database backup contains precise location and correction history. Store it
privately. PDF and CSV exports are separate copies; removing the app or a trip
does not remove copies already downloaded or shared. Browser-pending captures
are not in a server database backup until they have been delivered.

Before public release, add a clear in-app erase/retention workflow, verify the
native platform's backup behavior, and publish the owner's privacy contact.
