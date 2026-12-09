import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../data/mileage_models.dart';
import '../platform/native_tracker.dart';

enum ReportFormat { csv, pdf }

enum ShareDisposition { shared, dismissed, unavailable }

class ShareReceipt {
  const ShareReceipt(this.filename, this.disposition);
  final String filename;
  final ShareDisposition disposition;

  String get message => switch (disposition) {
    ShareDisposition.shared => '$filename handed to your selected app.',
    ShareDisposition.dismissed =>
      'Sharing canceled. Your records are unchanged.',
    ShareDisposition.unavailable =>
      'The share sheet closed. Check your selected destination for $filename.',
  };
}

class ManualTripDraft {
  const ManualTripDraft({
    required this.date,
    required this.odometerStart,
    required this.odometerEnd,
    required this.category,
    required this.purpose,
    required this.startPlace,
    required this.endPlace,
    required this.vehicle,
  });
  final DateTime date;
  final double odometerStart;
  final double odometerEnd;
  final TripCategory category;
  final String purpose;
  final String startPlace;
  final String endPlace;
  final String vehicle;
}

class TripReviewDraft {
  const TripReviewDraft({
    required this.id,
    required this.category,
    required this.purpose,
    required this.startPlace,
    required this.endPlace,
    required this.vehicle,
    required this.reviewed,
    this.date,
    this.correctedMiles,
    this.correctionReason,
    this.clearCorrection = false,
  });
  final String id;
  final TripCategory category;
  final String purpose;
  final String startPlace;
  final String endPlace;
  final String vehicle;
  final bool reviewed;
  final DateTime? date;
  final double? correctedMiles;
  final String? correctionReason;
  final bool clearCorrection;
}

/// UI-facing contract. Widget tests inject a fake with the same user outcomes;
/// the production implementation persists records before acknowledging capture.
abstract class MileageController extends ChangeNotifier {
  List<Trip> get trips;
  List<MileageGap> get gaps;
  DriverSettings get settings;
  TrackerStatus get tracker;

  /// False means the native service could not confirm its current state.
  /// A previous successful status must never be shown as a current guarantee.
  bool get captureStatusKnown => true;
  bool get loading;
  bool get working;
  String? get problem;
  bool get supportEnabled;

  Trip? get activeTrip {
    for (final trip in trips) {
      if (trip.isActive && !trip.isDeleted) return trip;
    }
    return null;
  }

  List<Trip> get visibleTrips =>
      trips.where((trip) => !trip.isDeleted).toList(growable: false);
  int get reviewCount => visibleTrips
      .where((trip) => !trip.isActive && trip.reviewRequired)
      .length;
  List<MileageGap> get openGaps =>
      gaps.where((gap) => gap.isOpen).toList(growable: false);
  List<MileageGap> get gapsForReview {
    final completed = {
      for (final trip in trips)
        if (!trip.isActive && !trip.isDeleted) trip.id,
    };
    return gaps
        .where((gap) => gap.isOpen && completed.contains(gap.tripId))
        .toList(growable: false);
  }

  Future<void> refresh();
  Future<bool> requestTrackingPermission();
  Future<void> openDeviceSettings();
  Future<void> startShift();
  Future<void> resumeTracking();
  Future<void> endShift();
  Future<void> addManualTrip(ManualTripDraft draft);
  Future<void> saveReview(TripReviewDraft draft);
  Future<void> deleteTrip(String id);
  Future<void> restoreTrip(String id);
  Future<void> dismissGap(String id);
  Future<GapLocations> gapLocations(MileageGap gap);
  Future<void> openGapLocation(GpsPoint point);
  Future<void> saveSettings(DriverSettings value);
  Future<ShareReceipt> shareReport(
    ReportFormat format,
    DateTime from,
    DateTime to, {
    Rect? shareOrigin,
  });
  Future<ShareReceipt> shareBackup({Rect? shareOrigin});
  Future<ImportResult?> importBackup();
  Future<void> openSupport();
  void clearProblem();

  @visibleForTesting
  Future<Uint8List> reportBytes(
    ReportFormat format,
    DateTime from,
    DateTime to,
  );
}

String categoryLabel(TripCategory category) => switch (category) {
  TripCategory.uber => 'Uber business',
  TripCategory.business => 'Other business',
  TripCategory.personal => 'Personal',
  TripCategory.commute => 'Commute',
  TripCategory.unclassified => 'Unclassified',
};

String shortDate(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

bool isBusinessCategory(TripCategory category) =>
    category == TripCategory.uber || category == TripCategory.business;

String distanceSourceLabel(TripSource source) {
  if (source == TripSource.manual) return 'Vehicle odometer';
  if (source == TripSource.gps) return 'GPS distance';
  return 'Imported counter · verify source';
}
