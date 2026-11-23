# Phone functionality and UX review

Reviewed November 14, 2026. Original source snapshot:
`2c88a190ebc24bb4145d1b731745ec2bb5f25802`.

## Assessment

The original project is a useful personal prototype: local SQLite storage,
browser location capture, manual trips and PDF reports already exist. Its largest
product gap is reliable recording while a driver uses Uber or locks the phone.
Its largest recordkeeping risks were automatic business classification and
incomplete/estimated distances being treated too confidently.

This change improves the existing Python/PWA implementation. It does not provide
an Android application bundle, replace Hermes, install anything on the owner's
phone or certify mileage accuracy. The device recording lifecycle is the next
development milestone.

## Findings and changes

| Priority | Original finding | Implemented response |
| --- | --- | --- |
| Critical before Android release | Browser GPS can be suspended while Uber is foregrounded or the phone is locked. The server cannot measure a route it never receives. | Clear foreground-tracking disclosure and separate GPS/server/queue health. Added explicit missing-fix review at the beginning, middle and end of a shift. Native service remains future work. |
| High | Auto detection assigned `Uber` to a drive, and almost every non-Personal label contributed to business totals. Driving alone does not establish business use. | New detected trips are Unclassified; new-install auto detection is off. Only completed, reviewed Uber/Business records with required details contribute. Personal, Commute and Unclassified remain separate. |
| High | The client stamped cached positions with send time. Parallel queue drains could overwrite newly queued fixes, and old entries were silently dropped. | Original capture timestamps, durable per-fix records, stable retry IDs, one drain at a time, no silent age/capacity truncation, and visible recovery messages. Recording is coordinated between tabs through a browser Web Lock. |
| High | Long blind intervals could contribute straight-line distance; a speed estimate could be recorded repeatedly as extra business mileage. | Long interruptions create review intervals. Blind distance and speed-times-duration estimates do not enter mileage. Verify a trip's total with supporting evidence rather than adding an overlapping guessed trip. |
| High | A GPS report's trip date depended on the export timezone, and unsupported years inherited a fallback rate. | Captured local dates are preserved; DST-aware date handling and rate boundaries are tested. Unknown years have no assumed estimate. Trips crossing a tax year/rate change are excluded pending verified dated records. |
| High | `backfill.py --apply` rewrote every trip from GPS history, including manual vehicle odometer entries. | Both maintenance tools are read-only diagnostics. The unsafe bulk rewrite is disabled; trip corrections preserve original readings and an audit trail. |
| High | The server bound every network interface without authentication. Export automatically reverse-geocoded coordinates despite a local-only README claim. | Loopback-only binding, Host/Origin/request guards, truthful privacy notice, and reverse geocoding off unless enabled. This remains a local personal server, not a hosted multiuser service. |
| Medium | Notes could disappear during polling; labels rotated through ambiguous chips; failures were often swallowed; controls and forms were cramped. | Four phone screens, large controls, explicit classification, preserved in-progress edits, labels, inline errors, manual odometer validation and clear save/review feedback. |
| Medium | Reports mixed phone counters and vehicle odometers, accepted unsafe markup, and offered no CSV or consistent backup. | Measurement provenance, correction reasons and review states in PDF/CSV; escaped PDF text, spreadsheet-formula protection, embedded readable fonts and SQLite online backups. |
| Medium | Tax-rate override was easy to set but difficult to undo, and historical trip edits had no audit. | Automatic/manual rate selection, reset to official dated rates, manual date correction, correction history and recoverable deletion with Undo last deletion. |
| Medium | Phone startup depended on a hard-coded interpreter path, and the service worker could cache more than its public shell. | Portable startup with configuration, explicit health identity, versioned static-only cache and an integration check that every cached asset exists. |
| Requested | No creator support action. | Settings button and GitHub funding link use `https://buymeacoffee.com/run4ourfun`, verified in the owner's SunRise funding configuration. No third-party widget or payment reward. Visibility can be disabled for a later Play build. |
| Requested | The original public name could suggest affiliation with Uber. | The owner selected **Miles by KC**, with **Business mileage & trip records** as the subtitle. Updated public app/install labels, report titles, download filenames, privacy notice and documentation. Existing data and recorder identifiers remain compatible. Final branding still needs a comprehensive clearance review before public release. |

## Migration and operation

Existing databases receive additive schema changes. Original distances remain;
legacy trips need review because the old schema cannot establish measurement
provenance. Older estimated trips retain that provenance and require a verified
correction. Business totals may decrease until the owner reviews the records.
Back up before starting the new version.

The app still depends on a running local Python server. Installing the home-screen
PWA does not install its backend. Browser-pending captures are separate from a
server database backup. Export and back up after pending captures have synced.

## Verification performed

- **33 Python tests passed:** loopback HTTP behavior, migrations, manual readings,
  duplicate and stale GPS handling, missing head/interior/tail intervals,
  classification, tax boundaries, timezone/DST, corrections, audit/soft deletion,
  CSV/PDF handling, backup integrity, request guards, static-shell availability
  and read-only maintenance tools.
- **14 Node tests passed:** original capture time, queue arrival/drain races,
  concurrent flushes, retry identity, rejected fixes, storage failure, legacy
  queue migration, local dates, report ranges and mileage correction edge cases.
- JavaScript syntax, manifest parsing, shell syntax, static handler targets and
  whitespace checks passed.
- Portable startup was exercised with a temporary database and custom port; a
  second invocation detected the existing server correctly.
- A synthetic 12-trip PDF reconciled to **50 business miles and a $38 estimate**.
  The rendered PDF was inspected, with embedded fonts and an adjusted date column
  to keep complete dates readable. A long-note regression verifies page splitting.
- A second review independently reproduced timezone, rate-boundary, GPS-gap and
  zero-correction issues before verifying their fixes.
- After the name change, all 33 Python and 14 Node checks passed again. A new
  synthetic report retained 12.50 reviewed business miles, its PDF title and
  metadata used Miles by KC, and PDF/CSV/backup downloads used the new name.
  The rendered PDF was inspected; the server health identity remained compatible.

### Verification limits

The workspace browser could not access the local server, and its URL policy
blocked a local-file layout preview. **Interactive visual testing of the phone
interface was not completed.** CSS and markup checks are not equivalent to a
rendered mobile UI test.

No physical-phone road test, GPS accuracy calibration, locked-screen run,
Android power-management test, Hermes Downloads handoff or Play submission was
performed. Synthetic records were used throughout; the owner's mileage database
was not imported or modified.

## Recommended next work

1. **Native recording first:** user-started Android location foreground service,
   persistent notification with Stop, independent database writes, and measured
   real-device tests while Uber is foregrounded and the screen is locked.
2. **Vehicle-year records:** actual beginning/end odometer readings, total annual
   vehicle miles, business/commute/personal totals and multiple vehicles.
3. **Driver workflow:** pause/resume for personal detours, easier trip splitting,
   guided missing-mileage reconciliation and an on-device route comparison test.
4. **Record ownership:** guided restore, full deleted-record management, retention
   controls and permanent erasure with clear treatment of prior exports.
5. **Expenses:** tolls, parking and receipt attachments, kept separate from the
   standard-mileage estimate to avoid double-counting operating costs.
6. **Public release:** Android packaging/signing, public privacy contact and policy,
   Data safety, permission/foreground service declarations, testing eligibility,
   support-payment policy review, branding and an intentional software license.

See [Android release plan](ANDROID_RELEASE.md),
[Tax record requirements](TAX_RECORDS.md) and [Data handling](PRIVACY.md)
for the relevant official sources and acceptance criteria.
