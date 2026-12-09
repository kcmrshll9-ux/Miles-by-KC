# Native release requirements and current limits

Last reviewed December 9, 2026. This repository contains Android/iPhone source,
test coverage, build automation and review documentation. A source commit is
not itself a tested, signed or published store release.

## GitHub protection

The original source has a copyright/all-rights-reserved
notice, CODEOWNERS, a security policy, a dependency-update configuration, pinned
workflow actions, read-only workflow permissions and a narrow repository hygiene
check for credentials and personal data. Build outputs and signing credentials
are ignored by Git.

The GitHub API now reports the [Protect main ruleset](https://github.com/kcmrshll9-ux/Miles-by-KC/rules/27266958)
as **active**, and the default `main` branch reports `protected: true`. This
observation supersedes the earlier pending owner-verification note. The ruleset
requires pull requests, conversation resolution, up-to-date branches, and all
four checks: `regression`, `Native data and user flows`, `Android APK and unsigned
AAB`, and `iPhone simulator and unsigned device build`. It blocks branch deletion
and force pushes. Contributor changes require approval from the code owner
listed in `.github/CODEOWNERS`.

Keep signing secrets in protected GitHub environments; do not store them in
source, issues, chat, build logs or release artifacts. A private repository is
access control, not DRM. Obfuscation raises effort but cannot prevent all reverse
engineering. No claim of a complete security audit or trademark clearance is made.

## Build artifacts

The **Native phone builds** workflow creates:

- Android test APK: debug signed, separate `.dev` app identifier.
- Android direct-download release APK: compiled in release mode for offline
  signing. Only the signed, verified APK is attached to a GitHub Release.
- Android release AAB: unsigned until the owner's upload-signing secrets exist.
- iOS simulator app: usable in an appropriate Xcode simulator.
- iOS device app: unsigned, not an installable App Store/TestFlight IPA.
- Native test evidence.

Download artifacts from the successful run for the exact commit being reviewed.
Do not redistribute an unsigned bundle or debug build as a public production
release. Archive the release commit, signed artifacts, version/build numbers,
checksums and matching symbols together after signing.

For Android upload signing, the Gradle configuration accepts these environment
variables: `ANDROID_UPLOAD_KEYSTORE` (absolute path),
`ANDROID_UPLOAD_STORE_PASSWORD`, `ANDROID_UPLOAD_KEY_ALIAS`, and
`ANDROID_UPLOAD_KEY_PASSWORD`. It deliberately has no debug-key release fallback.
Use an owner-controlled upload key with Play App Signing; keep a private backup
and recovery procedure. No production signing key has been generated here.

For Apple distribution, enroll the intended owner, register the bundle ID, choose
the signing team and use an appropriate distribution certificate/provisioning
profile or Xcode-managed signing. Verify the final archive and aggregated
privacy manifest in Xcode before export. No Apple team or signing identity has
been assumed.

## Google Play submission sequence

Observed account state: opening Play Console for the currently signed-in account
showed **Creating a developer account** at `https://play.google.com/console/signup`.
No account type was selected and no enrollment fee or agreement was submitted.

1. Complete developer enrollment, identity/device verification and any account
   requirements. Google lists a US$25 one-time registration fee; account type
   affects subsequent steps.
2. Reserve/create the app under the intended owner, confirm package identifier,
   Play App Signing and a unique increasing version code.
3. Publish the final privacy policy at a publicly accessible HTTPS URL and set
   the intended public support contact. A private GitHub file is insufficient.
4. Complete the store listing, actual-device screenshots, feature graphic,
   content rating, target audience, app access, Data safety and foreground-service
   declarations against the exact final binary. Location is used only for an
   explicitly started shift; do not declare capabilities absent from the build.
5. Upload a signed AAB targeting API 36 or later. Start internal testing and run
   the physical acceptance tests in [MOBILE_TEST_REPORT.md](MOBILE_TEST_REPORT.md).
6. If the personal developer account was created after November 13, 2023,
   complete Google's required closed test: at least 12 opted-in testers
   continuously for at least 14 days, then apply for production access.
7. Resolve pre-launch findings and tester feedback. Review the concrete release
   and listing before submitting for production review. Approval timing and
   outcome are controlled by Google.

The source is not a substitute for the required real testing period. Do not
invent testers, activity, device results or feedback to satisfy the form.

## iPhone distribution

Apple Developer Program enrollment is normally US$99/year, with regional pricing
and eligibility exceptions. A simulator build does not require pretending a
distribution identity exists. For normal tester distribution, sign an archive
for the owner's team and upload through App Store Connect/TestFlight. Complete
privacy, export-compliance, content and support fields accurately. TestFlight and
App Store acceptance are separate from successful local compilation.

## Evidence and owner inputs still needed

Use the test report to distinguish observed passes from unrun tests. Physical
GPS, screen-lock, notification-stop, process termination, storage pressure,
battery-restriction, file-sharing and accessibility checks remain release gates
until actual-device results are recorded. Confirm user experience on the owner's
Android model and an iPhone; location record reliability is the product's core.

Owner-dependent inputs: Play Console account, Android upload signing,
public support/privacy hosting, any required testers,
and Apple enrollment/signing if iPhone distribution is wanted. These should be
entered only into the relevant service's secure UI, never pasted into chat.

## Primary references

- [Play enrollment and registration fee](https://support.google.com/googleplay/android-developer/answer/6112435)
- [Play testing requirements for personal accounts](https://support.google.com/googleplay/android-developer/answer/14151465)
- [Play target API requirements](https://support.google.com/googleplay/android-developer/answer/11926878)
- [Google Play user-data policy](https://support.google.com/googleplay/android-developer/answer/10144311)
- [Android foreground location services](https://developer.android.com/develop/background-work/services/fgs/service-types#location)
- [Apple Developer enrollment](https://developer.apple.com/help/account/membership/program-enrollment)
- [Apple location authorization](https://developer.apple.com/documentation/corelocation/requesting-authorization-to-use-location-services)
- [Apple required-reason privacy APIs](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
- [GitHub source licensing](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository)
