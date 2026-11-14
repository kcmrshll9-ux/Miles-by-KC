# Miles by KC — mobile validation report

Evidence recorded on **November 14, 2026**, against the working tree during the native mobile implementation. This document separates checks actually executed from release acceptance work that still needs a device or a completed build.

## Observed results

| Area | Observed result | What the result establishes |
| --- | --- | --- |
| Flutter mileage domain and SQLite store | **37 tests passed** | Deterministic business rules, transactions, replay protection, backup merging, Python migration fixture behavior, non-destructive startup integrity checks, and bounded export refusal described below |
| Python-to-native exporter | **7 tests passed** | Read-only source handling, stable migration identities, provenance preservation, date conversion, and refusal of unsafe/inconsistent exports |
| Full Python application regression suite | **40 tests passed**, observed by the integration owner in this validation turn | Existing server, reporting, GPS-gap/replay, maintenance, and migration checks passed together. This total includes the seven exporter tests above; it is not an additional 40 independent migration tests. |
| Existing browser mileage core | **14 Node tests passed**, observed by the integration owner in this validation turn | The current web/Python application's client-core regressions remain green. These tests do not execute the native Flutter UI or device location services. |
| Dart analysis of `lib/data` | **No issues found** after formatting and lint fixes | The reviewed domain/store/report sources compile cleanly under the installed analyzer; this is not a platform build result |
| Flutter UI user-flow, production-controller, import-stream, and render/PDF tests | **28 tests passed**, reported by the UI agent after the final rerun | 13 widget user flows, 7 production-controller tests using real SQLite with a fake native spool, 4 bounded import-reader tests, and 4 tests rendering the actual Flutter interface and production PDF. The earlier navigation-helper failure was corrected. This does not exercise real OS dialogs/services. |
| Dart analysis of `lib/main.dart`, `lib/ui`, and `test/ui` | **No issues found**, reported by the UI agent | Targeted Flutter analysis completed after the final UI changes. |
| Android native compilation | **Debug APK and unsigned release AAB built successfully** in run 43595716794 | Native Kotlin/Flutter compilation passed and both artifacts uploaded. Emulator setup then failed because the disposable runner ran out of disk; no Android emulator pass is claimed for that run. The workflow now reclaims unused hosted-runner disk before setup. |
| iOS native compilation and simulator recovery | **Simulator and unsigned device builds passed; both native integration phases passed** in run 43595716794 | An iPhone 17 Pro simulator captured real native-channel fixes, retained them across process termination, required explicit resume and acknowledged records correctly. This does not establish Apple signing, physical road accuracy or screen-lock reliability. |
| Physical Android and iPhone road tests | **Not performed** | Accuracy, lock-screen capture, battery behavior, manufacturer power management, interrupted reception, and full-shift reliability remain release gates |
| Google Play / App Store submission and approval | **Not established by these tests** | Store credentials, signing, declarations, review, and distribution require their own recorded outcomes |

The local toolchain used for the Flutter runs was **Flutter 3.47.9 / Dart 3.13.7**. SQLite tests used `sqflite_common_ffi` against disposable databases. All test records and the migration fixture are synthetic; no personal driving log was used.

### Commands actually executed

From `mobile/`:

```bash
flutter test test/data
MILEAGE_TEST_OUTPUT=test-output flutter test test/ui --reporter expanded
dart analyze lib/data
dart analyze test/data
flutter analyze lib/main.dart lib/ui test/ui
```

From the repository root:

```bash
python -m unittest discover -s tests -p 'test_mobile_export.py' -v
python -m unittest discover -s tests -p 'test_*.py' -v
node --test tests/test_client.cjs
```

The SDK executable was invoked through its installed absolute path in this workspace; the commands above are equivalent when that SDK is on `PATH`. CI should run the complete project suites, not only these targeted commands. Attach the CI run and commit identifier to the eventual release record.

## Executed data coverage

The coverage below is implemented in `mobile/test/data/mileage_domain_test.dart` and `mobile/test/data/mileage_store_test.dart`.

