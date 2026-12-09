import 'dart:math' as math;

const double metersPerMile = 1609.344;
const Duration maximumGpsGap = Duration(seconds: 30);
const double maximumGpsAccuracyMeters = 40;
const double maximumDrivingMetersPerSecond = 45;
const int maximumBackupBytes = 100 * 1024 * 1024;
const Map<String, int> maximumBackupEntries = {
  'trips': 50000,
  'records': 500000,
  'gaps': 100000,
  'audit': 200000,
  'trackingStates': 50000,
};

class MileageException implements Exception {
  const MileageException(this.message);
  final String message;
  @override
  String toString() => message;
}

enum TripCategory { uber, business, personal, commute, unclassified }

extension TripCategoryLabel on TripCategory {
  String get displayName => switch (this) {
    TripCategory.uber => 'Uber',
    TripCategory.business => 'Other business',
    TripCategory.personal => 'Personal',
    TripCategory.commute => 'Commute',
    TripCategory.unclassified => 'Unclassified',
  };
  String get label => displayName;
  bool get isBusiness =>
      this == TripCategory.uber || this == TripCategory.business;
}

enum TripSource { gps, manual, legacy }

extension TripSourceLabel on TripSource {
  String get displayName => switch (this) {
    TripSource.gps => 'GPS distance',
    TripSource.manual => 'Vehicle odometer',
    TripSource.legacy => 'Imported counter · verify source',
  };
  String get label => displayName;
}

enum GapStatus { open, dismissed, resolved, recovered }

String dateKey(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

DateTime parseDateKey(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
    throw const MileageException('Use a date in YYYY-MM-DD format.');
  }
  final parts = value.split('-').map(int.parse).toList();
  final result = DateTime.utc(parts[0], parts[1], parts[2]);
  if (dateKey(result) != value || result.year < 2000 || result.year > 2100) {
    throw const MileageException('The trip date is invalid.');
  }
  return result;
}

/// Verified IRS business rates. Future years deliberately have no default.
/// https://www.irs.gov/tax-professionals/standard-mileage-rates
/// https://www.irs.gov/irb/2026-29_irb (2026 midyear amendment)
double? standardMileageRate(DateTime date) => switch (date.year) {
  2021 => .56,
  2022 => date.month < 7 ? .585 : .625,
  2023 => .655,
  2024 => .67,
  2025 => .70,
  2026 => date.month < 7 ? .725 : .76,
  _ => null,
};

double? rateForDate(DateTime date) => standardMileageRate(date);

double requireFinite(
  Object? value,
  String name, {
  double min = 0,
  double max = double.maxFinite,
}) {
  if (value is! num || !value.isFinite || value < min || value > max) {
    throw MileageException('$name is outside its allowed range.');
  }
  return value.toDouble();
}

String requireText(Object? value, String name, {int max = 2000}) {
  if (value is! String || value.length > max || value.contains('\u0000')) {
    throw MileageException('$name must be text of at most $max characters.');
  }
  return value.trim();
}

String requireId(Object? value, String name) {
  final id = requireText(value, name, max: 160);
  if (id.isEmpty || !RegExp(r'^[A-Za-z0-9_.:-]+$').hasMatch(id)) {
    throw MileageException('$name is invalid.');
  }
  return id;
}

DateTime requireTimestamp(Object? value, String name) {
  if (value is! String || !RegExp(r'(Z|[+-]\d{2}:\d{2})$').hasMatch(value)) {
    throw MileageException('$name must include its UTC offset.');
  }
  final parsed = DateTime.tryParse(value);
  if (parsed == null || parsed.year < 2000 || parsed.year > 2100) {
    throw MileageException('$name is invalid.');
  }
  if (value.length < 20) throw MileageException('$name is invalid.');
  parseDateKey(value.substring(0, 10));
  return parsed.toUtc();
}

