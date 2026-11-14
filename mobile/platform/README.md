# Native recording overlays

These sources overlay a generated Flutter project. Copy `android/` and `ios/`
from this directory over the matching generated platform folders. Keep the
application ID/namespace `com.kcmrshll9.milesbykc`, Android minimum SDK 26 and
target SDK 36, and iOS minimum 15. Flutter 3.41 or later is required for the
included `FlutterImplicitEngineDelegate` / UIScene entry point.

The iOS implementation deliberately lives in the already-referenced
`Runner/AppDelegate.swift`; no additional Xcode source-file references are needed.
It imports the system CoreLocation, SQLite3 and CryptoKit modules. Preserve the
generated Flutter plugin registration and build settings. The Android manifest
includes the location foreground service and notification permissions, with no
boot receiver or always-on background-location permission.

## Capture and recovery

Android uses `LocationManager` in a native foreground service, with a persistent
recording notification and a session-specific Stop action. Closing the Flutter
screen does not stop that service. The notification permission is an app-level
prerequisite so the recording indicator and Stop action remain visible; Android
itself does not require notification permission merely to start an FGS.

iOS uses a native `CLLocationManager` with background location updates enabled,
a visible background indicator and When In Use authorization. It begins only
while the app is active after an explicit start/resume action. Background mode
does not override force-quit, system termination or permission revocation.

Both platforms write captures and lifecycle events to a private SQLite outbox
before Dart reads them. WAL and FULL synchronization protect committed records.
SQLite transactions pair state updates and events. iOS sets the directory,
database and WAL/SHM files to protection until first user authentication so a
previously unlocked phone can keep recording while locked. Native outboxes are
excluded from automatic OS backups; a drained application-ledger backup is a
separate operation.

Original capture timestamps, capture-time UTC offsets, session IDs and stable
record IDs survive retries. Out-of-order or duplicate native callbacks do not
advance the last-fix heartbeat backwards. Reads do not delete anything. The Dart
ledger must commit a whole record before acknowledging its ID.

An existing persisted session is marked interrupted after process recreation;
neither app launch nor reboot silently resumes location access. Permission loss,
disabled location and storage failures pause capture. Status exposes the reason
and whether explicit resume is needed. Missing intervals at the beginning,
middle and end of a recording segment create gap events; no guessed mileage is
added. Every Stop checks the expected session ID and writes a stopped event
before ordinary teardown. A storage failure still stops the sensors and reports
that the Stop event could not be saved.

## Channel contract

Channel: `com.kcmrshll9.milesbykc/tracker`. The injectable Dart interface is
`TrackerPlatform` in `lib/platform/native_tracker.dart`.

| Method | Arguments | Result |
| --- | --- | --- |
| `status` | none | Current permission, actual running state, freshness, session ownership and outbox count. |
| `requestPermission` | none | Status after the system permission request; never called automatically on launch. |
| `openSettings` | none | Opens this app's system settings. |
| `start` | `sessionId` | Status after native capture starts; an existing different session is rejected. |
| `stop` | `sessionId` | Status after Stop; an open session requires an exact ID match. |
| `readBatch` | `limit` from 1 to 1,000 | Records in native append order; no deletion. |
| `ack` | Up to 1,000 `ids` | Transactional deletion of only these already-committed records; retrying is safe. |

Each record includes `id`, `sessionId`, `type` (`fix` or `event`),
`timestampMs` and `utcOffsetMinutes`. A fix includes coordinates, horizontal
accuracy and optional speed. Events use `event`/`message`; gap events add
`gapStartTimestampMs` and `gapEndTimestampMs`. Lifecycle event names include
`started`, `resumed`, `stopped`, `interrupted`, `permission_revoked`,
`location_unavailable`, `storage_error` and `gap`.

## Verification boundary

These files provide native implementations; they are not evidence of a physical
road test. Validate both platform builds and exercise permission denial/revocation,
process death, notification Stop, screen lock, another app in the foreground,
lost GPS, storage exhaustion, retry/ack and restore before distributing a release.
Record which devices and OS versions actually passed. Do not claim continuous
tracking through force-quit, reboot, or manufacturer power restrictions.

## iOS storage and privacy manifest

Native launch excludes this app's Documents and ApplicationSupport directories
from automatic backup before Flutter opens its ledger. Existing ledger and
SQLite sidecar files keep their paths and contents; only backup and protection
metadata changes. Files remain accessible after the first device unlock so
screen lock does not prevent a running shift from saving GPS records. The app
must explain that users need explicit exports to keep a separate backup.

`Runner/PrivacyInfo.xcprivacy` describes the current app-owned code: no tracking,
no developer collection of on-device records, and no direct use of Apple's
required-reason API categories. The Swift implementation uses SQLite metadata,
not UserDefaults, and does not read file timestamps, uptime, or free disk space.
Flutter and plugins supply their own manifests. Inspect the final archive's
combined privacy report and dependencies before a store submission; this file
does not certify the whole distribution or future code changes.

## Native channel device tests

`integration_test/native_tracker_test.dart` uses the real native channel on an
isolated Android emulator or iOS simulator. Pregrant precise location and, on
Android, notification permission. Inject location through the simulator tools
throughout each run. The production channel has no location injection method.

Run `flutter drive --keep-app-running --driver=test_driver/integration_test.dart
--target=integration_test/native_tracker_test.dart -d <device>` with these Dart
defines in two successive launches, preserving app data:

1. `--dart-define=NATIVE_TEST_PHASE=capture
   --dart-define=NATIVE_TEST_SESSION=<unique-token>` verifies native fixes,
   session ownership, rejected mismatched commands, and a durable Stop. It keeps
   the records unacknowledged and leaves a second test session active.
2. Force-stop the Android app or terminate the iOS app, then run the same target
   with `--dart-define=NATIVE_TEST_PHASE=recover` and the identical session token.
   This requires an interrupted persisted session without automatic recording,
   reads original fixes from the prior process, explicitly resumes and stops,
   and checks stable reads plus selective, repeatable acknowledgement.

Keep `--keep-app-running` on both invocations: this Flutter version otherwise
uninstalls the app after a driver run, removing the records the recovery phase
is meant to verify. Stop the process explicitly; preserve the installation.

Omit the phase define for a single-launch `smoke` run that ends stopped. These
tests acknowledge only their own test sessions. A failed test preserves records
and attempts to stop only its own open recording. Run them on disposable test
devices; they are not a substitute for road, lock-screen, battery restriction,
permission revocation, notification-action, or device storage-failure testing.

Primary implementation references checked November 14, 2026:

- [Android location foreground service](https://developer.android.com/develop/background-work/services/fgs/service-types#location)
- [Android notification permission](https://developer.android.com/develop/ui/compose/notifications/notification-permission)
- [Apple When In Use authorization and background updates](https://developer.apple.com/documentation/corelocation/cllocationmanager/requestwheninuseauthorization())
- [Apple background location mode](https://developer.apple.com/documentation/corelocation/cllocationmanager/allowsbackgroundlocationupdates)
- [Apple file protection until first authentication](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication)
- [Flutter UIScene method-channel registration](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate)
- [Apple backup directory exclusion](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup)
- [Apple required-reason API categories](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)
- [Apple App Privacy collection definition](https://developer.apple.com/app-store/app-privacy-details/)
