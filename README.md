<p align="center">
  <img src="mobile/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="64" height="64" alt="">
</p>

<h1 align="center">Miles by KC</h1>

<p align="center">A mileage journal for rideshare and independent drivers.<br>
Record your shifts with GPS and turn reviewed trips into PDF or CSV mileage reports.</p>

<p align="center">
  <strong><a href="https://github.com/kcmrshll9-ux/Miles-by-KC/releases/download/v0.1.6/Miles-by-KC-0.1.6-Android.apk">Download for Android</a></strong>
  &nbsp;·&nbsp; <a href="https://github.com/kcmrshll9-ux/Miles-by-KC/releases/tag/v0.1.6">Release notes &amp; checksum</a>
  &nbsp;·&nbsp; <a href="#record-your-first-shift">How to use it</a>
</p>

<p align="center">
  <a href="docs/images/track.png"><img src="docs/images/track.png" width="220" alt="Track screen ready to record, with the Start shift button and current GPS status"></a>
  <a href="docs/images/signal-map.png"><img src="docs/images/signal-map.png" width="220" alt="One street map with pin A at the last reliable GPS fix and pin B where the signal returned"></a>
  <a href="docs/images/reports.png"><img src="docs/images/reports.png" width="220" alt="Reports screen showing a sample date range and reviewed business mileage"></a>
</p>

<p align="center"><em>Track, GPS signal map, and Reports, captured on Android with sample trips.</em><br>
  <a href="docs/images/trips.png">View the trip log</a> &nbsp;·&nbsp; <a href="docs/images/settings.png">View driver and vehicle settings</a>
</p>

## Install on Android

Open the **Download for Android** link on a phone running **Android 8.0 or newer**. Open the downloaded APK and follow Android’s installation prompt. Version 0.1.6 is a signed release distributed through GitHub.

Already using **Miles by KC Test**? The release installs alongside the test app. End your shift in the test app, open **Reports → Export full backup**, and save the JSON file outside the app. In the release, open **Reports → Import a backup → Choose backup**. Check that your trips appear before removing the test app.

## Record your first shift

1. **Start while parked.** In **Track**, tap **Start shift → Allow tracking**. Grant precise location and allow the tracking notification if Android asks. The notification shows that recording is active while you use another app.
2. **End and review the drive.** Tap **End shift**, then **Review or edit** on the trip. Choose a category, enter where you drove and why, check **I verified this trip**, and tap **Save review**. Reviewed business trips count toward your business mileage.
3. **Export your records.** In **Reports**, choose a **Period** and tap **Share PDF report** for a readable summary or **Share CSV spreadsheet** to work with the entries in a spreadsheet. To move the journal to another phone, use **Export full backup**.

If you have the vehicle’s starting and ending odometer readings for a drive, you can also enter it from **Trips → Add an odometer trip**.

### When GPS drops out

Recording resumes automatically when the phone gets a reliable fix again. On the affected trip, tap **GPS signal map**. **A** marks the last reliable fix before the dropout. **B** marks the first one after recovery. Use the times beneath the map to identify the interval. A recovered signal loss needs no repair. GPS mileage includes only the distance the phone measured.

## Where your records go

Trips and recorded locations are stored on the phone. Opening the street map requests tiles for the area in view from OpenStreetMap. You choose where to send exports and backups through the phone’s share sheet. [Phone app privacy details](docs/MOBILE_PRIVACY.md) · [OpenStreetMap contributors](https://www.openstreetmap.org/copyright)

## Development and contributions

The [Flutter phone app guide](mobile/README.md) covers Android and iOS source, build requirements, and tests. The [Python browser guide](docs/BROWSER_GUIDE.md) covers the separate local-server edition, including setup, upgrades, and database backups.

To contribute, fork the repository and open a pull request against `main`. Contributor changes require KC’s approval and passing checks. [Source ownership](COPYRIGHT.md) · [Security policy](SECURITY.md) · [Support development](https://buymeacoffee.com/run4ourfun)
