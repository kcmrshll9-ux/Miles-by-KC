# Miles by KC — native app privacy policy draft

Last updated: December 9, 2026. Scope: the Android and iPhone application in
`mobile/`. The separately operated Python/browser version has its own data
description in [PRIVACY.md](PRIVACY.md).

**Publication status:** this draft describes the current implementation. The
owner must provide a working public support/privacy contact and host the final
policy at a public HTTPS URL before store submission. A link to this private
repository is not a public privacy-policy URL.

## Information stored on your phone

Miles by KC stores the driver and vehicle details you enter, trip dates,
classifications, purposes, places, mileage, corrections, review history,
settings, and location samples recorded during a shift you start. Location
samples may include precise latitude/longitude, accuracy, speed and capture
time. The app records interruptions so you can review incomplete trips.

The app uses this information to maintain your mileage journal and prepare the
reports you request. It has no user accounts, advertising, analytics, cloud
sync, or automatic place-lookup service. The app does not send mileage or
location records to the developer. It does not sell records or use them for
advertising.

## Location and background recording

The app explains location use before asking the operating system for permission.
You can use manual odometer entries without granting location access. If you
start a shift, native location recording is designed to continue while another
app is visible or the screen is locked. Android displays a recording
notification; iPhone uses the operating system's location indicators.

You can stop recording in the app, use the Android notification's Stop action,
or revoke permission in device settings. Forced termination, revoked permission,
device shutdown, battery restrictions or unavailable GPS can interrupt capture.
The app does not silently resume after a force-stop or restart. Review and
explicitly resume an interrupted shift if appropriate.

## Sharing and external links

PDF, CSV and JSON backup exports are created on your device. You choose whether
and where to share or save them using the system sheet or file picker. A chosen
email, storage or messaging app may upload the exported file under that
service's terms. Exported copies are outside this app's control.

When you open the GPS street map, the app requests map tiles for the area in
view from OpenStreetMap. The tile service receives the requested map area and
your IP address. The app draws the recorded positions on your phone. Tapping
**Open in Google Maps** shares the selected point with Google Maps.

A direct-distribution version may show an optional Buy Me a Coffee link. It
opens `https://buymeacoffee.com/run4ourfun` in an external browser. No mileage
record is added to that URL. The site's own privacy policy applies. Store
review builds have this link disabled. Contributions do not unlock features.

## Storage, retention and deletion

Records stay in app-private SQLite storage until you remove them, clear the
app's data, or uninstall the app. App-managed records are excluded from normal
automatic operating-system backup; make deliberate JSON backups to retain your
history. Device security, lock-screen settings and any system-level tools remain
under your control. The app does not add a separate password or encryption key.

Deleting a trip in the interface moves it to a recoverable state. It preserves
the record and audit history and is not permanent erasure. To erase all locally
stored app records, clear the app's storage on Android, or delete the app (not
merely offload it) on iPhone. Remove exported files separately from wherever you
saved or shared them. Reinstalling does not recover an unexported journal.

Backups contain sensitive trip and precise-location history. Store and share
them carefully. Import merges validated records; existing conflicts are
reported for review instead of overwritten.

## Contact and changes

**Owner action required before publication:** add the public support/privacy
contact for Miles by KC. Do not publish this draft with an unresolved contact.
Updates to the app's data handling must be reflected in this policy and the
store privacy disclosures before the changed build is released.