| User concern / failure mode | Executed check and observed behavior |
| --- | --- |
| “Will personal miles inflate my tax report?” | Personal, commute, unclassified, active, unreviewed, incomplete-business, and unresolved-gap records stay out of reviewed business totals. A synthetic 10-mile eligible trip produces a $7.25 June 2026 estimate. |
| “Does entering a manual trip count as verifying it?” | Manual odometer entries start unreviewed. Explicit review requires classification and complete business details. |
| “Will the rate change with the trip date?” | Tests cover 2025, both halves of 2026, the 2022 midyear change, and unsupported years. Unsupported rates remain unknown; a user-selected manual override is separately labeled. |
| “Will travel to another timezone change my old tax date?” | The stored local date survives serialization and reporting. The native stop event's captured UTC offset determines its original local end date. |
| “What if a trip crosses a tax year or rate change?” | Such business trips stay excluded and cannot be marked reviewed until replaced with separately verified date-specific records. No distance split is invented. |
| “Can the app confuse GPS totals with my car odometer?” | Validation rejects GPS records with vehicle-odometer fields. Known manual readings, GPS distance, and unknown imported counters remain different sources. |
| “Can I correct distance without losing the original?” | Corrected total mileage requires evidence/reason. Original readings remain unchanged, and the change is audited. |
| “What if I accidentally delete a trip?” | Soft deletion removes the record from normal lists and totals while retaining evidence and audit. Restore makes the record available again. |
| “Can a retried native upload count twice?” | Replaying an identical stable ID commits no additional distance. Reusing that ID with different capture data is rejected. |
| “Can a late GPS result be assigned to my next shift?” | The exact native session ID owns the record. Unknown-session and pre-trip records are retained as uncounted evidence; they do not change another trip. |
| “Can old points rewind tracking?” | Out-of-order samples remain raw evidence without changing the current distance. |
| “What if GPS has no accuracy value?” | A native fix with missing accuracy is durably recorded as ignored and can be acknowledged; it cannot block the later valid captures. It adds no mileage. |
| “What if coordinates or readings are invalid?” | Nonfinite numbers, invalid latitude, negative/reversed odometers, invalid dates, and inconsistent field types are rejected without corrupting the log. |
| “What if the phone was blind for several minutes?” | Missing head, interior, and tail intervals remain reviewable gaps. Straight-line displacement across the blind interval adds no mileage. |
| “What if the phone reports movement while stationary?” | Identical coordinates with stale speed add no distance. Small genuine segments with no speed value accumulate above the accuracy threshold in a controlled synthetic route. |
| “Does Stop from a notification really stop the correct trip?” | An original-time `stopped` event closes its exact matching trip transactionally. Replaying it is idempotent and cannot stop a later trip. This is a domain test of the event, not an observed Android notification interaction. |
| “Can interruption/resume invent a connecting drive?” | An interruption removes the prior anchor and adds a review interval. Explicit resume uses the same session without bridging missing movement. |
| “Will my log survive reopening?” | Closing and reopening a real SQLite file retains the active trip, raw records, measured total, and dedupe receipts. A repeated capture remains a duplicate after reopen. |
| “Will retrying a damaged log erase it?” | An invalid existing database is rejected before writable open. Two successive open attempts leave the file present and byte-for-byte unchanged. Existing valid databases still reopen, and in-memory test databases still initialize. This regression uses desktop SQLite; it does not inject runtime corruption into Android. |
| “Can a backup replace my newer edits?” | Import merges new IDs. Repeated imports add nothing; conflicting existing trip revisions remain unchanged and are reported. An imported active trip cannot displace the current active session. |
| “Can a malformed backup half-import or erase my log?” | The whole payload is validated before writes. Invalid readings, repeated IDs, missing references, inconsistent gap counts, malformed JSON, and unsupported schema fail without altering current trips. |
| “Could the app export a file it cannot restore?” | Export and import share byte/count limits. Real SQLite fixtures at 500,001 capture rows and 100 MiB + 1 stored bytes are rejected by aggregate checks before JSON row decoding, and their stored evidence is retained. The encoded backup is checked again for JSON overhead before sharing. |
| “Are backup gaps/raw records usable after restore?” | A synthetic GPS trip, its raw records, audit, and open gap round-trip into a separate database. No guessed miles appear. |
| “Can a CSV cell run as a spreadsheet formula?” | Formula-like user text is neutralized, while commas, quotes, multiline notes, and numeric negatives remain correctly encoded. |
| “Can I bring over the Python app's log honestly?” | A fixture produced by the actual Python exporter imports successfully. Every imported trip starts unreviewed; unknown provenance remains labeled, deleted records remain deleted, original rows remain audit evidence, and unknown business mileage needs a verified total. |

