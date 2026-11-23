# Miles by KC security policy

## System and scope

This repository contains a personal Python/PWA mileage journal and a native
Android/iPhone implementation under `mobile/`. KC, GitHub account
`kcmrshll9-ux`, owns the project. The Python service is for loopback on one device;
it is not a hosted multiuser service. The native apps keep records on the device.

Precise location history, trip purpose, vehicle details, tax records, exports,
backup files and signing credentials are sensitive project assets. Review both
implementations, native capture code, import/export paths and build workflows.

## Trust boundaries

Treat GPS data, imported backups, report text, file names, browser requests and
third-party dependencies as untrusted input. A trip label alone does not establish
business purpose. A device location permission alone does not authorize starting
a new recording session. Imported records must not silently replace existing
measurements or become verified business mileage.

The native recorder and user interface have separate lifetimes. A fix must be
durably saved before the native spool acknowledges it; retries must preserve the
original timestamp and identifier. App restarts must surface interrupted sessions.

## Required properties

- Location recording starts after an explicit user action and permission check,
  with visible recording status and a way to stop it.
- Background recording is tied to that session. Do not silently restart on boot
  or request broader location access without a concrete feature and disclosure.
- Preserve original measurements and correction history. Never invent mileage
  for a GPS gap or automatically count every detected drive as business use.
- Validate and bound imports before committing. Restoration must preserve current
  records and deduplicate replayed evidence, with a clear result to the user.
- Keep precise records and signing secrets out of Git, CI logs and public build
  artifacts. Tests use synthetic records. Release signatures come from protected
  secrets, never a checked-in keystore or the Android debug key.
- Exports are user initiated. CSV cells and PDF content must not execute formulas
  or interpret arbitrary markup supplied through trip notes.
- Python requests remain loopback and same-origin guarded. Its service worker
  caches only public interface assets, never private API/report/backup responses.
- Native build workflows use least-privilege tokens, pinned dependencies, bounded
  run times and separate review/test builds from signed store distribution.

## Reporting and assessment

Report realistic violations of these properties, including loss/corruption of
evidence, unauthorized location recording, unintended sharing, import abuse,
signing-secret exposure or a reachable request-boundary bypass. Prioritize by
actual reachability and impact. Tests and comments describe intended behavior;
they do not prove a control is effective.

No vulnerability class is excluded, no finding is suppressed and no security risk
is accepted by this policy. Contact the repository owner privately before placing
precise location data, credentials or exploit details in an issue. A public
security contact will be added before public distribution.

## Known limitations

Device filesystem protections are not a promise of app-level database encryption.
Downloaded reports and backups are independent copies. App uninstall/deletion
does not erase files already exported or shared. Physical-device background,
permission, lock-screen and battery behavior must be checked before release.

An existing native ledger is checked through a read-only SQLite connection before
writable opening, and a failed check stops startup without resetting the file.
The Android native capture spool uses an explicit non-deleting corruption handler.
The pinned `sqflite_android` 2.4.6 read-only path also preserves corrupt files, but
its writable path retains Android's default corruption handler. A failure first
detected during a later writable operation can therefore still trigger platform
file deletion. The startup check narrows this risk; it does not establish complete
runtime corruption recovery. Keep independent backups, and require a supported
non-deleting writable handler plus Android fault-injection evidence before making
a stronger preservation claim.

The repository is private. Additional GitHub rules/settings are effective only
after their save is verified; see the release status for pending account steps.
No document or passing automated test implies Google Play or App Store approval.
