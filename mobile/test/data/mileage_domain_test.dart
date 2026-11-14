import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/data/mileage_reports.dart';

Trip sampleTrip({
  String id = 'trip-a',
  String date = '2026-06-30',
  TripCategory category = TripCategory.uber,
  bool reviewed = true,
  String purpose = 'Rideshare passengers',
  String startPlace = 'Visalia',
  String endPlace = 'Tulare',
  double start = 100,
  double end = 110,
  double? correctedMiles,
  String correctionReason = '',
  int gaps = 0,
}) {
  final day = parseDateKey(date), at = DateTime.utc(2026, 11, 14);
  return Trip(
    id: id,
    startedAt: day,
    endedAt: day,
    date: date,
    endDate: date,
    category: category,
    source: TripSource.manual,
    createdAt: at,
    updatedAt: at,
    purpose: purpose,
    startPlace: startPlace,
    endPlace: endPlace,
    odometerStart: start,
    odometerEnd: end,
    reviewed: reviewed,
    correctedMiles: correctedMiles,
    correctionReason: correctionReason,
    unresolvedGapCount: gaps,
  );
}

void main() {
  test(
    'IRS rates change on the actual date and unknown years stay unknown',
    () {
      expect(standardMileageRate(DateTime(2025, 12, 31)), .70);
      expect(standardMileageRate(DateTime(2026, 6, 30)), .725);
      expect(standardMileageRate(DateTime(2026, 7, 1)), .76);
      expect(standardMileageRate(DateTime(2022, 6, 30)), .585);
      expect(standardMileageRate(DateTime(2022, 7, 1)), .625);
      expect(standardMileageRate(DateTime(2027, 1, 1)), isNull);
      expect(standardMileageRate(DateTime(2020, 12, 31)), isNull);
    },
  );

  test('only complete reviewed business records enter tax totals', () {
    final trips = [
      sampleTrip(),
      sampleTrip(id: 'personal', category: TripCategory.personal),
      sampleTrip(id: 'commute', category: TripCategory.commute),
      sampleTrip(id: 'unknown', category: TripCategory.unclassified),
      sampleTrip(id: 'unreviewed', reviewed: false),
      sampleTrip(id: 'no-purpose', purpose: ''),
      sampleTrip(id: 'gap', gaps: 1),
    ];
    final summary = buildMileageSummary(
      trips,
      from: DateTime(2026),
      to: DateTime(2026, 12, 31),
    );
    expect(summary.reviewedBusinessMiles, 10);
    expect(summary.estimatedDeduction, 7.25);
    expect(summary.reviewCount, 4);
  });

  test(
    'local recorded date survives serialization and viewing timezone changes',
    () {
      final trip = sampleTrip(date: '2026-07-01');
      final restored = Trip.fromJson(
        jsonDecode(jsonEncode(trip.toJson())) as Map<String, dynamic>,
      );
      final report = buildMileageSummary(
        [restored],
        from: DateTime(2026, 7, 1),
        to: DateTime(2026, 7, 1),
      );
      expect(restored.date, '2026-07-01');
      expect(report.rows.single.rate, .76);
      expect(report.estimatedDeduction, 7.60);
    },
  );

  test(
    'correction preserves original odometer values and requires evidence',
    () {
      final original = sampleTrip();
      final corrected = original.withValues({
        'correctedMiles': 12.0,
        'correctionReason': 'Verified vehicle log',
      });
      expect(corrected.miles, 12);
      expect(corrected.measuredMiles, 10);
      expect(corrected.odometerStart, 100);
      expect(corrected.odometerEnd, 110);
      expect(
        () => original.withValues({'correctedMiles': 12.0}),
        throwsA(isA<MileageException>()),
      );
    },
  );

  test(
    'malformed/nonfinite readings and normalized invalid dates are rejected',
    () {
      final original = sampleTrip();
      for (final change in <Map<String, Object?>>[
        {'odometerStart': -1},
        {'odometerEnd': 99},
        {'gpsMeters': double.nan},
        {'correctedMiles': double.infinity},
        {'date': '2026-02-31'},
        {'startedAt': '2026-02-31T12:00:00Z'},
        {'unresolvedGapCount': 1.5},
      ]) {
        expect(
          () => original.withValues(change),
          throwsA(isA<MileageException>()),
        );
      }
    },
  );

  test('GPS counters cannot be relabeled as vehicle odometers', () {
    expect(
      () => sampleTrip().withValues({'source': 'gps'}),
      throwsA(isA<MileageException>()),
    );
  });

  test(
    'tax year or effective-rate boundary remains excluded until verified split',
    () {
      final trip = Trip(
        id: 'overnight',
        startedAt: DateTime.utc(2026, 7, 1, 6, 30),
        endedAt: DateTime.utc(2026, 7, 1, 8, 30),
        date: '2026-06-30',
        endDate: '2026-07-01',
        category: TripCategory.uber,
        source: TripSource.gps,
        purpose: 'Rideshare work',
        startPlace: 'Visalia',
        endPlace: 'Fresno',
        gpsMeters: 10 * metersPerMile,
        reviewed: true,
        createdAt: DateTime.utc(2026, 7, 1),
        updatedAt: DateTime.utc(2026, 7, 1),
      );
      expect(trip.taxBoundaryReview, isTrue);
      expect(trip.eligibleForTax, isFalse);
      expect(
        buildMileageSummary(
          [trip],
          from: DateTime(2026),
          to: DateTime(2026, 12, 31),
        ).reviewedBusinessMiles,
        0,
      );
    },
  );

  test('deduction is unavailable for included dates with no verified rate', () {
    final summary = buildMileageSummary(
      [sampleTrip(date: '2027-01-01')],
      from: DateTime(2027),
      to: DateTime(2027, 12, 31),
    );
    expect(summary.reviewedBusinessMiles, 10);
    expect(summary.estimatedDeduction, isNull);
    expect(summary.unknownRateCount, 1);
    final custom = buildMileageSummary(
      [sampleTrip(date: '2027-01-01')],
      from: DateTime(2027),
      to: DateTime(2027, 12, 31),
      settings: const DriverSettings(autoRate: false, manualRate: .80),
    );
    expect(custom.estimatedDeduction, 8);
    expect(custom.rateMode, 'Manual rate override');
  });

  test(
    'CSV escapes formulas, quotes, commas and newlines without discarding text',
    () {
      final report = buildMileageSummary(
        [
          sampleTrip(
            purpose: '=HYPERLINK("x")\nreview, evidence',
            startPlace: '\t+formula',
            endPlace: '@example',
          ),
        ],
        from: DateTime(2026),
        to: DateTime(2026, 12, 31),
      );
      final csv = utf8.decode(mileageCsv(report));
      expect(csv, contains('"\'=HYPERLINK(""x"")\nreview, evidence"'));
      expect(csv, contains('"\'\t+formula"'));
      expect(csv, contains('"\'@example"'));
      expect(csvField(-42), '"-42"');
      expect(csvField('  -SUM(1)'), '"\'  -SUM(1)"');
    },
  );

  test(
    'deleted trips and records outside selected dates never enter reports',
    () {
      final report = buildMileageSummary(
        [
          sampleTrip().withValues({'deletedAt': '2026-11-14T12:00:00Z'}),
          sampleTrip(id: 'old', date: '2025-12-31'),
          sampleTrip(id: 'in-range', date: '2026-07-01'),
        ],
        from: DateTime(2026),
        to: DateTime(2026, 12, 31),
      );
      expect(report.rows.map((r) => r.trip.id), ['in-range']);
      expect(
        () => buildMileageSummary(
          [],
          from: DateTime(2026, 12, 31),
          to: DateTime(2026),
        ),
        throwsA(isA<MileageException>()),
      );
    },
  );
}
