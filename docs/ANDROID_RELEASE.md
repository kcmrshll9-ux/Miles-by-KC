# Android release plan

> Historical Python/PWA assessment. Native Android and iPhone implementation is
> now in [`mobile/`](../mobile/README.md). For current build evidence, release
> gates and owner-dependent store steps, use [MOBILE_RELEASE.md](MOBILE_RELEASE.md)
> and [MOBILE_TEST_REPORT.md](MOBILE_TEST_REPORT.md). The original assessment below
> records why a native recorder was needed; its "today" statements describe the
> earlier browser version.

Reviewed against official documentation on **November 14, 2026**. This is a
release plan, not a claim that the items below are implemented or verified.

## What runs today

Miles by KC is a browser/PWA client backed by a Python server. Running that server
through Hermes or another environment on a phone does not make the project a
native Android application. This repository does not currently provide a native
APK or Android App Bundle (AAB).

Browser GPS can stop when Android freezes the page, the screen locks, or the
driver switches applications. Installing the PWA, requesting a screen wake lock,
or wrapping the page in a WebView does not establish reliable background tracking.
The app must expose missing measurements for review rather than presenting
unobserved driving as measured distance.

## Recommended native implementation

Use **Kotlin and Jetpack Compose** for the phone interface, **Room** for local trip
and location records, and a **user-started location foreground service** for an
active shift. These are architecture recommendations, not work completed in this
repository.

Start the service from a visible screen after the driver taps Start shift and
grants location access. Show a persistent tracking notification with an action to
stop the shift. Persist accepted fixes and session state as they arrive. Keep
tracking independent of the screen lifecycle, and make interruption/recovery
visible instead of silently assuming a continuous route.

Android permits an already-running location foreground service to retain
foreground location access while the screen is hidden. Background service starts
have additional restrictions. Request only the permissions the chosen behavior
needs; do not add always-on background access just to continue a user-started
session. Declare the applicable foreground service permissions and `location`
service type. See [Android location permissions][location] and
[foreground service requirements][fgs].

## Prioritized release checklist

### P0 — Tracking and record integrity

- Implement and test the native recording lifecycle before advertising reliable
  tracking while Uber is open or the phone is locked.
- Keep original measurements, manual corrections and review states distinguishable.
  Use stable identifiers so retries do not duplicate mileage.
- Test database migration, recovery, backup and restore. Offer readable tax-year
  exports and make deletion intentional.
- Apply rates by the trip date; use the requirements in [Tax records](TAX_RECORDS.md).
- Show location permission, GPS quality and last-fix status clearly. Never display
  a healthy recording state when access has stopped.

### P1 — Android packaging and Play submission

- Produce a signed AAB, protect signing credentials and maintain an upgrade path.
  Google Play requires AAB publishing for new apps. [Source][bundle]
- Target **Android 16 / API 36 or higher** for a new phone app under the requirement
  effective August 31, 2026. Recheck the policy at submission. [Source][target]
- Complete Play Console's foreground service declaration. If the implementation
  requests background location or otherwise has equivalent background behavior,
  complete the applicable location review, explanation and demonstration.
  [Foreground service declaration][declaration]; [background location policy][background]
- Provide an accurate privacy policy in the app and at a public, accessible,
  non-PDF URL. Document location, reverse-geocoding/network requests, storage,
  exports, retention, deletion and a privacy contact. Audit dependencies and
  complete Data safety based on actual behavior; local storage alone does not
  establish that no data leaves the device. [User Data][privacy]; [Data safety][data]
- Use the selected public name **Miles by KC** and subtitle **Business mileage &
  trip records** consistently in the store listing, screenshots and privacy
  policy. The app interface, installation label and exports use this name.
  Conduct a comprehensive name-clearance search before public release and review
  the icon and listing for implied third-party affiliation. The owner's name
  selection and a preliminary web search do not establish trademark clearance.
  [Impersonation policy][branding]; [USPTO search guidance][clearance]
- For a personal developer account created after November 13, 2023, check the
  required closed test: at least 12 testers opted in continuously for 14 days
  before applying for production access. [Testing requirements][testing]

### P2 — Optional support button

The intended creator page is **<https://buymeacoffee.com/run4ourfun>**. Put a
clearly optional Buy Me a Coffee action in Settings/About. It should open the
system browser and offer no app features, badges or other digital rewards in
exchange. Keep its URL and visibility configurable for each distribution build.

The Play payments FAQ's direct-tip exception requires all of a contribution to go
to the creator and no digital benefits. Buy Me a Coffee documents a 5% platform
fee. Do not assume this specific payment flow qualifies for the exception or that
opening an external browser settles the question. Resolve the applicable Play
policy/program before enabling it in a Play release. This does not prevent the
requested optional link in the current directly distributed project.
[Play payments FAQ][payments]; [Buy Me a Coffee fees][coffee]

## Real-device acceptance matrix

These are **required future acceptance checks**, not reported passing tests. Use
known routes and physical odometer readings; record device model, Android version,
conditions and observed results. A passing browser demonstration cannot substitute
for these native device checks.

| Scenario | Expected evidence |
| --- | --- |
| Uber in the foreground for a complete drive | Recording continues, the notification remains accurate, and the route/distance can be reconciled with the drive. |
| Screen locked and later unlocked | Accepted fixes persist; the UI restores the same session without duplicate points or missing-distance claims. |
| Precise location denied or only approximate access granted | Clear explanation of the limitation; manual records remain available; no false precise-tracking status. |
| Location permission revoked or device location disabled mid-shift | Recording failure is surfaced; measured mileage is retained; restoration does not count an invented segment. |
| Battery saver and device-specific power restrictions | Actual interruption behavior is documented and visible; no claim of uninterrupted tracking without evidence. |
| No cellular service or internet | Available GPS measurements remain local; unavailable geocoding does not block logging; later sync/retry does not duplicate records. |
| Process killed, force-stop, crash and device restart | Previously saved records survive; recovery is explicit and truthful; never assume force-stop or reboot can restart tracking automatically. |
| Repeated start/stop taps and replayed location batches | One intended session and one copy of each accepted measurement. |
| Midnight, timezone change and year boundary | Local trip dates remain correct in the UI, database and export; rate-period boundaries require an explicit split or review. |
| June 30/July 1, 2026 and an unknown future rate period | Correct effective-date rates; unknown rates remain visibly unresolved rather than reusing an old value. |
| Export, edit, backup, restore and app upgrade | Totals reconcile; provenance/corrections survive; restored records do not double-count. |

[location]: https://developer.android.com/develop/sensors-and-location/location/permissions
[fgs]: https://developer.android.com/develop/background-work/services/fgs/service-types#location
[bundle]: https://developer.android.com/guide/app-bundle
[target]: https://support.google.com/googleplay/android-developer/answer/11926878?hl=en
[declaration]: https://support.google.com/googleplay/android-developer/answer/13392821?hl=en
[background]: https://support.google.com/googleplay/android-developer/answer/9799150?hl=en
[privacy]: https://support.google.com/googleplay/android-developer/answer/10144311
[data]: https://support.google.com/googleplay/android-developer/answer/10787469?hl=en
[branding]: https://support.google.com/googleplay/android-developer/answer/9888374?hl=en
[clearance]: https://www.uspto.gov/trademarks/search/federal-trademark-searching
[testing]: https://support.google.com/googleplay/android-developer/answer/14151465
[payments]: https://support.google.com/googleplay/android-developer/answer/10281818?hl=en
[coffee]: https://help.buymeacoffee.com/en/articles/8105744-how-to-calculate-charges-on-your-payment
