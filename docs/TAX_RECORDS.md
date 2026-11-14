# Tax record requirements

U.S. federal mileage guidance checked **November 14, 2026**. This document defines
intended behavior and follow-up work; it does not certify every requirement as
implemented, guarantee a deduction, or replace the driver's tax judgment.

## Date-specific business mileage rates

| Trip date | Rate per business mile |
| --- | ---: |
| January 1–December 31, 2025 | $0.70 |
| January 1–June 30, 2026 | $0.725 |
| July 1–December 31, 2026 | $0.76 |

The IRS's [current rate table][rates] lists these periods.
[Announcement 2026-11][amendment] modifies the initial 2026 rate effective July 1.
An older document showing $0.725 for 2026 does not supersede that later amendment.

Implementation requirements:

- Select a rate using the recorded local trip date, not the export date or a
  single rate for an entire year. Preserve that date when replaying offline data.
- Multiply each eligible trip's business miles by its effective rate, retaining
  calculation precision until display/export rounding. Sum those trip estimates.
- If a session crosses a rate boundary, split measured mileage by date where the
  records support it, or flag it for review. Do not manufacture an allocation.
- For an unsupported period, show that the rate needs verification. Do not silently
  substitute the latest known rate. Keep the effective dates and source with rate
  updates.
- Label the result **Estimated mileage deduction**. It is neither a refund nor an
  estimate of the driver's tax savings.

## Trip records

IRS Publication 463 calls for evidence of business mileage, date, destination,
purpose and total annual miles; timely computer records can support the log.
Ordinary commuting is generally personal, with circumstance-dependent exceptions.
[Source: Publication 463, chapters 4 and 5][records]

Recommended app fields and behavior:

| Record | Intended behavior |
| --- | --- |
| Trip identity | Stable identifier, created/modified timestamps and vehicle reference. |
| Date and time | Local trip date plus enough timezone context to reproduce it correctly. |
| Classification | Explicit business, personal or commuting status; do not assume every drive or Uber-online minute is deductible. |
| Purpose | Human-readable business reason, with a useful editable rideshare default. |
| Route | Start/end place descriptions; retain coordinates separately when available. A failed geocoder must not erase the record. |
| Distance | Distinguish measured GPS distance, physical odometer readings and manually entered miles. A phone's accumulated distance is not the vehicle's dashboard odometer. |
| Corrections | Retain the original value, corrected value, reason and change time. Flag gaps until reviewed; never add unmeasured driving automatically. |
| Export | Include trip details, classifications, rate periods, mileage subtotals and the estimated deduction. Make incomplete/review-needed records evident. |

Future vehicle-year records should include the vehicle identity, physical odometer
reading at the beginning and end of the year, total miles, business miles,
commuting miles and other personal miles. Record relevant vehicle acquisition and
business-service information separately. These are recommended additions; do not
describe the current phone distance counter as fulfilling this whole record.

## Expenses and totals

Standard mileage already incorporates fuel and several operating costs. Do not
add gas, repairs or insurance again to a standard-mileage deduction. Business
parking and tolls can be tracked separately. [Source: Publication 463][records]

Keep expense records separate from the mileage estimate, label the calculation
method, and avoid presenting an unsupported combined tax deduction. Make backup,
restore and readable exports available so records can survive phone replacement.

## Verification still required

Exercise the effective-date boundaries above, local-date/year handling, unknown
rates, business/personal separation, duplicate retries, correction history and
export totals. Test backup/restore with realistic historical data. These are
acceptance requirements, not a statement that tests have passed. Native tracking
acceptance is described in [Android release plan](ANDROID_RELEASE.md).

[rates]: https://www.irs.gov/tax-professionals/standard-mileage-rates
[amendment]: https://www.irs.gov/irb/2026-29_irb
[records]: https://www.irs.gov/publications/p463
