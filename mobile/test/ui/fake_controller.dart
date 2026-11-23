import 'dart:typed_data';
import 'dart:ui';

import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/platform/native_tracker.dart';
import 'package:miles_by_kc/ui/controller.dart';

Trip sampleTrip({
  String id = 'trip-1',
  bool active = false,
  bool reviewed = true,
  TripCategory category = TripCategory.uber,
  TripSource source = TripSource.manual,
  double miles = 34.5,
  bool deleted = false,
  int gaps = 0,
}) {
  final start = DateTime.now().toUtc().subtract(const Duration(hours: 1));
  final end = start.add(const Duration(minutes: 42));
  return Trip(
    id: id,
    startedAt: start,
    date: shortDate(start.toLocal()),
    endedAt: active ? null : end,
    endDate: active ? null : shortDate(end.toLocal()),
    category: category,
    source: active ? TripSource.gps : source,
    createdAt: start,
    updatedAt: end,
    purpose: 'Rideshare pickups and passenger trips',
    startPlace: 'Downtown Visalia',
    endPlace: 'Visalia airport and return',
    vehicle: '2019 Toyota Camry',
    odometerStart: !active && source == TripSource.manual ? 42180.5 : null,
    odometerEnd: !active && source == TripSource.manual
        ? 42180.5 + miles
        : null,
    gpsMeters: active || source == TripSource.gps ? miles * metersPerMile : 0,
    reviewed: reviewed && !active,
    deletedAt: deleted ? end : null,
    unresolvedGapCount: gaps,
  );
}

class FakeMileageController extends MileageController {
  List<Trip> records = [];
  List<MileageGap> gapRecords = [];
  final locations = <String, GapLocations>{};
  final locationRequests = <String>[];
  GpsPoint? openedMapPoint;

  @override
  Future<GapLocations> gapLocations(MileageGap gap) async {
    locationRequests.add(gap.id);
    return locations[gap.id] ?? (before: null, after: null);
  }

  @override
  Future<void> openGapLocation(GpsPoint point) async {
    openedMapPoint = point;
  }

  DriverSettings savedSettings = const DriverSettings(
    driverName: 'KC',
    vehicle: '2019 Toyota Camry',
  );
  TrackerStatus capture = const TrackerStatus(
    permission: 'granted',
    precise: true,
    locationEnabled: true,
    supportsBackground: true,
    platform: 'android',
  );
  bool isWorking = false;
  bool statusKnown = true;
  bool isLoading = false;
  bool directSupport = false;
  bool permissionAllowed = true;
  String? visibleProblem;
  String? exportFailure;
  String? saveFailure;
  String? importFailure;
  String? supportFailure;
  int permissionRequests = 0;
  int starts = 0;
  int resumes = 0;
  int stops = 0;
  int settingsOpens = 0;
  int supportOpens = 0;
  int imports = 0;
  int backups = 0;
  ManualTripDraft? lastManual;
  TripReviewDraft? lastReview;
  ReportFormat? lastReportFormat;
  DateTime? lastReportFrom;
  DateTime? lastReportTo;
  ShareDisposition shareDisposition = ShareDisposition.shared;
  ImportResult? importResult;

  @override
  List<Trip> get trips => records;
  @override
  List<MileageGap> get gaps => gapRecords;
  @override
  DriverSettings get settings => savedSettings;
  @override
  TrackerStatus get tracker => capture;
  @override
  bool get captureStatusKnown => statusKnown;
  @override
  bool get loading => isLoading;
  @override
  bool get working => isWorking;
  @override
  String? get problem => visibleProblem;
  @override
  bool get supportEnabled => directSupport;

  @override
  Future<void> refresh() async => notifyListeners();
  @override
  Future<bool> requestTrackingPermission() async {
    permissionRequests++;
    capture = TrackerStatus(
      permission: permissionAllowed ? 'granted' : 'deniedForever',
      precise: permissionAllowed,
      locationEnabled: true,
      supportsBackground: true,
      platform: 'android',
    );
    notifyListeners();
    return permissionAllowed;
  }

  @override
  Future<void> openDeviceSettings() async {
    settingsOpens++;
  }

  @override
  Future<void> startShift() async {
    starts++;
    records.add(sampleTrip(id: 'active-$starts', active: true, miles: 0));
    capture = TrackerStatus(
      permission: 'granted',
      precise: true,
      locationEnabled: true,
      running: true,
      sessionId: 'active-$starts',
      supportsBackground: true,
      platform: 'android',
    );
    notifyListeners();
  }

