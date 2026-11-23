import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/data/mileage_store.dart';
import 'package:miles_by_kc/platform/native_tracker.dart';
import 'package:miles_by_kc/ui/controller.dart';
import 'package:miles_by_kc/ui/device_controller.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class NativeCaptureFake implements TrackerPlatform {
  TrackerStatus current = const TrackerStatus(
    permission: 'granted',
    precise: true,
    locationEnabled: true,
    supportsBackground: true,
    platform: 'android',
  );
  final queue = <TrackerRecord>[];
  final acknowledged = <String>[];
  final startedSessions = <String>[];
  final stoppedSessions = <String?>[];
  String? statusFailure;
  bool failAckOnce = false;
  bool failStartOnce = false;
  DateTime now = DateTime.utc(2026, 11, 14, 18);
  Future<void> Function(List<String> ids)? beforeAck;

  TrackerStatus _statusFor({required bool running, String? sessionId}) =>
      TrackerStatus(
        permission: 'granted',
        precise: true,
        locationEnabled: true,
        running: running,
        sessionId: sessionId,
        supportsBackground: true,
        platform: 'android',
        lastFixTimestampMs: now.millisecondsSinceEpoch,
        lastAccuracyMeters: 5,
        requiresExplicitResume: !running && sessionId != null,
      );

  @override
  Future<TrackerStatus> status() async {
    if (statusFailure != null) throw StateError(statusFailure!);
    return current;
  }

  @override
  Future<TrackerStatus> requestPermission() async => current;
  @override
  Future<void> openSettings() async {}

  @override
  Future<TrackerStatus> start(String sessionId) async {
    startedSessions.add(sessionId);
    queue.add(
      TrackerRecord(
        id: 'start-${startedSessions.length}',
        sessionId: sessionId,
        type: 'event',
        event: 'started',
        timestampMs: now.millisecondsSinceEpoch,
      ),
    );
    if (failStartOnce) {
      failStartOnce = false;
      current = _statusFor(running: false, sessionId: sessionId);
      queue.add(
        TrackerRecord(
          id: 'interruption-after-start',
          sessionId: sessionId,
          type: 'event',
          event: 'interrupted',
          message: 'Provider unavailable after service start.',
          timestampMs: now.millisecondsSinceEpoch,
        ),
      );
      throw StateError('Location provider unavailable');
    }
    return current = _statusFor(running: true, sessionId: sessionId);
  }

  @override
  Future<TrackerStatus> stop({String? sessionId}) async {
    stoppedSessions.add(sessionId);
    if (current.sessionId != null && sessionId != current.sessionId) {
      throw StateError('Session mismatch');
    }
    if (sessionId != null) {
      queue.add(
        TrackerRecord(
          id: 'stop-${stoppedSessions.length}',
          sessionId: sessionId,
          type: 'event',
          event: 'stopped',
          timestampMs: now.millisecondsSinceEpoch,
          utcOffsetMinutes: 0,
        ),
      );
    }
    return current = _statusFor(running: false);
  }

  @override
  Future<List<TrackerRecord>> readBatch({int limit = 200}) async =>
      queue.take(limit).toList();

  @override
  Future<void> ack(List<String> ids) async {
    await beforeAck?.call(ids);
    if (failAckOnce) {
      failAckOnce = false;
      throw StateError('Native acknowledgement failed');
    }
    acknowledged.addAll(ids);
    queue.removeWhere((record) => ids.contains(record.id));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory directory;
  late MileageStore store;
  late NativeCaptureFake native;
  late DeviceMileageController controller;
  late DateTime now;

  setUp(() async {
    now = DateTime.utc(2026, 11, 14, 18);
    directory = await Directory.systemTemp.createTemp('miles-controller-');
    store = await MileageStore.open(
      path: '${directory.path}/ledger.db',
      databaseFactory: databaseFactoryFfi,
      now: () => now,
    );
    native = NativeCaptureFake()..now = now;
    controller = DeviceMileageController(store, native);
  });

  tearDown(() async {
    controller.dispose();
    await store.close();
    await directory.delete(recursive: true);
  });

  Future<List<dynamic>> savedRecords() async =>
      (jsonDecode(utf8.decode(await store.exportBackup()))
              as Map<String, dynamic>)['records']
          as List<dynamic>;

  TrackerRecord point(Trip trip, int seconds, {double longitude = -119}) =>
      TrackerRecord(
        id: 'fix-$seconds',
        sessionId: trip.id,
        type: 'fix',
        timestampMs: trip.startedAt
            .add(Duration(seconds: seconds))
            .millisecondsSinceEpoch,
        latitude: 36,
        longitude: longitude,
        accuracyMeters: 5,
      );

  test('backup waits for a confirmed recorder and includes queued evidence once', () async {
    final shared = <List<dynamic>>[];
    controller.dispose();
    controller = DeviceMileageController(store, native, shareFiles: (params) async {
      final bytes = await params.files!.single.readAsBytes();
      shared.add((jsonDecode(utf8.decode(bytes)) as Map)['records'] as List);
      return ShareResult(params.files!.single.name, ShareResultStatus.success);
    });
    final trip = await store.startTrip();
    now = now.add(const Duration(seconds: 10));
    native.queue.add(point(trip, 1));
    native.statusFailure = 'Recorder unavailable';
    await controller.initialize();
    await expectLater(controller.shareBackup(), throwsStateError);
    expect(shared, isEmpty);
    expect(native.acknowledged, isEmpty);
    native.statusFailure = null;
    await controller.shareBackup();
    await controller.shareBackup();
    expect(native.acknowledged, ['fix-1']);
    expect(shared.length, 2);
    for (final records in shared) {
      expect(records.single['record']['id'], 'fix-1');
    }
  });

  test(
    'native storage failure leaves manual ledger accessible on launch',
    () async {
      native.statusFailure = 'Capture database cannot be opened';
      await controller.initialize();
      expect(controller.loading, isFalse);
      expect(controller.captureStatusKnown, isFalse);
      expect(controller.tracker.running, isFalse);
      expect(controller.problem, contains('saved log is available'));
      await controller.addManualTrip(
        ManualTripDraft(
          date: DateTime(2026, 11, 14),
          odometerStart: 100,
          odometerEnd: 112,
          category: TripCategory.business,
          purpose: 'Client meeting',
          startPlace: 'Office',
          endPlace: 'Client office',
          vehicle: 'Car',
        ),
      );
      expect(controller.trips.single.miles, 12);
      expect(controller.trips.single.reviewed, isFalse);
      expect(controller.captureStatusKnown, isFalse);
    },
  );

  test(
    'status error invalidates running confirmation and still permits stop',
    () async {
      final trip = await store.startTrip();
      native.current = TrackerStatus(
        permission: 'granted',
        precise: true,
        locationEnabled: true,
        running: true,
        sessionId: trip.id,
        lastFixTimestampMs: now.millisecondsSinceEpoch,
        lastAccuracyMeters: 5,
        supportsBackground: true,
        platform: 'android',
      );
      await controller.initialize();
      expect(controller.tracker.running, isTrue);
      native.statusFailure = 'Capture status unavailable';
      await expectLater(controller.refresh(), throwsStateError);
      expect(controller.captureStatusKnown, isFalse);
      expect(controller.tracker.running, isFalse);
      expect(controller.tracker.sessionId, trip.id);
      expect(controller.activeTrip?.id, trip.id);
      now = now.add(const Duration(minutes: 1));
      native.now = now;
      await controller.endShift();
      expect(native.stoppedSessions.single, trip.id);
      expect(controller.activeTrip, isNull);
      expect(controller.trips.single.endedAt, now);
    },
  );

  test(
    'capture is committed before ack and arrivals during drain are retained',
    () async {
      final trip = await store.startTrip();
      await controller.initialize();
      now = now.add(const Duration(seconds: 30));
      native.queue.addAll([
        point(trip, 1),
        point(trip, 11, longitude: -118.999),
      ]);
      var addedDuringAck = false;
      native.beforeAck = (ids) async {
        final committed = (await savedRecords())
            .map((row) => (row as Map)['record']['id'])
            .toSet();
        expect(
          committed.containsAll(ids),
          isTrue,
          reason: 'Every acknowledged ID must already be in SQLite',
        );
        if (!addedDuringAck) {
          addedDuringAck = true;
          native.queue.add(point(trip, 21, longitude: -118.998));
        }
      };
      await controller.refresh();
      expect(native.queue, isEmpty);
      expect(native.acknowledged, ['fix-1', 'fix-11', 'fix-21']);
      expect((await savedRecords()).length, 3);
      expect(controller.activeTrip!.miles, greaterThan(.1));
    },
  );

  test(
    'failed native ack replays without double counting committed fixes',
    () async {
      final trip = await store.startTrip();
      await controller.initialize();
      now = now.add(const Duration(seconds: 20));
      native.queue.addAll([
        point(trip, 1),
        point(trip, 11, longitude: -118.999),
      ]);
      native.failAckOnce = true;
      await expectLater(controller.refresh(), throwsStateError);
      final miles = (await store.activeTrip())!.miles;
      expect(miles, greaterThan(0));
      expect(native.queue.length, 2);
      expect((await savedRecords()).length, 2);
      await controller.refresh();
      expect(controller.activeTrip!.miles, miles);
      expect((await savedRecords()).length, 2);
      expect(native.queue, isEmpty);
    },
  );

  test(
    'invalid capture remains queued while preceding committed evidence is acked',
    () async {
      final trip = await store.startTrip();
      await controller.initialize();
      now = now.add(const Duration(seconds: 20));
      native.queue.addAll([
        point(trip, 1),
        TrackerRecord(
          id: 'invalid-latitude',
          sessionId: trip.id,
          type: 'fix',
          timestampMs: now.millisecondsSinceEpoch,
          latitude: 1000,
          longitude: -119,
          accuracyMeters: 5,
        ),
      ]);
      await expectLater(controller.refresh(), throwsA(isA<MileageException>()));
      expect(native.acknowledged, ['fix-1']);
      expect(native.queue.single.id, 'invalid-latitude');
      expect((await savedRecords()).length, 1);
      expect(controller.problem, contains('Could not finish syncing capture'));
    },
  );

  test(
    'notification stop closes at original capture time before UI reopens',
    () async {
      final trip = await store.startTrip();
      final stoppedAt = now.add(const Duration(minutes: 2));
      native.queue.addAll([
        point(trip, 1),
        TrackerRecord(
          id: 'notification-stop',
          sessionId: trip.id,
          type: 'event',
          event: 'stopped',
          timestampMs: stoppedAt.millisecondsSinceEpoch,
          utcOffsetMinutes: 0,
        ),
      ]);
      now = now.add(const Duration(hours: 3));
      await controller.initialize();
      expect(controller.activeTrip, isNull);
      expect(controller.trips.single.endedAt, stoppedAt);
      expect(controller.trips.single.reviewRequired, isTrue);
      expect(controller.openGaps, isNotEmpty);
      expect(native.queue, isEmpty);
    },
  );

  test(
    'provider failure preserves session and resume uses the same ledger trip',
    () async {
      await controller.initialize();
      native.failStartOnce = true;
      await expectLater(controller.startShift(), throwsStateError);
      final sessionId = controller.activeTrip!.id;
      expect(native.current.sessionId, sessionId);
      expect(controller.tracker.running, isFalse);
      await controller.refresh();
      expect(controller.openGaps, isNotEmpty);
      await controller.resumeTracking();
      expect(native.startedSessions, [sessionId, sessionId]);
      expect(controller.trips.length, 1);
      expect(controller.tracker.running, isTrue);
      await controller.refresh();
    },
  );
}