bool _requireBool(Object? value, String name) {
  if (value is! bool) throw MileageException('$name must be true or false.');
  return value;
}

T _enumValue<T extends Enum>(List<T> values, Object? name, String field) =>
    values.firstWhere(
      (v) => v.name == name,
      orElse: () => throw MileageException('$field is invalid.'),
    );

class DriverSettings {
  const DriverSettings({
    this.driverName = '',
    this.vehicle = '',
    this.autoRate = true,
    this.manualRate,
    this.geocodeEnabled = false,
  });
  final String driverName;
  final String vehicle;
  final bool autoRate;
  final double? manualRate;
  final bool geocodeEnabled;

  DriverSettings copyWith({
    String? driverName,
    String? vehicle,
    bool? autoRate,
    double? manualRate,
    bool clearManualRate = false,
    bool? geocodeEnabled,
  }) => DriverSettings(
    driverName: driverName ?? this.driverName,
    vehicle: vehicle ?? this.vehicle,
    autoRate: autoRate ?? this.autoRate,
    manualRate: clearManualRate ? null : manualRate ?? this.manualRate,
    geocodeEnabled: geocodeEnabled ?? this.geocodeEnabled,
  );

  Map<String, Object?> toJson() => {
    'driverName': driverName,
    'vehicle': vehicle,
    'autoRate': autoRate,
    'manualRate': manualRate,
    'geocodeEnabled': geocodeEnabled,
  };

  factory DriverSettings.fromJson(Map<String, Object?> json) => DriverSettings(
    driverName: requireText(json['driverName'], 'Driver name', max: 160),
    vehicle: requireText(json['vehicle'], 'Vehicle', max: 160),
    autoRate: _requireBool(json['autoRate'], 'Automatic rate'),
    manualRate: json['manualRate'] == null
        ? null
        : requireFinite(json['manualRate'], 'Manual rate', max: 10),
    geocodeEnabled: _requireBool(json['geocodeEnabled'], 'Place lookup'),
  );
}

class Trip {
  const Trip({
    required this.id,
    required this.startedAt,
    required this.date,
    required this.category,
    required this.source,
    required this.createdAt,
    required this.updatedAt,
    this.endedAt,
    this.endDate,
    this.purpose = '',
    this.startPlace = '',
    this.endPlace = '',
    this.vehicle = '',
    this.odometerStart,
    this.odometerEnd,
    this.legacyStartMiles,
    this.legacyEndMiles,
    this.legacySource = '',
    this.gpsMeters = 0,
    this.correctedMiles,
    this.correctionReason = '',
    this.reviewed = false,
    this.deletedAt,
    this.unresolvedGapCount = 0,
  });

  final String id;
  final DateTime startedAt;
  final DateTime? endedAt;

  /// Capture-local calendar dates. They do not change when the viewer travels.
  final String date;
  final String? endDate;
  final TripCategory category;
  final TripSource source;
  final String purpose;
  final String startPlace;
  final String endPlace;
  final String vehicle;
  final double? odometerStart;
  final double? odometerEnd;
  final double? legacyStartMiles;
  final double? legacyEndMiles;
  final String legacySource;
  final double gpsMeters;
  final double? correctedMiles;
  final String correctionReason;
  final bool reviewed;
  final DateTime? deletedAt;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int unresolvedGapCount;

  bool get isActive => endedAt == null && !isDeleted;
  bool get isDeleted => deletedAt != null;
  bool get isBusiness => category.isBusiness;
  double get measuredMiles => switch (source) {
    TripSource.manual => (odometerEnd ?? 0) - (odometerStart ?? 0),
    TripSource.gps => gpsMeters / metersPerMile,
    TripSource.legacy => (legacyEndMiles ?? 0) - (legacyStartMiles ?? 0),
  };
  bool get requiresDistanceVerification =>
      source == TripSource.legacy && correctedMiles == null;
  double get miles => correctedMiles ?? measuredMiles;
  bool get hasBusinessDetails =>
      purpose.trim().isNotEmpty &&
      startPlace.trim().isNotEmpty &&
      endPlace.trim().isNotEmpty;
  bool get taxBoundaryReview {
    if (endDate == null || endDate == date) return false;
    final first = parseDateKey(date), last = parseDateKey(endDate!);
    return first.year != last.year ||
        standardMileageRate(first) != standardMileageRate(last);
  }

