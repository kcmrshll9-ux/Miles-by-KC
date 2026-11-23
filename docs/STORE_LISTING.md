# Store listing draft — Miles by KC

Prepared for review; not submitted or published. Use screenshots from the actual
signed release candidate with synthetic data. Do not use a mockup as proof that
a feature exists or a background recording test passed.

## Listing text

**Name:** Miles by KC

**Short description:** Record, review and export business mileage and trip records.

**Full description:**

Keep a clear mileage journal for your business driving. Miles by KC helps you
record a shift, review each trip and export organized records from your phone.

Start recording while parked, then finish your shift and review its mileage,
purpose and places. Prefer your vehicle's odometer? Enter a manual trip with the
date and actual start/end readings. Separate business driving from personal,
commuting and unclassified trips.

Your journal includes:

- Native location recording for a shift you explicitly start, with visible
  recording status and interruption warnings.
- Manual odometer entries and corrections with reasons and retained originals.
- Trip classifications, business purposes, places and vehicle details.
- Reviewed business totals and date-range PDF or CSV exports.
- On-device records, deliberate JSON backups and conflict-aware imports.
- Estimated mileage deductions using supported effective-date US rates or your
  own rate, with unknown dates clearly identified.

No account is required. There are no ads or analytics. You control when a shift
starts and what reports you share. Manual trips work without location permission.

GPS can be interrupted by the device, operating system, battery settings or poor
reception. Missing distance is flagged for review instead of guessed. Keep
independent vehicle records and check your trips before relying on them.

Miles by KC is an independent project, not affiliated with Uber or the IRS.
Reports are a mileage journal and estimate; they do not determine tax
eligibility, file a return or guarantee a deduction.

## Submission fields to complete

| Field | Prepared state |
| --- | --- |
| Package/bundle identifier | `com.kcmrshll9.milesbykc` |
| Initial version | `0.1.0+1`, review build; increase build number for each uploaded release |
| Suggested Play category | Auto & Vehicles; verify in the account before saving |
| Public privacy URL | Owner-controlled HTTPS hosting still required |
| Support contact | Owner must supply intended public address |
| Screenshots | Capture reviewed release candidate on Android/iPhone; automated UI captures are review evidence only |
| Feature graphic | Final store artwork required before Play production |
| Location disclosure | Explicit shift-start use; foreground-service notification / iOS location indicator |
| App access | No sign-in required; no special reviewer credentials |
| Ads | No advertising SDK in the reviewed source |
| Payments | No paid features; external support link disabled in store configuration |
| Privacy forms | Reconcile final binary and dependencies against the current policy before attesting |

Do not describe this app as "IRS approved", promise guaranteed tax savings,
claim tracking can never stop, or claim trademark clearance from a name search.

## Reviewer walkthrough

1. Open Track. Manual trips remain available without location permission.
2. Start a shift after reading the disclosure and granting precise location.
3. Switch apps briefly and return. Confirm recording status. End the shift.
4. Open Trips, complete a business purpose and places, verify mileage and review.
5. Open Reports, choose dates, and export a PDF/CSV using the operating-system
   share sheet. Export and reimport a JSON backup to observe duplicate handling.
6. Open Settings to see local storage/privacy information and dependency licenses.

Use simulator locations and synthetic journeys during review. A store reviewer
should not have to drive to discover basic navigation or manual-entry features.
