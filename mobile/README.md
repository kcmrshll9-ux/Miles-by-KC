# Miles by KC — phone app

An Android and iPhone mileage journal built with Flutter. The app records an
explicitly started shift through native location services and saves captured
records on the phone before the interface processes them. It does not need the
Python server, Hermes, a web browser, an account, or a paid contribution.

## Daily use

1. While parked, open **Track** and read the location explanation. Allow precise
   location when you want to record a shift. Manual entries work without GPS.
2. Tap **Start shift**. Android shows an ongoing recording notification; iPhone
   shows the operating system's background-location indicator when applicable.
3. End the shift in the app (or the Android notification). Check any interruption
   warning. After a forced stop or restart, recording requires an explicit resume.
4. In **Trips**, enter the classification, business purpose, places and vehicle.
   Check the mileage against your records and mark the completed trip reviewed.
5. In **Reports**, choose a date range and share a PDF or CSV. Export a JSON
   backup before changing phones. Import merges valid records and reports
   conflicts; it does not silently replace existing trips.

Automatic trip detection is not included in this native release. GPS distance
is separate from a physical vehicle odometer. Missing location intervals are
flagged and are never filled using guessed miles. Only completed, reviewed
business records enter business totals. Deduction figures are estimates, not
tax savings or a guarantee that an expense qualifies.

## GPS signal loss

When the phone regains a reliable GPS fix during a shift, the app resumes
measuring automatically. A recovered signal loss stays in the trip's history
and requires no mileage correction or dismissal. The GPS total includes the
distance the phone could measure.

In **Trips**, tap **GPS signal map** on the affected trip. The map shows the
last reliable fix before the loss and the first reliable fix after it together.
Use the interval times to switch between separate outages. If the phone never
recorded one of the endpoints, the app shows the available evidence.

Recorder shutdowns and other unresolved interruptions still appear under
**Trips → View GPS gaps**.

To check the mileage, use records covering the whole trip. Choose **Edit
affected trip**, turn on **Correct the total miles**, then tap **Verify with
odometer**. Enter the trip's starting and ending readings to see the total
and its difference from the recorded GPS miles. **Use total and readings**
fills the correction fields for review. Save the trip to keep the correction.

A warning means the app could not trust or measure part of the GPS sequence;
it does not by itself prove how many miles were missed. When the shift is over,
check the affected trip against your records. If you have a verified total,
enter it with its supporting correction reason. Dismiss an interval only after
checking that no correction is needed. Opening the review screen does not
resolve warnings or change mileage.

Existing signal-only gaps with saved recovery evidence also move into signal
history. Raw captures and recorded mileage stay intact. If new capture evidence combines overlapping
warnings, their original IDs, times and reasons are retained in the audit history.
Rejected implausible GPS points no longer replace the last trusted position.
Repeated native intervals within one continuous period without a reliable
position are combined; genuinely separate outages remain separate. Missing
distance is never invented to fill a warning.

Version 0.1.3 keeps isolated GPS spikes in the capture log. If a good reading
returns within 30 seconds, recording continues from the last trusted position.
A shift ending before recovery and explicit recorder interruptions still appear
in GPS review. After sustained jumps,
two consistent fixes establish a fresh position without adding miles across the
outage. The new rule applies to newly captured readings.

## Supported build targets

| Target | Configuration | What the review build provides |
| --- | --- | --- |
| Android | Android 8.0+; target API 36 | Installable debug APK with separate `.dev` application ID; unsigned release AAB |
| iPhone/iPad | iOS 15+ | Simulator app and unsigned device app; a real device distribution requires Apple signing |

The production identifier is `com.kcmrshll9.milesbykc`. The Android test app uses
`com.kcmrshll9.milesbykc.dev` to keep test records separate. Test data does not
automatically become production data: use a backup you have reviewed.

## Build and test

Use the pinned Flutter **3.47.9** SDK (Dart 3.13.7). The exact official SDK commit
is checked by `.github/actions/flutter-setup/action.yml`. Dependencies are
locked in `pubspec.lock`. Android builds need Java 17 and the Android SDK; iPhone
builds need macOS and Xcode. From the repository root:

```bash
python3 scripts/prepare_native.py
cd mobile
flutter pub get --enforce-lockfile
flutter analyze
flutter test --coverage
flutter test test/ui/support_link_test.dart --dart-define=DISTRIBUTION=direct --dart-define=MILEAGE_SUPPORT_ENABLED=true --dart-define=EXPECT_SUPPORT_ENABLED=true
flutter build apk --debug --dart-define=DISTRIBUTION=direct --dart-define=MILEAGE_SUPPORT_ENABLED=true
flutter build appbundle --release --obfuscate --split-debug-info=build/private-symbols/android --dart-define=DISTRIBUTION=store --dart-define=MILEAGE_SUPPORT_ENABLED=false
```

On macOS:

```bash
flutter build ios --simulator --debug --no-codesign --dart-define=DISTRIBUTION=store --dart-define=MILEAGE_SUPPORT_ENABLED=false
flutter build ios --release --no-codesign --obfuscate --split-debug-info=build/private-symbols/ios --dart-define=DISTRIBUTION=store --dart-define=MILEAGE_SUPPORT_ENABLED=false
```

The GitHub **Native phone builds** workflow performs these checks and attaches
artifacts to the workflow run. Artifacts expire after 14 days; preserve any
release and its matching private symbol files securely. Unsigned builds are not
ready for store upload or installation on an ordinary iPhone.

`platform/android/` and `platform/ios/` contain the canonical handwritten native
files. Run `prepare_native.py` after editing these overlays. The checked-in
`android/` and `ios/` projects also include the generated platform scaffold,
build settings and icon assets. Do not regenerate them without reviewing changes.

## Records, backups and privacy

Records are stored in app-private SQLite files. There are no advertising,
analytics, geocoding, account or cloud-sync services in this native app. Location
is captured only for a session the user starts. Exports use the operating
system's share/file picker; the destination you choose may upload that copy.
Uninstalling or clearing the app can delete its records. Keep deliberate backups.

Native JSON backups include precise location records and trip history. Treat
them as private files. Import uses bounded validation and merge semantics;
review conflicting records instead of importing the same journey twice under
different IDs. See [migration from the Python app](MIGRATION.md),
[native privacy policy draft](../docs/MOBILE_PRIVACY.md), and the
[native recorder contract](platform/README.md).

This version supports full JSON archives up to 100 MiB and 500,000 captured
records, with additional record-type limits documented in the test report.
Export and import enforce the same bounds. Large GPS histories can reach these
limits; the app then refuses the unsupported full archive instead of presenting
an unrestorable backup as successful. Bulk/streaming archives are not implemented.
PDF/CSV reports remain available but do not replace the full capture history.

## Optional support

The direct-download Android app shows **Buy Me a Coffee** near the top of
**Settings**. It opens [KC's support page](https://buymeacoffee.com/run4ourfun)
in the phone's browser without sending trip information. No features are gated
by payment.

The direct-download APK explicitly enables both
`--dart-define=DISTRIBUTION=direct` and
`--dart-define=MILEAGE_SUPPORT_ENABLED=true`. CI tests the real controller's
external link with those same flags. Store bundles keep the external link hidden
pending the final store-policy review.

The first public 0.1.0 test installer accidentally used the disabled store
configuration. Install 0.1.1 or later to see the button. These early test APKs
use disposable CI debug signing keys, so Android may require removing an older
test build before installing a new one. **Export a full JSON backup from Reports
and save it outside the app before uninstalling**; uninstalling erases local
records. Import that backup after installation. Production signing is separate.

## Release status

The signed Android APK is distributed through
[GitHub Releases](https://github.com/kcmrshll9-ux/Miles-by-KC/releases).
Earlier test evidence and outstanding physical-device checks are described in
[MOBILE_TEST_REPORT.md](../docs/MOBILE_TEST_REPORT.md). Store enrollment,
signing, public privacy/support URLs and any required closed testing remain
release gates; see [MOBILE_RELEASE.md](../docs/MOBILE_RELEASE.md).