  @override
  Future<void> resumeTracking() async {
    resumes++;
    capture = TrackerStatus(
      permission: 'granted',
      precise: true,
      locationEnabled: true,
      running: true,
      sessionId: activeTrip?.id,
      supportsBackground: true,
      platform: 'android',
    );
    notifyListeners();
  }

  @override
  Future<void> endShift() async {
    stops++;
    final now = DateTime.now();
    records = records
        .map(
          (trip) => trip.isActive
              ? trip.withValues({
                  'endedAt': now.toUtc().toIso8601String(),
                  'endDate': shortDate(now),
                  'reviewed': false,
                })
              : trip,
        )
        .toList();
    capture = const TrackerStatus(
      permission: 'granted',
      precise: true,
      locationEnabled: true,
      supportsBackground: true,
      platform: 'android',
    );
    notifyListeners();
  }

  @override
  Future<void> addManualTrip(ManualTripDraft draft) async {
    if (saveFailure != null) throw MileageException(saveFailure!);
    lastManual = draft;
    final at = draft.date.toUtc();
    records.add(
      Trip(
        id: 'manual-${records.length}',
        startedAt: at,
        endedAt: at,
        date: shortDate(draft.date),
        endDate: shortDate(draft.date),
        category: draft.category,
        source: TripSource.manual,
        createdAt: at,
        updatedAt: at,
        purpose: draft.purpose,
        startPlace: draft.startPlace,
        endPlace: draft.endPlace,
        vehicle: draft.vehicle,
        odometerStart: draft.odometerStart,
        odometerEnd: draft.odometerEnd,
      ),
    );
    notifyListeners();
  }

  @override
  Future<void> saveReview(TripReviewDraft draft) async {
    if (saveFailure != null) throw MileageException(saveFailure!);
    lastReview = draft;
    records = records
        .map(
          (trip) => trip.id != draft.id
              ? trip
              : trip.withValues({
                  'category': draft.category.name,
                  'purpose': draft.purpose,
                  'startPlace': draft.startPlace,
                  'endPlace': draft.endPlace,
                  'vehicle': draft.vehicle,
                  'reviewed': draft.reviewed,
                  if (draft.date != null) 'date': shortDate(draft.date!),
                  if (draft.clearCorrection) 'correctedMiles': null,
                  if (draft.correctedMiles != null)
                    'correctedMiles': draft.correctedMiles,
                  if (draft.correctionReason != null)
                    'correctionReason': draft.correctionReason,
                }),
        )
        .toList();
    notifyListeners();
  }

  @override
  Future<void> deleteTrip(String id) async {
    records = records
        .map(
          (trip) => trip.id == id
              ? trip.withValues({
                  'deletedAt': DateTime.now().toUtc().toIso8601String(),
                })
              : trip,
        )
        .toList();
    notifyListeners();
  }

  @override
  Future<void> restoreTrip(String id) async {
    records = records
        .map(
          (trip) => trip.id == id ? trip.withValues({'deletedAt': null}) : trip,
        )
        .toList();
    notifyListeners();
  }

  @override
  Future<void> dismissGap(String id) async {
    gapRecords.removeWhere((gap) => gap.id == id);
    notifyListeners();
  }

  @override
  Future<void> saveSettings(DriverSettings value) async {
    savedSettings = value;
    notifyListeners();
  }

  @override
  Future<ShareReceipt> shareReport(
    ReportFormat format,
    DateTime from,
    DateTime to, {
    Rect? shareOrigin,
  }) async {
    if (exportFailure != null) throw MileageException(exportFailure!);
    lastReportFormat = format;
    lastReportFrom = from;
    lastReportTo = to;
    return ShareReceipt('Miles-by-KC-report.${format.name}', shareDisposition);
  }

  @override
  Future<ShareReceipt> shareBackup({Rect? shareOrigin}) async {
    backups++;
    return ShareReceipt('Miles-by-KC-backup.json', shareDisposition);
  }

  @override
  Future<ImportResult?> importBackup() async {
    imports++;
    if (importFailure != null) throw MileageException(importFailure!);
    return importResult;
  }

  @override
  Future<void> openSupport() async {
    supportOpens++;
    if (supportFailure != null) throw StateError(supportFailure!);
  }

  @override
  void clearProblem() {
    visibleProblem = null;
    notifyListeners();
  }

  @override
  Future<Uint8List> reportBytes(
    ReportFormat format,
    DateTime from,
    DateTime to,
  ) async => Uint8List(0);
}