The seven exporter tests in `tests/test_mobile_export.py` additionally compare the source database bytes before/after, reject active legacy trips, refuse overwriting the input or existing output, preserve captured dates and fallback timezone behavior, and verify stable IDs and contents across repeated exports.

## Executed UI/controller coverage

The UI agent reported a successful **28/28** run of `test/ui`: 13 user-flow tests, 7 production-controller tests, 4 bounded import-reader tests, and 4 render/PDF tests. The controller tests use the production controller and an actual disposable SQLite store with a fake native spool. They verify commit-before-ack ordering, records arriving during a drain, replay after acknowledgment failure, retention of malformed queued records, original-time notification-stop handling, session preservation when native start fails, and continued manual-ledger access when native status lookup fails.

| Executed widget case | Observed assertion |
| --- | --- |
| Fresh launch | Does not prompt for location or start capture automatically; the store support link is hidden in the tested store configuration |
| Location denial | Keeps the shift stopped and offers permission recovery |
| Start/end actions | Calls the intended actions; stale moving-speed state does not remove the user's ability to end a shift |
| Interrupted session | Requires explicit resume and does not invent a confirmed running state |
| Unknown native status | Shows uncertainty explicitly while keeping End shift available |
| Manual trip error/retry | Rejects reversed readings, preserves entered fields, then saves corrected input |
| Zero-mile correction | Saves a verified zero total with its reason rather than treating zero as an absent value |
| Imported unknown counter | Requires a verified distance and correction reason before business review |
| Delete/Undo | Undo actually restores the deleted record in the controlled flow |
| PDF/CSV sharing | Routes to the correct sharing action; cancellation and errors are not shown as successful saves |
| Backup merge result | Displays added-record counts and preserved conflicts |
| Settings refresh/rate mode | Preserves unsaved form input during capture refresh and explicitly returns from a manual rate to automatic mode |
| Small phone / large text | Navigates all four screens without layout exceptions at the tested size/scaling |

The import-reader tests cover known oversized files before streaming, unknown and underreported sizes while streaming, rejection before excess bytes are buffered, cancellation of the remaining stream, and valid boundary-sized input. The production controller uses this bounded reader before the domain importer. It no longer allocates an arbitrarily large selected file before checking its size.

The render test captures all four screens at 390 logical pixels, an interrupted-tracking state, and Track at 320 pixels with 200% text scaling. It explicitly checks that the complete End shift control is visible and hit-testable without scrolling. The production PDF test uses 16 synthetic trip rows with long places and purpose text, markup characters, imported counters, corrections, exclusions, June/July date-specific rates, and an unknown future rate. It also creates a matching CSV. Additional tests export a valid 100-line purpose across three pages and 150 synthetic annual trips across 39 pages. The UI owner used `pdftotext` to confirm all 100 checkpoint labels and all 150 trip markers occur exactly once. The suspected multiline/page-count defects were not reproduced; the installed PDF implementation handled these cases without report-code changes. These are controlled Flutter renders using bundled Vera fonts in place of the headless test font; they are not screenshots from physical phones.

