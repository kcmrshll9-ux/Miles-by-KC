import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/mileage_models.dart';
import '../data/mileage_reports.dart';
import '../data/mileage_store.dart';
import '../platform/native_tracker.dart';
import 'backup_reader.dart';
import 'controller.dart';
import 'report_document.dart';

class DeviceMileageController extends MileageController
    with WidgetsBindingObserver {
  DeviceMileageController(
    this.store,
    this.platform, {
    Future<ShareResult> Function(ShareParams)? shareFiles,
  }) : _shareFiles = shareFiles ?? SharePlus.instance.share;

  final MileageStore store;
  final TrackerPlatform platform;
  final Future<ShareResult> Function(ShareParams) _shareFiles;
  List<Trip> _trips = const [];
  List<MileageGap> _gaps = const [];
  DriverSettings _settings = const DriverSettings();
  TrackerStatus _tracker = const TrackerStatus();
  bool _captureStatusKnown = false;
  bool _loading = true;
  bool _working = false;
  bool _disposed = false;
  bool _reloadRequested = false;
  String? _problem;
  Future<void>? _refreshFlight;
  Future<void>? _storeFlight;
  Future<void>? _drainFlight;
  StreamSubscription<void>? _changes;
  Timer? _poll;

  @override
  List<Trip> get trips => _trips;
  @override
  List<MileageGap> get gaps => _gaps;
  @override
  DriverSettings get settings => _settings;
  @override
  TrackerStatus get tracker => _tracker;
  @override
  bool get captureStatusKnown => _captureStatusKnown;
  @override
  bool get loading => _loading;
  @override
  bool get working => _working;
  @override
  String? get problem => _problem;
  @override
  bool get supportEnabled =>
      const String.fromEnvironment('DISTRIBUTION', defaultValue: 'store') ==
          'direct' &&
      const bool.fromEnvironment(
        'MILEAGE_SUPPORT_ENABLED',
        defaultValue: false,
      );

  Future<void> initialize() async {
    await _loadStore();
    try {
      await _syncPendingCaptures();
      await _readStatus();
    } catch (error) {
      // Native storage or permission failures must not hide the manual ledger.
      _problem =
          'Tracking needs attention; your saved log is available: $error';
    }
    await _loadStore();
    _loading = false;
    _changes = store.changes.listen((_) {
      _loadStore().catchError((Object error) {
        _problem = 'Could not refresh saved records: $error';
        _notify();
      });
    });
    WidgetsBinding.instance.addObserver(this);
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_working) refresh().catchError((Object _) {});
    });
    _notify();
  }

  Future<TrackerStatus> _readStatus() async {
    try {
      final status = await platform.status();
      _tracker = status;
      _captureStatusKnown = true;
      return status;
    } catch (_) {
      _captureStatusKnown = false;
      final previous = _tracker;
      _tracker = TrackerStatus(
        permission: previous.permission,
        precise: previous.precise,
        locationEnabled: previous.locationEnabled,
        sessionId: previous.sessionId,
        lastFixTimestampMs: previous.lastFixTimestampMs,
        lastAccuracyMeters: previous.lastAccuracyMeters,
        lastSpeedMetersPerSecond: previous.lastSpeedMetersPerSecond,
        pendingCount: previous.pendingCount,
        supportsBackground: previous.supportsBackground,
        requiresExplicitResume: activeTrip != null,
        notificationsEnabled: previous.notificationsEnabled,
        platform: previous.platform,
        interruptionReason: 'The phone could not confirm the tracking status.',
      );
      rethrow;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _loadStore() {
    if (_storeFlight != null) {
      _reloadRequested = true;
      return _storeFlight!;
    }
    final future = () async {
      do {
        _reloadRequested = false;
        _trips = List.unmodifiable(await store.listTrips(includeDeleted: true));
        _gaps = List.unmodifiable(await store.listGaps());
        _settings = await store.settings();
      } while (_reloadRequested && !_disposed);
      _notify();
    }();
    _storeFlight = future.whenComplete(() => _storeFlight = null);
    return _storeFlight!;
  }

  Future<void> _drainNative() {
    if (_drainFlight != null) return _drainFlight!;
    final future = () async {
      for (var batchNumber = 0; batchNumber < 100; batchNumber++) {
        final batch = await platform.readBatch(limit: 200);
        if (batch.isEmpty) return;
        final committed = <String>[];
        try {
          for (final record in batch) {
            final result = await store.ingestNativeRecord(record.toMap());
            if (!result.committed) {
              throw StateError(
                'Captured record ${record.id} was not committed. It remains on this device.',
              );
            }
            committed.add(record.id);
          }
        } finally {
          // Retried batches are safe: the ledger deduplicates native IDs.
          // Never remove evidence from native storage before its commit.
          if (committed.isNotEmpty) await platform.ack(committed);
        }
      }
      throw StateError(
        'A large capture backlog is still syncing. Keep the app open and retry.',
      );
    }();
    _drainFlight = future.whenComplete(() => _drainFlight = null);
    return _drainFlight!;
  }

  @override
  Future<void> refresh() {
    if (_refreshFlight != null) return _refreshFlight!;
    final future = () async {
      try {
        await _syncPendingCaptures();
        await _loadStore();
        await _readStatus();
      } catch (error) {
        _problem = 'Could not finish syncing capture: $error';
        rethrow;
      } finally {
        _notify();
      }
    }();
    _refreshFlight = future.whenComplete(() => _refreshFlight = null);
    return _refreshFlight!;
  }

  Future<T> _action<T>(Future<T> Function() action) async {
    if (_working) {
      throw StateError(
        'Another action is still finishing. Please try again in a moment.',
      );
    }
    _working = true;
    _problem = null;
    _notify();
    try {
      return await action();
    } catch (error) {
      _problem = error.toString();
      rethrow;
    } finally {
      try {
        await _loadStore();
        await _readStatus();
      } catch (error) {
        _problem ??= 'Could not refresh device status: $error';
      }
      _working = false;
      _notify();
    }
  }

  bool get _permissionReady =>
      _tracker.permission == 'granted' &&
      _tracker.precise &&
      _tracker.locationEnabled &&
      _tracker.notificationsEnabled;

  void _requirePermission() {
    if (!_permissionReady) {
      throw StateError(
        'Precise location, device location services, and tracking notifications must be enabled before starting. Check tracking permissions.',
      );
    }
  }

  @override
  Future<bool> requestTrackingPermission() => _action(() async {
    _tracker = await platform.requestPermission();
    _captureStatusKnown = true;
    return _permissionReady;
  });

  @override
  Future<void> openDeviceSettings() => platform.openSettings();

  @override
  Future<void> startShift() => _action(() async {
    await _readStatus();
    _requirePermission();
    await _drainNative();
    final trip = await store.startTrip(
      category: TripCategory.uber,
      vehicle: _settings.vehicle,
      localDate: shortDate(DateTime.now()),
    );
    try {
      _tracker = await platform.start(trip.id);
      _captureStatusKnown = true;
      if (!_tracker.running) {
        throw StateError(
          'The phone did not confirm that location recording started.',
        );
      }
    } catch (error) {
      throw StateError(
        'Your shift was opened, but GPS did not start: $error. Resume tracking or end the shift to review it.',
      );
    }
  });

  @override
  Future<void> resumeTracking() => _action(() async {
    await _readStatus();
    _requirePermission();
    await _drainNative();
    final active = await store.activeTrip();
    if (active == null) {
      throw StateError('No open shift to resume. Start a new shift.');
    }
    _tracker = await platform.start(active.id);
    _captureStatusKnown = true;
    if (!_tracker.running) {
      throw StateError('The phone did not confirm that recording resumed.');
    }
  });

  @override
  Future<void> endShift() => _action(() async {
    final active = await store.activeTrip();
    var sessionId = active?.id ?? _tracker.sessionId;
    try {
      sessionId = (await _readStatus()).sessionId ?? sessionId;
    } catch (_) {
      // The user must still be able to request a stop when status fails.
      // Native code verifies the session before stopping it.
    }
    // The native stop writes its own timestamped event and stops capture
    // before the final drain. A notification stop uses the same record.
    _tracker = await platform.stop(sessionId: sessionId);
    _captureStatusKnown = true;
    await _drainNative();
    if (await store.activeTrip() != null) {
      await store.stopTrip(localDate: shortDate(DateTime.now()));
    }
  });

  @override
  Future<void> addManualTrip(ManualTripDraft draft) => _action(() async {
    await store.addManualTrip(
      date: draft.date,
      odometerStart: draft.odometerStart,
      odometerEnd: draft.odometerEnd,
      category: draft.category,
      purpose: draft.purpose,
      startPlace: draft.startPlace,
      endPlace: draft.endPlace,
      vehicle: draft.vehicle,
    );
  });

  @override
  Future<void> saveReview(TripReviewDraft draft) => _action(() async {
    await store.updateTrip(
      draft.id,
      category: draft.category,
      purpose: draft.purpose,
      startPlace: draft.startPlace,
      endPlace: draft.endPlace,
      vehicle: draft.vehicle,
      reviewed: draft.reviewed,
      date: draft.date,
      correctedMiles: draft.correctedMiles,
      correctionReason: draft.correctionReason,
      clearCorrection: draft.clearCorrection,
    );
  });

  @override
  Future<void> deleteTrip(String id) => _action(() => store.deleteTrip(id));
  @override
  Future<void> restoreTrip(String id) => _action(() => store.restoreTrip(id));
  @override
  Future<void> dismissGap(String id) => _action(() => store.dismissGap(id));

  @override
  Future<GapLocations> gapLocations(MileageGap gap) => store.gapLocations(gap);

  @override
  Future<void> openGapLocation(GpsPoint point) async {
    final map = Uri.https('www.google.com', '/maps/search/', {
      'api': '1',
      'query': '${point.latitude},${point.longitude}',
    });
    if (!await launchUrl(map, mode: LaunchMode.externalApplication)) {
      throw const MileageException('Could not open the map. Use the coordinates shown here.');
    }
  }
  @override
  Future<void> saveSettings(DriverSettings value) =>
      _action(() => store.saveSettings(value));

  @override
  Future<Uint8List> reportBytes(
    ReportFormat format,
    DateTime from,
    DateTime to,
  ) async {
    final summary = buildMileageSummary(
      await store.listTrips(),
      from: from,
      to: to,
      settings: await store.settings(),
    );
    return format == ReportFormat.csv
        ? mileageCsv(summary)
        : mileagePdf(summary, await store.settings());
  }

  Future<ShareReceipt> _share(
    Uint8List bytes,
    String name,
    String mime,
    Rect? origin,
  ) async {
    final result = await _shareFiles(
      ShareParams(
        files: [XFile.fromData(bytes, mimeType: mime, name: name)],
        fileNameOverrides: [name],
        sharePositionOrigin: origin,
      ),
    );
    return ShareReceipt(name, switch (result.status) {
      ShareResultStatus.success => ShareDisposition.shared,
      ShareResultStatus.dismissed => ShareDisposition.dismissed,
      ShareResultStatus.unavailable => ShareDisposition.unavailable,
    });
  }

  @override
  Future<ShareReceipt> shareReport(
    ReportFormat format,
    DateTime from,
    DateTime to, {
    Rect? shareOrigin,
  }) => _action(() async {
    await _syncPendingCaptures();
    final name =
        'Miles-by-KC-Mileage-${shortDate(from)}-to-${shortDate(to)}.${format.name}';
    return _share(
      await reportBytes(format, from, to),
      name,
      format == ReportFormat.pdf ? 'application/pdf' : 'text/csv',
      shareOrigin,
    );
  });

  Future<void> _syncPendingCaptures() async {
    final status = await _readStatus();
    if (status.platform != 'unsupported') await _drainNative();
  }

  @override
  Future<ShareReceipt> shareBackup({Rect? shareOrigin}) => _action(() async {
    await _syncPendingCaptures();
    final bytes = await store.exportBackup();
    return _share(
      bytes,
      'Miles-by-KC-backup-${shortDate(DateTime.now())}.json',
      'application/json',
      shareOrigin,
    );
  });

  @override
  Future<ImportResult?> importBackup() => _action(() async {
    if (await store.activeTrip() != null || (await _readStatus()).running) {
      throw StateError('End the current shift before importing a backup.');
    }
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (file == null) return null;
    final bytes = await readBackupFile(file);
    return store.importBackup(bytes);
  });

  @override
  Future<void> openSupport() async {
    if (!supportEnabled) return;
    if (!await launchUrl(
      Uri.parse('https://buymeacoffee.com/run4ourfun'),
      mode: LaunchMode.externalApplication,
    )) {
      throw StateError(
        'Could not open Buy Me a Coffee. Please check your browser.',
      );
    }
  }

  @override
  void clearProblem() {
    _problem = null;
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh().catchError((Object _) {});
  }

  @override
  void dispose() {
    _disposed = true;
    _poll?.cancel();
    _changes?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // Disposing the visible UI must not stop an active native recording service.
    super.dispose();
  }
}