  bool needsDatedSplit(TripCategory classification) =>
      classification.isBusiness && taxBoundaryReview;

  bool get reviewRequired =>
      !reviewed ||
      isActive ||
      category == TripCategory.unclassified ||
      unresolvedGapCount > 0 ||
      needsDatedSplit(category) ||
      (isBusiness && (!hasBusinessDetails || requiresDistanceVerification));
  bool get eligibleForTax =>
      !isDeleted && !isActive && isBusiness && !reviewRequired;

  Map<String, Object?> toJson() => {
    'id': id,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'endedAt': endedAt?.toUtc().toIso8601String(),
    'date': date,
    'endDate': endDate,
    'category': category.name,
    'source': source.name,
    'purpose': purpose,
    'startPlace': startPlace,
    'endPlace': endPlace,
    'vehicle': vehicle,
    'odometerStart': odometerStart,
    'odometerEnd': odometerEnd,
    'legacyStartMiles': legacyStartMiles,
    'legacyEndMiles': legacyEndMiles,
    'legacySource': legacySource,
    'gpsMeters': gpsMeters,
    'correctedMiles': correctedMiles,
    'correctionReason': correctionReason,
    'reviewed': reviewed,
    'deletedAt': deletedAt?.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'unresolvedGapCount': unresolvedGapCount,
  };