The generated evidence is in `mobile/test-output/`: six PNGs, `mileage-report-synthetic.pdf`, `mileage-report-multiline-synthetic.pdf`, `mileage-report-annual-synthetic.pdf`, `mileage-report-synthetic.csv`, and `README.txt`. These files contain invented records only. Real OS permission, notification, sharing, process-lifecycle, and background-capture acceptance remains in the pending device checklist below.

## What these tests do not measure

The synthetic GPS route establishes deterministic filter behavior, not real road accuracy. It does not measure GPS multipath, tunnels, urban canyons, car charging interference, device thermal limits, Android vendor battery restrictions, iOS suspension, or loss of reception while Uber is foregrounded.

Desktop SQLite tests do not prove native storage protection or iCloud/Android-backup exclusion. Flutter widget tests use controlled test doubles; they do not exercise real permission dialogs, OS share sheets, notification controls, or native tracking service startup. A green compile proves that a platform build can be produced, not that all of these flows work on a phone.

### SQLite corruption boundary

Existing ledger files now receive a read-only `PRAGMA quick_check` before writable opening. The read-only path in the pinned `sqflite_android` 2.4.6 dependency uses a non-deleting corruption handler; the app stops with a recovery message if this check fails and closes the inspection connection on every path. The native Android spool also has an explicit non-deleting corruption handler.

This startup check does **not** remove the dependency's default handler from later writable operations. Corruption first encountered after the ledger has been opened, or corruption that a quick check cannot detect, may still reach Android's default destructive handler through `sqflite_android`. Do not claim complete corruption recovery or guaranteed preservation under arbitrary runtime damage. Resolving that remaining boundary requires a supported non-deleting writable handler in the dependency and Android fault-injection evidence. Deliberate off-device backups remain necessary.

### Full-backup capacity boundary

The version-1 JSON import/export format is bounded by the shared `maximumBackupBytes` and `maximumBackupEntries` constants:

| Item | Maximum per full backup |
| --- | --- |
| Encoded UTF-8 JSON | 100 MiB (104,857,600 bytes) |
| Trips | 50,000 |
| Raw native capture/event records | 500,000 |
| GPS gap records | 100,000 |
| Audit entries | 200,000 |
| Tracking-state records | 50,000 |

The UI checks selected-file length and enforces the byte cap while streaming. Export first checks SQLite row counts and stored UTF-8 byte totals without loading all JSON rows, then checks the final encoded size. An oversized export produces a clear refusal, creates no shared backup, and leaves the local log untouched. A PDF or CSV remains a report, not a complete restorable backup.

Long-running professional use can reach these bounds because raw GPS evidence is retained. Bulk or segmented streaming archives are **not implemented in this snapshot** and remain a release limitation for large histories. Do not describe this build as supporting unlimited full-history backup, or delete/clear an oversized source log after exporting only a report. A larger archive design and migration/recovery tests are required before relying on this build for such histories.

## User-perspective acceptance checklist

All cases below are **pending until a tester records an actual result**. Record build/commit, device, OS version, permission state, timestamp, Pass/Fail/Blocked, and a screenshot or evidence file for each applicable case. Run Android and iPhone cases independently. Perform setup and review while parked; use a passenger or simulator for observations during movement.

### First launch, navigation, and accessibility

| ID | User action | Required observable result |
| --- | --- | --- |
| UX-01 | Install fresh and open without granting location | App opens without a crash, explains that capture needs permission, and keeps manual trip entry/reports available. No mileage is presented as captured. |
| UX-02 | Visit Track, Trips, Reports, and Settings with an empty log | Every screen has a useful empty state; primary actions fit the screen and produce clear outcomes. No unexplained placeholders, debug labels, or silent failures. |
| UX-03 | Deny precise location or disable device location | The displayed status matches the real permission and location state. Recovery leads to the relevant device settings without falsely showing active capture. |
| UX-04 | Use maximum practical system text scaling, portrait/landscape, and a small phone | Labels, fields, validation messages, navigation, dialogs, and primary actions remain reachable without clipping or horizontal scrolling. |
| UX-05 | Navigate with TalkBack and VoiceOver | Controls have meaningful names, state changes and errors are announced, focus enters/leaves dialogs correctly, and information is understandable without relying only on color. |
| UX-06 | Open a form, change text, then go back | A clear discard/keep-editing choice protects unsaved work. Choosing keep editing retains all entries. |
| UX-07 | Repeatedly tap Save, Start, Stop, Import, and export actions while busy | Buttons reflect pending work, duplicate actions do not create duplicate trips, and a failure allows a clear retry. |

