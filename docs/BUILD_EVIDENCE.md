# Native build evidence

Recorded November 14, 2026. Build source:
`bd8b9e23363114251ea09cf7ff28ecff3b547336`.

[Native workflow run 43595716794](https://github.com/kcmrshll9-ux/uber-miles/actions/runs/43595716794)
and [application regression run 43595716631](https://github.com/kcmrshll9-ux/uber-miles/actions/runs/43595716631)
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
NDKs. A new run must verify that infrastructure change and execute the Android
native tests. The first run is not described as wholly successful.

## Retained review artifacts

- [Android test APK ZIP](https://github.com/kcmrshll9-ux/uber-miles/actions/runs/43595716794/artifacts/14115181043)
- [Android unsigned AAB ZIP](https://github.com/kcmrshll9-ux/uber-miles/actions/runs/43595716794/artifacts/14114752096)
- [iOS simulator and unsigned device app ZIPs](https://github.com/kcmrshll9-ux/uber-miles/actions/runs/43595716794/artifacts/14115155006)
- [iPhone native test evidence](https://github.com/kcmrshll9-ux/uber-miles/actions/runs/43595716794/artifacts/14115080698)
- [Flutter screenshots, reports and coverage](https://github.com/kcmrshll9-ux/uber-miles/actions/runs/43595716794/artifacts/14114680714)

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