  factory Trip.fromJson(Map<String, Object?> json) {
    final date = requireText(json['date'], 'Trip date', max: 10);
    parseDateKey(date);
    final endDate = json['endDate'] == null
        ? null
        : requireText(json['endDate'], 'End date', max: 10);
    if (endDate != null) parseDateKey(endDate);
    final start = requireTimestamp(json['startedAt'], 'Trip start');
    final end = json['endedAt'] == null
        ? null
        : requireTimestamp(json['endedAt'], 'Trip end');
    if (end != null && end.isBefore(start)) {
      throw const MileageException('Trip end precedes its start.');
    }
    if ((end == null) != (endDate == null)) {
      throw const MileageException('Trip end date is missing or inconsistent.');
    }
    final source = _enumValue(TripSource.values, json['source'], 'Trip source');
    final odoStart = json['odometerStart'] == null
        ? null
        : requireFinite(
            json['odometerStart'],
            'Starting odometer',
            max: 10000000,
          );
    final odoEnd = json['odometerEnd'] == null
        ? null
        : requireFinite(json['odometerEnd'], 'Ending odometer', max: 10000000);
    if (source == TripSource.manual &&
        (odoStart == null ||
            odoEnd == null ||
            odoEnd < odoStart ||
            odoEnd - odoStart > 5000 ||
            end == null)) {
      throw const MileageException(
        'Manual trips require valid starting and ending vehicle odometers.',
      );
    }
    if (source == TripSource.gps && (odoStart != null || odoEnd != null)) {
      throw const MileageException(
        'GPS distance must not be represented as a vehicle odometer.',
      );
    }
    final legacyStart = json['legacyStartMiles'] == null
        ? null
        : requireFinite(
            json['legacyStartMiles'],
            'Original imported counter start',
            max: 10000000,
          );
    final legacyEnd = json['legacyEndMiles'] == null
        ? null
        : requireFinite(
            json['legacyEndMiles'],
            'Original imported counter end',
            max: 10000000,
          );
    if (source == TripSource.legacy &&
        (legacyStart == null ||
            legacyEnd == null ||
            legacyEnd < legacyStart ||
            legacyEnd - legacyStart > 5000 ||
            odoStart != null ||
            odoEnd != null)) {
      throw const MileageException(
        'Imported counters must preserve valid original values without claiming vehicle odometers.',
      );
    }
    if (source != TripSource.legacy &&
        (legacyStart != null || legacyEnd != null)) {
      throw const MileageException(
        'Imported unknown counters require a legacy source.',
      );
    }
    final correction = json['correctedMiles'] == null
        ? null
        : requireFinite(
            json['correctedMiles'],
            'Corrected total miles',
            max: 5000,
          );
    final reason = requireText(
      json['correctionReason'],
      'Correction reason',
      max: 500,
    );
    if (correction != null && reason.length < 3) {
      throw const MileageException('Mileage corrections require a reason.');
    }
    final gapValue = requireFinite(
      json['unresolvedGapCount'],
      'Open GPS gaps',
      max: 100000,
    );
    if (gapValue != gapValue.roundToDouble()) {
      throw const MileageException(
        'Open GPS gap count must be a whole number.',
      );
    }
    final gaps = gapValue.toInt();
    final trip = Trip(
      id: requireId(json['id'], 'Trip ID'),
      startedAt: start,
      endedAt: end,
      date: date,
      endDate: endDate,
      category: _enumValue(
        TripCategory.values,
        json['category'],
        'Trip category',
      ),
      source: source,
      purpose: requireText(json['purpose'], 'Business purpose'),
      startPlace: requireText(json['startPlace'], 'Start place', max: 300),
      endPlace: requireText(json['endPlace'], 'End place', max: 300),
      vehicle: requireText(json['vehicle'], 'Vehicle', max: 160),
      odometerStart: odoStart,
      odometerEnd: odoEnd,
      legacyStartMiles: legacyStart,
      legacyEndMiles: legacyEnd,
      legacySource: requireText(
        json['legacySource'] ?? '',
        'Original source',
        max: 100,
      ),
      gpsMeters: requireFinite(
        json['gpsMeters'],
        'GPS distance',
        max: 5000 * metersPerMile,
      ),
      correctedMiles: correction,
      correctionReason: reason,
      reviewed: _requireBool(json['reviewed'], 'Reviewed'),
      deletedAt: json['deletedAt'] == null
          ? null
          : requireTimestamp(json['deletedAt'], 'Deletion time'),
      createdAt: requireTimestamp(json['createdAt'], 'Created time'),
      updatedAt: requireTimestamp(json['updatedAt'], 'Updated time'),
      unresolvedGapCount: gaps,
    );
    if (trip.deletedAt != null && trip.endedAt == null) {
      throw const MileageException('An active trip cannot be deleted.');
    }
    if (trip.source != TripSource.gps && trip.gpsMeters != 0) {
      throw const MileageException(
        'A manual trip cannot contain GPS distance.',
      );
    }
    return trip;
  }

  /// Validated field replacement used by persistence; original readings are
  /// changed only by GPS ingestion, never by a user mileage correction.
  Trip withValues(Map<String, Object?> changes) =>
      Trip.fromJson({...toJson(), ...changes});
}

class GpsPoint {
  const GpsPoint({
    required this.id,
    required this.tripId,
    required this.capturedAt,
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    this.speedMetersPerSecond,
  });
  final String id;
  final String tripId;
  final DateTime capturedAt;
  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final double? speedMetersPerSecond;
  Map<String, Object?> toNativeRecord() => {
    'id': id,
    'sessionId': tripId,
    'type': 'fix',
    'timestampMs': capturedAt.toUtc().millisecondsSinceEpoch,
    'latitude': latitude,
    'longitude': longitude,
    'accuracyMeters': accuracyMeters,
    'speedMetersPerSecond': speedMetersPerSecond,
    'utcOffsetMinutes': capturedAt.timeZoneOffset.inMinutes,
  };
}

