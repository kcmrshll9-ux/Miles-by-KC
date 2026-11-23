# Native build evidence

Recorded November 14, 2026. Miles by KC is the renamed Uber Miles project in this
same repository. The first build evidence below used source:
`bd8b9e23363114251ea09cf7ff28ecff3b547336`.

## Completed baseline after the CI fixes

[Native workflow run 43604905039](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43604905039)
and [regression run 43604905046](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43604905046)
both completed successfully at revision
`ff4e5eec789045420d0f86a9f1875854d93217ef`.

- 65 Flutter tests and analysis passed; 46 Python and 14 JavaScript tests passed.
- Android APK/unsigned AAB and iOS simulator/unsigned device builds succeeded.
- Android API 36 native capture passed at 14:44:49 UTC; recovery after an
  explicit force-stop passed at 14:45:28 UTC.
- iPhone 17 Pro simulator capture passed at 14:33:41 UTC and recovery passed
  at 14:34:23 UTC.

The older failures below document the investigation; they are superseded by
that successful run. These are synthetic emulator/simulator results, not
physical-road, battery, system-share-sheet or locked-screen acceptance.

## Completed 0.1.1 verification

The 0.1.1 change fixed the public APK's disabled support configuration and moved
**Buy Me a Coffee** to the top of Settings. At revision
`432263397c990c5c7b96a7fdc6161f406f08e895`,
[native run 43609205279](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43609205279)
and [regression run 43609205277](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43609205277)
both completed successfully.

- Flutter analysis was clean; the default suite passed 70 tests and the
  direct-download configuration passed three additional support-link checks.
- The regression suite passed 46 Python tests and 14 JavaScript tests.
- Android APK/unsigned AAB and iOS simulator/unsigned device builds succeeded.
- Android native capture passed at 15:33:50 UTC and process recovery at
  15:34:38 UTC on November 14, 2026.
- iPhone simulator capture passed at 15:23:02 UTC and recovery at
  15:23:40 UTC on the same date.

These results finish the Android rerun that was still pending when 0.1.1 was
first published. They do not establish validation of subsequent GPS-gap changes
or physical-phone acceptance. Each later installer must identify its own source
revision and verification results.

## First 0.1.2 candidate: Android first-fix timeout

At source `0e8425e3d81d7af1339b5beba4460677ae072de3`,
[native run 43673788243](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43673788243)
passed Flutter analysis, all 83 Flutter tests, three additional direct-build
support checks, Android APK/AAB compilation, both iOS builds, and iPhone simulator
capture/recovery. [Regression run 43673788204](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43673788204)
passed 46 Python and 14 JavaScript tests.

The Android emulator booted and launched the real native-channel capture test.
Initial permissions, precise location, enabled location, notifications, stopped
state, empty spool, explicit Start, and mismatched-session safeguards passed.
At 04:09:42 UTC on November 15, `_waitForFix` timed out without observing a raw
fix for the active session whose timestamp was at or after Start. Its repeated
running-state assertions had continued to pass. Correct Stop, completed-spool
checks and process recovery were **not reached**. The native workflow therefore
failed; compilation success must not be presented as an Android runtime pass.

This test reads the native spool directly and never invokes `MileageStore` or
the Trips UI. Those production changes cannot filter this test's first fix.
The native recorder, bridge, integration fixture and orchestrator were unchanged
from the successful 0.1.1 baseline. The emulator version, API image/profile and
configured resources also matched; a changed hosted-runner revision does not
establish a cause.

The original host script discarded every injection command's response and
recorded its count only after both phases passed. It also treated a zero adb
process exit as success without checking the emulator console response. Neither
the failed nor passing log proves each injection command was accepted. No
provider dump, guest-clock sample or timeout record/status snapshot was retained.
The observed failure remains an **unresolved first-fix delivery timeout**, not a
proven emulator flake or a proven production GPS defect.