### Live tracking and native lifecycle

| ID | User action | Required observable result |
| --- | --- | --- |
| GPS-01 | Start a shift while parked, approve permission, then obtain a fix | Permission disclosure precedes collection; one trip/session starts. GPS status and recorded distance distinguish starting/acquiring from confirmed tracking. |
| GPS-02 | Start but delay permission/GPS acquisition for more than 30 seconds | The initial unmeasured interval appears for review; it cannot silently become business distance. |
| GPS-03 | Drive a known route with an independent vehicle trip odometer | Save actual distance, recorded distance, route, duration, and GPS diagnostics. Investigate discrepancies; do not invent an accuracy percentage or pass threshold after seeing results. |
| GPS-04 | Keep Uber foregrounded and switch back several times | Native capture continues only when the OS confirms it. Returning to the app shows the correct session, pending sync, latest accuracy, and distance. |
| GPS-05 | Lock the screen during the route, then unlock | Background capture and its OS indicator/notification behave as declared. Any missing interval is visible rather than silently bridged. |
| GPS-06 | Stop from the Android notification, then reopen much later | The trip ended at the notification's actual time. Reopening does not add the intervening parked hours or restart capture. |
| GPS-07 | Stop in the app immediately after a long GPS outage | The missing tail remains a gap even if no new GPS callback arrives. |
| GPS-08 | Temporarily revoke location, disable location services, or simulate a capture/storage error | Native interruption is shown. Raw events and gaps persist. The app never leaves an old “running” status presented as current confirmation. |
| GPS-09 | Swipe away UI, terminate process, reboot, or force-stop as appropriate to each OS | On return, status reflects actual native reality. A surviving native session is reconciled; a stopped session requires explicit resume. No silent fresh shift is created. |
| GPS-10 | Resume after interruption | The same intended session resumes, an unmeasured interval remains reviewable, and no connecting straight-line mileage is counted. |
| GPS-11 | Use low-power mode and a long full-shift test on each target device family | Record battery use, capture continuity, heat, interruptions, and OS/vendor settings. No general “works in background” claim until these results exist. |
| GPS-12 | Simulate duplicate and delayed spool delivery | Each ID is acknowledged only after domain commit; repeated delivery adds no miles and old session events cannot alter a new shift. |

### Trips, review, deletion, and corrections

| ID | User action | Required observable result |
| --- | --- | --- |
| LOG-01 | Add a manual trip with date, actual vehicle odometers, purpose, endpoints, and vehicle | Saved values match the form exactly and the trip initially needs review. The original odometers are visible as vehicle readings. |
| LOG-02 | Enter empty business purpose/endpoints, reversed/negative odometers, or an invalid date | Clear field-level or action-level errors explain what to fix. The previous saved record and entered valid fields are preserved. |
| LOG-03 | Review Uber/business, personal, commute, and unclassified examples | Only completed reviewed business examples enter the business total. Category wording makes commuting and unclassified treatment explicit. |
| LOG-04 | Correct a trip to a different total, including a valid zero-mile correction | A reason is required. Both original evidence and corrected total remain visible; change appears in audit/backup and reports. |
| LOG-05 | Resolve or dismiss a GPS gap | The dialog explains that distance was unmeasured. No estimated-mile Record shortcut exists. Review cannot finish until the gap is handled or the verified total is supplied. |
| LOG-06 | Delete, use Undo, then restore from Deleted trips | The record leaves/rejoins active lists and totals as expected. Neither original evidence nor audit is destroyed. |
| LOG-07 | Filter all/business/personal/review/deleted lists with a large history | Older relevant records remain reachable and filters agree with the displayed totals. No record disappears because only the newest page was filtered. |
| LOG-08 | Review an imported unknown/estimated source | The UI labels the source as unverified. It does not label the counters as dashboard readings or trustworthy GPS. Business review requires a verified total and reason. |