typedef GapLocations = ({GpsPoint? before, GpsPoint? after});

class MileageGap {
  const MileageGap({
    required this.id,
    required this.tripId,
    required this.startedAt,
    required this.reason,
    required this.createdAt,
    this.endedAt,
    this.status = GapStatus.open,
  });
  final String id;
  final String tripId;
  final DateTime startedAt;
  final DateTime? endedAt;
  final String reason;
  final GapStatus status;
  final DateTime createdAt;
  bool get isOpen => status == GapStatus.open;
  MileageGap forReview(Trip trip) {
    if (status == GapStatus.resolved && trip.correctedMiles == null) {
      return MileageGap.fromJson({...toJson(), 'status': GapStatus.open.name});
    }
    if (isOpen && trip.reviewed && trip.correctedMiles != null) {
      return MileageGap.fromJson({...toJson(), 'status': GapStatus.resolved.name});
    }
    return this;
  }
  Map<String, Object?> toJson() => {
    'id': id,
    'tripId': tripId,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'endedAt': endedAt?.toUtc().toIso8601String(),
    'reason': reason,
    'status': status.name,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };
  factory MileageGap.fromJson(Map<String, Object?> json) {
    final start = requireTimestamp(json['startedAt'], 'Gap start');
    final end = json['endedAt'] == null
        ? null
        : requireTimestamp(json['endedAt'], 'Gap end');
    if (end != null && end.isBefore(start)) {
      throw const MileageException('GPS gap end precedes its start.');
    }
    return MileageGap(
      id: requireId(json['id'], 'Gap ID'),
      tripId: requireId(json['tripId'], 'Gap trip ID'),
      startedAt: start,
      endedAt: end,
      reason: requireText(json['reason'], 'Gap reason', max: 500),
      status: _enumValue(GapStatus.values, json['status'], 'Gap status'),
      createdAt: requireTimestamp(json['createdAt'], 'Gap created time'),
    );
  }
}

class IngestResult {
  const IngestResult({
    this.committed = true,
    this.duplicate = false,
    this.counted = false,
    this.ignoredReason,
    this.gapAdded = false,
  });
  final bool committed;
  final bool duplicate;
  final bool counted;
  final String? ignoredReason;
  final bool gapAdded;
  Map<String, Object?> toJson() => {
    'committed': committed,
    'duplicate': duplicate,
    'counted': counted,
    'ignoredReason': ignoredReason,
    'gapAdded': gapAdded,
  };
  factory IngestResult.fromJson(
    Map<String, Object?> json, {
    bool duplicate = false,
  }) => IngestResult(
    committed: json['committed'] == true,
    duplicate: duplicate,
    counted: json['counted'] == true,
    ignoredReason: json['ignoredReason'] as String?,
    gapAdded: json['gapAdded'] == true,
  );
}

class ImportResult {
  const ImportResult({
    required this.addedTrips,
    required this.addedRecords,
    required this.addedGaps,
    required this.addedAuditEntries,
    required this.skippedExisting,
    required this.conflicts,
  });
  final int addedTrips;
  final int addedRecords;
  final int addedGaps;
  final int addedAuditEntries;
  final int skippedExisting;
  final List<String> conflicts;
  bool get hasConflicts => conflicts.isNotEmpty;
  int get addedTotal =>
      addedTrips + addedRecords + addedGaps + addedAuditEntries;
}

double haversineMeters(double lat1, double lon1, double lat2, double lon2) {
  final p1 = lat1 * math.pi / 180, p2 = lat2 * math.pi / 180;
  final dp = p2 - p1, dl = (lon2 - lon1) * math.pi / 180;
  final a =
      math.pow(math.sin(dp / 2), 2) +
      math.cos(p1) * math.cos(p2) * math.pow(math.sin(dl / 2), 2);
  return 2 * 6371000 * math.asin(math.sqrt(math.min(1, a.toDouble())));
}