The [AOSP adb console client](https://android.googlesource.com/platform/packages/modules/adb/%2B/refs/heads/android15-qpr2-s8-release/client/console.cpp)
prints the console response and then returns zero without interpreting a console
rejection. Checking the response therefore matters independently of the exit code.

The follow-up adds bounded host-injection and timeout diagnostics, retained even
on failure. Android command acceptance is checked separately from provider/app
delivery. The real platform channel, 50-second fresh-fix requirement, original
capture timestamps, both phases and process-death assertions remain required.
A local run of the full Python suite passed **52/52 tests**, including 12 host
orchestration checks. New cases retain failed-capture/recovery evidence, preserve
the original failure when diagnostics also fail, bound history/output, and reject
zero-exit console rejections. The updated integration fixture passed targeted
Flutter analysis. These local checks do not execute the Android recorder.
A later installer must identify its own completed run; this failure is retained
as part of the verification record.

## First completed build run

[Native workflow run 43595716794](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43595716794)
and [application regression run 43595716631](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43595716631)
were inspected after completion.

| Evidence | Result |
| --- | --- |
| 65 Flutter tests, analysis and repository hygiene | Passed |
| 40 Python and 14 JavaScript regressions | Passed |
| Android debug APK | Built and uploaded |
| Android release AAB | Built unsigned and uploaded |
| iOS simulator app | Built and uploaded |
| iOS device release app | Built unsigned and uploaded |
| iPhone 17 Pro simulator native capture phase | Passed at 12:44:42 UTC |
| iPhone simulator process recovery phase | Passed at 12:45:25 UTC |
| Android emulator | Did not launch: SDK installation exhausted the runner disk at 12:49:54 UTC |

The workflow was subsequently updated to free unused preinstalled toolchains and
system images on the disposable Android runner, preserving Java, SDK tools and
NDKs. The later run below reached a booted emulator after that change. The first
run is not described as wholly successful.

## Second Android attempt: infrastructure interruption

[Native workflow run 43602311084](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43602311084),
[Android job 132469929302](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43602311084/job/132469929302),
was inspected after it ended with a failure conclusion. Its log establishes:

| UTC time on November 14 | Observed event |
| --- | --- |
| 13:58:57–13:59:12 | Disk cleanup increased root-filesystem free space from 13 GB to 28 GB. |
| 14:12:44 | The API 36 Google APIs x86_64 Pixel 6 emulator reported two cores and increased guest RAM to 2,560 MB. |
| 14:14:30 | Emulator boot completed. |
| 14:15:28 | The initial app APK installed successfully; location and notification permission grants followed. |
| 14:15:30 | The capture phase invoked `flutter drive`. |
| 14:15:57 | Flutter reported that Gradle `assembleDebug` was running while the emulator was already active. |
| 14:15:57.649 | The hosted runner reported a shutdown signal. No native capture assertion had begun. |

The disk change allowed emulator installation and boot. Android capture and
process-recovery assertions remain **unverified in this attempt**. The available
log contains a runner interruption, without an application exception or a capture
assertion failure. It does not include the host's total RAM or an OOM-killer
record, so memory exhaustion is a hypothesis rather than an established cause.

### Bounded CI change prepared after this interruption

The generated Android project allowed an 8 GiB Gradle heap and 4 GiB metaspace.
The updated [native workflow](../.github/workflows/mobile.yml) sets CI-only
Gradle user-home properties to a 2 GiB heap, 1 GiB metaspace, 256 MiB code cache,
two workers, no parallel project execution, and no persistent Gradle daemon.
Kotlin compilation runs in that Gradle process. The generated application project
and local developer configuration are unchanged. User-home properties take
precedence over project defaults according to the
[Gradle configuration documentation](https://docs.gradle.org/current/userguide/build_environment.html);
the execution setting follows the
[Kotlin Gradle plugin documentation](https://kotlinlang.org/docs/gradle-compilation-and-caches.html#defining-kotlin-compiler-execution-strategy).

The [native smoke orchestrator](../scripts/run_native_smoke.py) now builds two
separate Android x86_64 debug integration APKs **before** starting the emulator.
Each contains its own `capture` or `recover` phase and the same compiled session
token derived from `GITHUB_RUN_ID`. Their manifest and SHA-256 hashes are checked
before device access; an incomplete pair, changed file, or different workflow
session is refused. The public app APK is copied and uploaded before these test
builds overwrite Flutter's standard debug-output path.

The emulator explicitly requests two cores and 2,560 MB of guest RAM. Gradle
processes are stopped before it launches. Each phase uses
`flutter drive --use-application-binary` with `--no-pub` and
`--keep-app-running`, avoiding the integration rebuild beside the emulator.
The existing real location injection, capture assertions, explicit force-stop,
and recovery assertions remain in place. The same debug package is updated with
`adb install -t -r`, preserving its data in the normal update path.

These controls were checked against the pinned Flutter revision
`c197ca5199e9ee5661e865596c9c07294dfab51c`:
[drive command](https://github.com/flutter/flutter/blob/c197ca5199e9ee5661e865596c9c07294dfab51c/packages/flutter_tools/lib/src/commands/drive.dart),
[driver service](https://github.com/flutter/flutter/blob/c197ca5199e9ee5661e865596c9c07294dfab51c/packages/flutter_tools/lib/src/drive/drive_service.dart),
and [Android launcher](https://github.com/flutter/flutter/blob/c197ca5199e9ee5661e865596c9c07294dfab51c/packages/flutter_tools/lib/src/android/android_device.dart).
Flutter can retry a failed APK update by uninstalling; the recovery test still
requires the original persisted native state and cannot treat an emptied store
as successful recovery.

**Local verification of this change:** six host-orchestration tests passed with
mocked build/driver processes. They check the two compiled phase/session commands,
artifact validation, incomplete-build refusal, force-stop ordering, preservation
flags, unchanged iOS phase selection, and refusal to write success evidence when
no locations were injected. Python syntax, workflow YAML, shell syntax, resource
settings, and build-before-emulator ordering were checked. The complete local
Python regression command also passed **46/46 tests**, including the six new
orchestration checks (`python -m unittest discover -s tests -p 'test_*.py' -v`).
Those local checks did not run an emulator or compile a real APK. The subsequent
successful workflow recorded above verified the resource settings and both
actual Android native phases.

## Retained review artifacts

- [Android test APK ZIP](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43595716794/artifacts/14115181043)
- [Android unsigned AAB ZIP](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43595716794/artifacts/14114752096)
- [iOS simulator and unsigned device app ZIPs](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43595716794/artifacts/14115155006)
- [iPhone native test evidence](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43595716794/artifacts/14115080698)
- [Flutter screenshots, reports and coverage](https://github.com/kcmrshll9-ux/Miles-by-KC/actions/runs/43595716794/artifacts/14114680714)

These artifacts require repository access and expire November 28, 2026. The APK
is a debug-signed test app named **Miles by KC Test**, with a separate `.dev`
package ID. The AAB is unsigned. The device iOS app is unsigned and cannot be
installed on a normal iPhone without the owner's signing setup. The simulator
app requires Xcode's simulator. None is a published store release.

## Remaining evidence

Physical Android/iPhone road, screen-lock, notification-stop, native permission
dialogs, OS sharing and battery restrictions remain untested. Signing,
enrollment, final privacy disclosures and store review are separate gates.
See [MOBILE_TEST_REPORT.md](MOBILE_TEST_REPORT.md) and
[MOBILE_RELEASE.md](MOBILE_RELEASE.md) for exact limits and owner inputs.
