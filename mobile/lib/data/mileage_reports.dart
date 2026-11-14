import 'dart:convert';
import 'dart:typed_data';
import 'mileage_models.dart';

class ReportRow {
  const ReportRow({
    required this.trip,
    required this.date,
    required this.businessMiles,
    this.rate,
    this.estimatedDeduction,
    this.exclusionReason,
  });
  final Trip trip;
  final String date;
  final double businessMiles;
  final double? rate;
  final double? estimatedDeduction;
  final String? exclusionReason;
}

class MileageSummary {
  const MileageSummary({
    required this.from,
    required this.to,
    required this.rows,
    required this.reviewedBusinessMiles,
    required this.estimatedDeduction,
    required this.reviewCount,
    required this.unknownRateCount,
    required this.rateMode,
  });
  final DateTime from;
  final DateTime to;
  final List<ReportRow> rows;
  final double reviewedBusinessMiles;
  final double? estimatedDeduction;
  final int reviewCount;
  final int unknownRateCount;
  final String rateMode;
}

MileageSummary buildMileageSummary(
  Iterable<Trip> trips, {
  required DateTime from,
  required DateTime to,
  DriverSettings settings = const DriverSettings(),
}) {
  final first = parseDateKey(dateKey(from)), last = parseDateKey(dateKey(to));
  if (first.isAfter(last)) {
    throw const MileageException('Report start must not follow its end.');
  }
  DriverSettings.fromJson(settings.toJson());
  final matching =
      trips
          .where(
            (t) =>
                !t.isDeleted &&
                t.date.compareTo(dateKey(first)) >= 0 &&
                t.date.compareTo(dateKey(last)) <= 0,
          )
          .toList()
        ..sort(
          (a, b) => a.date.compareTo(b.date) != 0
              ? a.date.compareTo(b.date)
              : a.startedAt.compareTo(b.startedAt),
        );
  var miles = 0.0, deduction = 0.0;
  var reviews = 0, unknown = 0;
  final rows = <ReportRow>[];
  for (final trip in matching) {
    final rate = settings.autoRate
        ? standardMileageRate(parseDateKey(trip.date))
        : settings.manualRate;
    final included = trip.eligibleForTax;
    final business = included ? trip.miles : 0.0;
    miles += business;
    if (included && rate == null) {
      unknown++;
    } else if (included) {
      deduction += business * rate!;
    }
    if (trip.reviewRequired) reviews++;
    final exclusion = trip.isActive
        ? 'Active trip'
        : trip.taxBoundaryReview && trip.isBusiness
        ? 'Split at tax year or rate boundary'
        : trip.unresolvedGapCount > 0
        ? 'Unresolved GPS gap'
        : trip.reviewRequired
        ? 'Needs review'
        : !trip.isBusiness
        ? 'Personal or commuting miles'
        : null;
    rows.add(
      ReportRow(
        trip: trip,
        date: trip.date,
        businessMiles: business,
        rate: rate,
        estimatedDeduction: included && rate != null ? business * rate : null,
        exclusionReason: exclusion,
      ),
    );
  }
  return MileageSummary(
    from: first,
    to: last,
    rows: List.unmodifiable(rows),
    reviewedBusinessMiles: miles,
    estimatedDeduction: unknown > 0 ? null : deduction,
    reviewCount: reviews,
    unknownRateCount: unknown,
    rateMode: settings.autoRate
        ? 'IRS rate by trip date'
        : 'Manual rate override',
  );
}

/// All user text is quoted and spreadsheet formula prefixes are neutralized.
String csvField(Object? value) {
  var text = value?.toString() ?? '';
  if (value is String && RegExp(r'^[\s\uFEFF]*[=+@-]').hasMatch(text)) {
    text = "'$text";
  }
  return '"${text.replaceAll('"', '""')}"';
}

Uint8List mileageCsv(MileageSummary summary) {
  final rows = <List<Object?>>[
    [
      'Trip ID',
      'Local date',
      'Category',
      'Status',
      'Distance source',
      'Purpose',
      'From',
      'To',
      'Vehicle',
      'Recorded miles',
      'Vehicle odometer start',
      'Vehicle odometer end',
      'Original GPS miles',
      'Imported counter start (source unverified)',
      'Imported counter end (source unverified)',
      'Original imported source',
      'Corrected total miles',
      'Correction reason',
      'Business miles',
      'Rate USD per mile',
      'Estimated deduction USD',
      'Rate mode',
      'Start UTC',
      'End UTC',
    ],
    ...summary.rows.map(
      (r) => <Object?>[
        r.trip.id,
        r.date,
        r.trip.category.displayName,
        r.exclusionReason ?? 'Reviewed business',
        r.trip.source.displayName,
        r.trip.purpose,
        r.trip.startPlace,
        r.trip.endPlace,
        r.trip.vehicle,
        r.trip.miles.toStringAsFixed(2),
        r.trip.odometerStart,
        r.trip.odometerEnd,
        r.trip.source == TripSource.gps
            ? r.trip.measuredMiles.toStringAsFixed(2)
            : null,
        r.trip.legacyStartMiles,
        r.trip.legacyEndMiles,
        r.trip.legacySource,
        r.trip.correctedMiles,
        r.trip.correctionReason,
        r.businessMiles.toStringAsFixed(2),
        r.rate?.toStringAsFixed(3),
        r.estimatedDeduction?.toStringAsFixed(2),
        summary.rateMode,
        r.trip.startedAt.toUtc().toIso8601String(),
        r.trip.endedAt?.toUtc().toIso8601String(),
      ],
    ),
  ];
  return Uint8List.fromList(
    utf8.encode(
      '\uFEFF${rows.map((r) => r.map(csvField).join(',')).join('\r\n')}\r\n',
    ),
  );
}