### Reports, sharing, backup, and recovery

| ID | User action | Required observable result |
| --- | --- | --- |
| DATA-01 | Select month, year, and custom date ranges including year/rate boundaries | Included trip dates match the saved local dates. Invalid reversed ranges are blocked and active/unreviewed records remain excluded. |
| DATA-02 | Export a controlled log containing 10 reviewed June 30, 2026 miles and 10 reviewed July 1 miles | Business total is 20 miles and the standard-rate deduction estimate is $14.85. Personal/commute/review examples do not increase it. This figure is a deduction amount, not tax savings. |
| DATA-03 | Open the generated PDF on actual Android/iPhone viewers | Title, fonts, table headings, long notes, evidence labels, rate explanations, page breaks, and totals are readable. No text is clipped. |
| DATA-04 | Open CSV in intended spreadsheet software | Dates, decimals, quotes, commas, multiline purpose text, and formula-like input survive safely. CSV and PDF refer to the same report selection. |
| DATA-05 | Share/export a PDF, CSV, and full JSON backup; cancel each OS share sheet once | System share sheets work; cancellation does not claim a saved destination. Exported files can be found/opened by the chosen receiving app. |
| DATA-06 | Export, reinstall on a separate test device/profile, then import | All supported trips, deleted state, corrections, raw evidence, gaps, and audit restore. Tracking does not silently start merely because a backup contained an active trip. |
| DATA-07 | Import the same backup twice, then an older backup after a local edit | The second import duplicates nothing. Existing edits remain intact and conflicts are visible. |
| DATA-08 | Import malformed JSON, wrong versions, oversized files, inconsistent references, and a backup with a conflicting active trip | No destructive replacement or partial malformed import. Clear feedback identifies failure/conflict and leaves the current log usable. |
| DATA-09 | Simulate low storage or an interrupted SQLite write, then reopen | The native spool retains records until acknowledged. No success appears before commit; recovery reconciles without double counting. |
| DATA-10 | Migrate a synthetic Python log and compare against its untouched source archive | All supported dates, readings, corrections, deleted state, and classification survive conservatively; omissions are reported and imported business totals remain zero until review. |

### Settings, privacy, and distribution

| ID | User action | Required observable result |
| --- | --- | --- |
| SET-01 | Save driver/vehicle, switch automatic/manual rates, and reopen | Valid settings persist; invalid/manual-empty rates are rejected. Existing historical dates and mileage evidence do not change. |
| SET-02 | Read privacy text and inspect actual network/storage behavior | Disclosures match the installed build. Raw location data is not silently uploaded; database protection/backup exclusions match the platform implementation. |
| SET-03 | Open device permissions and open-source licenses | The intended native settings screen and actual licenses appear without navigation errors. |
| SET-04 | Tap Buy Me a Coffee in a distribution that enables it | The destination is exactly `https://buymeacoffee.com/run4ourfun`; it is optional and unlocks no mileage features. |
| SET-05 | Inspect the Google Play build configuration | External support links follow the release policy decision. Hiding a link or producing an AAB does not itself establish Play approval. |
| SET-06 | Upgrade over the prior native build without uninstalling | Existing database, trips, settings, audit, and queued evidence survive. Native session recovery is explicit and the version shown matches the installed artifact. |

## Release decision record

Before marking a build ready for users, replace pending rows with observed outcomes and link the CI run/artifact, device matrix, PDF/CSV samples, route comparisons, battery observations, and remaining issues. A blocked physical test remains blocked; it must not be relabeled as covered by a unit test or successful compilation.
