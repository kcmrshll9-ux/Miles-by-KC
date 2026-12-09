import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/data/mileage_reports.dart';
import 'package:miles_by_kc/data/mileage_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory directory;
  late MileageStore store;
  late DateTime now;
  final stores = <MileageStore>[];

  Future<MileageStore> open(String name) async {
    final result = await MileageStore.open(
      path: '${directory.path}/$name.db',
      databaseFactory: databaseFactoryFfi,
      now: () => now,
    );
    stores.add(result);
    return result;
  }

  setUp(() async {
    now = DateTime.utc(2026, 11, 14, 18);
    directory = await Directory.systemTemp.createTemp('miles-by-kc-test-');
    stores.clear();
    store = await open('main');
  });
  tearDown(() async {
    for (final item in stores) {
      await item.close();
    }
    await directory.delete(recursive: true);
  });

  Future<Trip> manual({
    String purpose = 'Rideshare passengers',
    double start = 100,
    double end = 110,
    TripCategory category = TripCategory.uber,
  }) => store.addManualTrip(
    date: DateTime(2026, 6, 30),
    odometerStart: start,
    odometerEnd: end,
    category: category,
    purpose: purpose,
    startPlace: 'Visalia',
    endPlace: 'Tulare',
  );

  Future<IngestResult> fix(
    Trip trip,
    int seconds, {
    String? id,
    double latitude = 36,
    double longitude = -119,
    double accuracy = 5,
    double? speed = 10,
  }) {
    final at = trip.startedAt.add(Duration(seconds: seconds));
    if (at.isAfter(now)) now = at;
    return store.recordPoint(
      GpsPoint(
        id: id ?? 'fix-$seconds',
        tripId: trip.id,
        capturedAt: at,
        latitude: latitude,
        longitude: longitude,
        accuracyMeters: accuracy,
        speedMetersPerSecond: speed,
      ),
    );
  }

  Future<Map<String, Object?>> backup() async => Map<String, Object?>.from(
    jsonDecode(utf8.decode(await store.exportBackup())) as Map,
  );
  Uint8List encode(Map<String, Object?> value) =>
      Uint8List.fromList(utf8.encode(jsonEncode(value)));

  Future<IngestResult> nativeGap(
    Trip trip,
    int startSeconds,
    int endSeconds, {
    required String id,
    String event = 'gap',
  }) {
    final start = trip.startedAt.add(Duration(seconds: startSeconds));
    final end = trip.startedAt.add(Duration(seconds: endSeconds));
    if (end.isAfter(now)) now = end;
    return store.ingestNativeRecord({
      'id': id,
      'sessionId': trip.id,
      'type': 'event',
      'event': event,
      'timestampMs': end.millisecondsSinceEpoch,
      'gapStartTimestampMs': start.millisecondsSinceEpoch,
      'gapEndTimestampMs': end.millisecondsSinceEpoch,
    });
  }

  test('gap review finds accepted fixes even when neither added miles', () async {
    final trip = await store.startTrip();
    expect((await fix(trip, 1)).counted, isFalse);
    expect((await fix(trip, 100, longitude: -118.99)).counted, isFalse);
    final gap = (await store.listGaps(tripId: trip.id)).single;
    expect(gap.status, GapStatus.recovered);
    expect((await store.activeTrip())!.unresolvedGapCount, 0);
    final original = await backup();
    final locations = await store.gapLocations(gap);
    expect(locations.before?.id, 'fix-1');
    expect(locations.after?.id, 'fix-100');
    expect(locations.after?.longitude, -118.99);
    expect(locations.before?.capturedAt, gap.startedAt);
    expect(locations.after?.capturedAt, gap.endedAt);
    final restored = await open('restored');
    await restored.importBackup(encode(original));
    expect((await restored.gapLocations(gap)).before?.id, 'fix-1');
    expect((await backup())['trips'], original['trips']);
    expect((await backup())['gaps'], original['gaps']);
  });

  test('gap lookup skips pages of rejected fixes, duplicate times and events', () async {
    final trip = await store.startTrip();
    await fix(trip, 1);
    for (var i = 0; i < 38; i++) {
      await fix(trip, 11, id: 'before-$i', accuracy: 99);
      await fix(trip, 31, id: 'after-$i', accuracy: 99);
    }
    await nativeGap(trip, 12, 30, id: 'interrupted');
    await fix(trip, 50);
    MileageGap interval(int start, int? end) => MileageGap(
      id: 'boundary',
      tripId: trip.id,
      startedAt: trip.startedAt.add(Duration(seconds: start)),
      endedAt: end == null ? null : trip.startedAt.add(Duration(seconds: end)),
      createdAt: now,
      reason: 'Signal interrupted',
    );
    final locations = await store.gapLocations(interval(12, 30));
    expect(locations.before?.id, 'fix-1');
    expect(locations.after?.id, 'fix-50');
    expect((await store.gapLocations(interval(0, 1))).before, isNull);
    expect((await store.gapLocations(interval(50, 50))).after, isNull);
    expect((await store.gapLocations(interval(1, null))).after, isNull);
    await store.stopTrip();
    final other = await store.startTrip();
    await fix(other, 1, id: 'another-trip');
    expect((await store.gapLocations(interval(50, 51))).after, isNull);
  });

  test(
    'a short native signal loss recovers without a correction or bridge',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      await fix(trip, 10, latitude: 36.0005);
      final before = (await store.activeTrip())!.gpsMeters;
      await nativeGap(trip, 10, 19, id: 'tunnel');
      await fix(trip, 20, latitude: 36.1, accuracy: 150);
      expect((await store.listGaps()).single.isOpen, isTrue);
      await fix(trip, 22, latitude: 36.1);
      expect((await store.activeTrip())!.gpsMeters, before);
      await fix(trip, 30, latitude: 36.1005);
      await nativeGap(trip, 10, 19, id: 'late-tunnel-event');
      final gap = (await store.listGaps()).single;
      expect(gap.status, GapStatus.recovered);
      expect((await store.gapLocations(gap)).before?.id, 'fix-10');
      expect((await store.gapLocations(gap)).after?.id, 'fix-22');
      final ended = await store.stopTrip();
      expect(ended.gpsMeters, greaterThan(before));
      expect(ended.unresolvedGapCount, 0);
      final reviewed = await store.updateTrip(
        trip.id,
        startPlace: 'Airport',
        endPlace: 'Office',
        purpose: 'Business trip',
        reviewed: true,
      );
      expect(reviewed.reviewed, isTrue);
      expect(reviewed.correctedMiles, isNull);
    },
  );

  test(
    'upgrade and old backup recognize only corroborated signal recoveries',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      await nativeGap(trip, 0, 40, id: 'signal');
      await fix(trip, 45, latitude: 36.1);
      await fix(trip, 50, latitude: 36.1001);
      await nativeGap(
        trip,
        50,
        95,
        id: 'permission',
        event: 'permission_revoked',
      );
      await fix(trip, 100, latitude: 36.2);
      final ended = await store.stopTrip();
      final old = await backup();
      final oldTrip = (old['trips'] as List).single;
      oldTrip['unresolvedGapCount'] = 2;
      final oldGaps = old['gaps'] as List;
      for (final gap in oldGaps) {
        gap['status'] = 'open';
        gap['reason'] =
            'GPS was interrupted or unavailable. Verify the whole interval.';
      }

      await store.close();
      final db = await databaseFactoryFfi.openDatabase(
        '${directory.path}/main.db',
      );
      await db.delete(
        'settings',
        where: 'key = ?',
        whereArgs: ['recoveredSignalLossV1'],
      );
      await db.update(
        'trips',
        {'json': jsonEncode(oldTrip)},
        where: 'id = ?',
        whereArgs: [trip.id],
      );
      for (final gap in oldGaps) {
        await db.update(
          'gaps',
          {'status': 'open', 'json': jsonEncode(gap)},
          where: 'id = ?',
          whereArgs: [gap['id']],
        );
      }
      await db.close();
      store = await open('main');
      final target = await open('old-backup');
      await target.importBackup(encode(old));
      for (final ledger in [store, target]) {
        final gaps = await ledger.listGaps();
        expect(gaps.map((g) => g.status), [
          GapStatus.recovered,
          GapStatus.open,
        ]);
        expect((await ledger.listTrips()).single.unresolvedGapCount, 1);
        expect((await ledger.listTrips()).single.gpsMeters, ended.gpsMeters);
        expect((await ledger.gapLocations(gaps.first)).after?.id, 'fix-45');
        final repeated = await ledger.importBackup(encode(old));
        expect(repeated.conflicts, isEmpty);
        expect(repeated.addedRecords, 0);
      }
    },
  );

  test('117 isolated spikes leave zero gaps and preserve the measured route', () async {
    final trip = await store.startTrip();
    await fix(trip, 0);
    for (var cycle = 1; cycle <= 117; cycle++) {
      final seconds = cycle * 10;
      final latitude = 36 + seconds * .00009;
      await fix(trip, seconds, latitude: latitude);
      final spike = await fix(trip, seconds + 1, latitude: latitude + .05);
      expect(spike.ignoredReason, 'implausible_jump');
      expect(spike.gapAdded, isFalse);
      final returned = await fix(trip, seconds + 2, latitude: latitude + .00018);
      expect(returned.counted, isTrue);
    }
    final ended = await store.stopTrip();
    expect(ended.unresolvedGapCount, 0);
    expect(await store.listGaps(), isEmpty);
    expect(ended.gpsMeters, closeTo(haversineMeters(36, -119, 36 + 1172 * .00009, -119), .001));
    final records = (await backup())['records'] as List;
    expect(records, hasLength(352));
    expect(records.where((r) => r['result']['ignoredReason'] == 'implausible_jump'), hasLength(117));
  });

  test('stopping before recovery retains one warning across reopen and replay', () async {
    final trip = await store.startTrip();
    await fix(trip, 0);
    await fix(trip, 2, latitude: 36.5);
    await store.close();
    store = await open('main');
    expect((await fix(trip, 2, latitude: 36.5)).duplicate, isTrue);
    await fix(trip, 1, latitude: 36.00008); // Older than the pending spike.
    now = trip.startedAt.add(const Duration(seconds: 3));
    final ended = await store.stopTrip();
    final gap = (await store.listGaps()).single;
    expect(ended.unresolvedGapCount, 1);
    expect(gap.startedAt, trip.startedAt.add(const Duration(seconds: 1)));
    expect(gap.endedAt, now);
    expect(ended.gpsMeters, closeTo(haversineMeters(36, -119, 36.00008, -119), .001));
  });

  test('alternating bad positions remain one outage until consistent recovery', () async {
    final trip = await store.startTrip();
    await fix(trip, 0);
    for (var second = 2; second <= 120; second += 2) {
      await fix(trip, second, latitude: second % 4 == 0 ? 37 : 38);
    }
    expect((await store.listGaps()).single.startedAt, trip.startedAt);
    expect((await store.activeTrip())!.gpsMeters, 0);
    await fix(trip, 122, latitude: 36.001);
    await fix(trip, 124, latitude: 36.0011);
    await fix(trip, 126, latitude: 36.0012);
    final ended = await store.stopTrip();
    expect(ended.unresolvedGapCount, 0);
    expect((await store.listGaps()).single.endedAt, trip.startedAt.add(const Duration(seconds: 124)));
    expect(ended.gpsMeters, closeTo(haversineMeters(36.0011, -119, 36.0012, -119), .001));
  });

  test(
    'gap review: poor-accuracy native intervals stay one issue across reopen and replay',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      String? originalGapId;
      for (var cycle = 0; cycle < 8; cycle++) {
        final end = 60 + cycle * 65;
        await nativeGap(
          trip,
          cycle == 0 ? 0 : end - 60,
          end,
          id: 'native-gap-$cycle',
        );
        await fix(trip, end, accuracy: 120, id: 'poor-$cycle-a');
        await fix(trip, end + 5, accuracy: 150, id: 'poor-$cycle-b');
        final gaps = await store.listGaps(tripId: trip.id);
        expect(
          gaps,
          hasLength(1),
          reason:
              'Rejected accuracy does not establish recovery between native intervals.',
        );
        originalGapId ??= gaps.single.id;
        expect(gaps.single.id, originalGapId);
        if (cycle == 3) {
          await store.close();
          store = await open('main');
        }
      }
      final replay = await nativeGap(trip, 455, 515, id: 'native-gap-7');
      expect(replay.duplicate, isTrue);
      expect((await backup())['records'], hasLength(25));
      await fix(trip, 525, latitude: 36.05);
      expect(
        (await store.activeTrip())!.gpsMeters,
        0,
        reason: 'No distance crosses the sustained loss of reliable GPS.',
      );
      expect(
        (await store.listGaps()).single.endedAt,
        trip.startedAt.add(const Duration(seconds: 525)),
      );

      // Two accepted positions establish a genuinely measured interval. A later
      // outage must remain distinct from the first issue.
      await fix(trip, 527, latitude: 36.0501);
      final measured = (await store.activeTrip())!.gpsMeters;
      expect(measured, greaterThan(0));
      await nativeGap(trip, 527, 590, id: 'separate-outage');
      await fix(trip, 590, latitude: 36.1);
      final separated = await store.listGaps(tripId: trip.id);
      expect(separated, hasLength(2));
      expect(
        separated.every((gap) => gap.status == GapStatus.recovered),
        isTrue,
      );
      expect(
        separated.first.endedAt,
        trip.startedAt.add(const Duration(seconds: 525)),
      );
      expect(
        separated.last.startedAt,
        trip.startedAt.add(const Duration(seconds: 527)),
      );
      expect((await store.activeTrip())!.gpsMeters, measured);
    },
  );

  test(
    'gap review: a delayed historical event cannot erase a recovered anchor',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      await nativeGap(trip, 0, 60, id: 'original-gap');
      await fix(trip, 60);
      await fix(trip, 70, latitude: 36.0009);
      await fix(trip, 80, latitude: 36.0018);
      final before = (await store.activeTrip())!.gpsMeters;
      await nativeGap(trip, 0, 60, id: 'delayed-copy-of-gap');
      final state =
          ((await backup())['trackingStates'] as List).single['state'] as Map;
      expect(state['anchorLatitude'], 36.0018);
      expect(
        state['lastAcceptedMs'],
        trip.startedAt.add(const Duration(seconds: 80)).millisecondsSinceEpoch,
      );
      expect(
        (await store.listGaps()).single.endedAt,
        trip.startedAt.add(const Duration(seconds: 60)),
      );
      await fix(trip, 90, latitude: 36.0027);
      expect((await store.activeTrip())!.gpsMeters, greaterThan(before));
      expect((await backup())['records'], hasLength(7));
    },
  );

  test(
    'gap review: sustained outliers do not bridge a later reliable location',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      for (final seconds in [1, 5, 15, 30]) {
        final rejected = await fix(trip, seconds, latitude: 36.5);
        expect(rejected.ignoredReason, 'implausible_jump');
      }
      await fix(trip, 60, latitude: 36.1);
      expect((await store.activeTrip())!.gpsMeters, 0);
      final gap = (await store.listGaps()).single;
      expect(gap.startedAt, trip.startedAt);
      expect(gap.endedAt, trip.startedAt.add(const Duration(seconds: 60)));
      expect((await backup())['records'], hasLength(6));
    },
  );

  test(
    'gap review: delayed fixes cannot cross the latest interruption boundary',
    () async {
      final trip = await store.startTrip();
      for (final seconds in [0, 20, 40, 60, 80]) {
        await fix(trip, seconds, latitude: 36 + seconds * .00005);
      }
      final before = (await store.activeTrip())!.gpsMeters;
      await nativeGap(trip, 80, 130, id: 'latest-interruption');
      await nativeGap(trip, 80, 115, id: 'older-interruption');
      final state =
          ((await backup())['trackingStates'] as List).single['state'] as Map;
      expect(
        state['interruptedAtMs'],
        trip.startedAt.add(const Duration(seconds: 130)).millisecondsSinceEpoch,
      );
      final delayed = await fix(trip, 120, latitude: 36.006);
      expect(delayed.ignoredReason, 'before_interruption');
      expect((await store.activeTrip())!.gpsMeters, before);
      final boundary = await fix(trip, 130, latitude: 36.01);
      expect(
        boundary.ignoredReason,
        isNull,
        reason: 'Gap-before-fix delivery can share one timestamp.',
      );
      expect((await store.activeTrip())!.gpsMeters, before);
      await fix(trip, 140, latitude: 36.0105);
      final after = (await store.activeTrip())!.gpsMeters;
      expect(
        after - before,
        closeTo(haversineMeters(36.01, -119, 36.0105, -119), .001),
      );
      await store.close();
      store = await open('main');
      final replay = await fix(trip, 120, latitude: 36.006);
      expect(replay.duplicate, isTrue);
      expect(replay.ignoredReason, 'before_interruption');
      expect((await store.activeTrip())!.gpsMeters, after);
      expect((await backup())['records'], hasLength(10));
    },
  );

  test(
    'gap review: a legacy backlog coalesces with bounded restorable evidence',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      final historical = await backup();
      final originalGaps = <Map<String, Object?>>[];
      final records = historical['records'] as List;
      // Model the previous version's fragmentation during one continuing period
      // of bad accuracy, including all original native events and rejected fixes.
      final reason = List.filled(250, '\u0001é').join();
      for (var index = 0; index < 500; index++) {
        final start = trip.startedAt.add(Duration(seconds: index * 65));
        final end = start.add(const Duration(seconds: 60));
        originalGaps.add(
          MileageGap(
            id: 'legacy-gap-$index',
            tripId: trip.id,
            startedAt: start,
            endedAt: end,
            reason: reason,
            createdAt: end,
          ).toJson(),
        );
        records.add({
          'record': {
            'id': 'legacy-gap-event-$index',
            'sessionId': trip.id,
            'type': 'event',
            'event': 'gap',
            'timestampMs': end.millisecondsSinceEpoch,
            'gapStartTimestampMs': start.millisecondsSinceEpoch,
            'gapEndTimestampMs': end.millisecondsSinceEpoch,
          },
          'result': const IngestResult(gapAdded: true).toJson(),
        });
        records.add({
          'record': {
            'id': 'legacy-poor-fix-$index',
            'sessionId': trip.id,
            'type': 'fix',
            'timestampMs': end
                .add(const Duration(seconds: 5))
                .millisecondsSinceEpoch,
            'latitude': 36,
            'longitude': -119,
            'accuracyMeters': 150,
          },
          'result': const IngestResult(ignoredReason: 'poor_accuracy').toJson(),
        });
      }
      historical['gaps'] = originalGaps;
      (historical['trips'] as List).single['unresolvedGapCount'] = 500;
      final state =
          (historical['trackingStates'] as List).single['state'] as Map;
      state.remove('anchorLatitude');
      state.remove('anchorLongitude');
      state.remove('anchorMs');
      state['interruptedAtMs'] = trip.startedAt
          .add(const Duration(seconds: 32495))
          .millisecondsSinceEpoch;
      now = trip.startedAt.add(const Duration(seconds: 32500));
      await store.close();
      store = await open('legacy');
      await store.importBackup(encode(historical));
      await store.close();
      store = await open('legacy');
      expect(
        await store.listGaps(),
        hasLength(500),
        reason: 'Opening the new version does not rewrite historical warnings.',
      );
      final before = await backup();
      await nativeGap(trip, 32500, 32565, id: 'continuing-current-issue');
      final gap = (await store.listGaps()).single;
      expect(gap.startedAt, trip.startedAt);
      expect(gap.endedAt, trip.startedAt.add(const Duration(seconds: 32565)));
      expect(gap.status, GapStatus.open);
      expect((await store.activeTrip())!.gpsMeters, 0);
      final exported = await store.exportBackup();
      final after = Map<String, Object?>.from(
        jsonDecode(utf8.decode(exported)) as Map,
      );
      final priorRecords = before['records'] as List;
      expect(
        (after['records'] as List).take(priorRecords.length).toList(),
        priorRecords,
      );
      final audits = after['audit'] as List;
      final previousAuditIds = (before['audit'] as List)
          .map((item) => item['id'])
          .toSet();
      expect(
        audits.map((item) => item['id']).toSet().containsAll(previousAuditIds),
        isTrue,
      );
      final merges = audits
          .where((item) => item['action'] == 'gaps_coalesced')
          .toList();
      expect(merges.length, greaterThan(1));
      expect(merges.length, lessThan(500));
      expect(
        merges.every((item) => jsonEncode(item).length <= 64 * 1024),
        isTrue,
      );
      final preserved =
          merges.expand((item) => item['detail']['gapsBefore'] as List).toList()
            ..sort(
              (a, b) => (a['startedAt'] as String).compareTo(
                b['startedAt'] as String,
              ),
            );
      expect(
        preserved,
        originalGaps,
        reason:
            'Every original bound, reason, ID, and status remains in the audit.',
      );
      final restored = await open('merged-restored');
      await restored.importBackup(exported);
      expect((await restored.listGaps()).single.toJson(), gap.toJson());
      final roundTrip =
          jsonDecode(utf8.decode(await restored.exportBackup())) as Map;
      final restoredMerges = (roundTrip['audit'] as List)
          .where((item) => item['action'] == 'gaps_coalesced')
          .toList();
      expect(restoredMerges, merges);
    },
  );

  test(
    'a corrupt existing ledger is preserved across rejected reopen attempts',
    () async {
      final file = File('${directory.path}/damaged.db');
      final original = Uint8List.fromList(
        List<int>.generate(4096, (index) => (index * 17 + 83) % 256),
      );
      await file.writeAsBytes(original, flush: true);
      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(
          MileageStore.open(
            path: file.path,
            databaseFactory: databaseFactoryFfi,
            now: () => now,
          ),
          throwsA(
            isA<MileageException>().having(
              (error) => error.message,
              'recovery message',
              contains('It was not reset'),
            ),
          ),
        );
        expect(await file.exists(), isTrue);
        expect(await file.readAsBytes(), original);
      }
    },
  );

  test(
    'in-memory ledger creation remains available without a file preflight',
    () async {
      final memory = await MileageStore.open(
        path: inMemoryDatabasePath,
        databaseFactory: databaseFactoryFfi,
        now: () => now,
      );
      stores.add(memory);
      expect(await memory.listTrips(), isEmpty);
      final trip = await memory.startTrip();
      expect((await memory.activeTrip())?.id, trip.id);
    },
  );

  test(
    'backup rejects a capture count above the restore boundary before decoding rows',
    () async {
      final connection = await databaseFactoryFfi.openDatabase(
        '${directory.path}/main.db',
        options: OpenDatabaseOptions(singleInstance: false),
      );
      final count = maximumBackupEntries['records']! + 1;
      try {
        // SQLite generates the rows directly. Their intentionally undecodable
        // payload proves that aggregate refusal precedes JSON row decoding.
        await connection.execute(
          'WITH RECURSIVE capture_numbers(n) AS ('
          'SELECT 1 UNION ALL SELECT n + 1 FROM capture_numbers WHERE n < ?) '
          'INSERT INTO native_records(id, trip_id, captured_at, json, result) '
          "SELECT 'large-' || n, 'unmatched-session', n, 'not-json', '{}' FROM capture_numbers",
          [count],
        );
        await expectLater(
          store.exportBackup(),
          throwsA(
            isA<MileageException>().having(
              (error) => error.message,
              'bounded export',
              contains('${maximumBackupEntries['records']} records limit'),
            ),
          ),
        );
        expect(
          (await connection.rawQuery(
            'SELECT COUNT(*) AS n FROM native_records',
          )).single['n'],
          count,
        );
      } finally {
        await connection.close();
      }
    },
  );

  test(
    'backup rejects stored bytes above the restore boundary before decoding rows',
    () async {
      final connection = await databaseFactoryFfi.openDatabase(
        '${directory.path}/main.db',
        options: OpenDatabaseOptions(singleInstance: false),
      );
      try {
        // Allocate the over-limit payload inside SQLite, not the Dart isolate.
        await connection.execute(
          'INSERT INTO native_records(id, trip_id, captured_at, json, result) '
          "VALUES('large-payload', 'unmatched-session', 0, CAST(zeroblob(?) AS TEXT), '{}')",
          [maximumBackupBytes + 1],
        );
        await expectLater(
          store.exportBackup(),
          throwsA(
            isA<MileageException>().having(
              (error) => error.message,
              'bounded export',
              contains('100 MiB restore limit'),
            ),
          ),
        );
        expect(
          (await connection.rawQuery(
            'SELECT length(CAST(json AS BLOB)) AS bytes FROM native_records',
          )).single['bytes'],
          maximumBackupBytes + 1,
        );
      } finally {
        await connection.close();
      }
    },
  );

  test(
    'manual readings require explicit review and original readings survive correction',
    () async {
      final trip = await manual();
      expect(trip.reviewRequired, isTrue);
      expect(trip.eligibleForTax, isFalse);
      final reviewed = await store.updateTrip(trip.id, reviewed: true);
      expect(reviewed.eligibleForTax, isTrue);
      final corrected = await store.updateTrip(
        trip.id,
        correctedMiles: 12,
        correctionReason: 'Checked dashboard trip log',
        reviewed: true,
      );
      expect(corrected.miles, 12);
      expect(corrected.odometerStart, 100);
      expect(corrected.odometerEnd, 110);
      expect((await backup())['audit'], hasLength(3));
    },
  );

  test(
    'incomplete business fields and negative/reversed odometers are rejected',
    () async {
      final trip = await manual(purpose: '');
      await expectLater(
        store.updateTrip(trip.id, reviewed: true),
        throwsA(isA<MileageException>()),
      );
      await expectLater(manual(start: -1), throwsA(isA<MileageException>()));
      await expectLater(manual(end: 99), throwsA(isA<MileageException>()));
      await expectLater(
        manual(end: double.nan),
        throwsA(isA<MileageException>()),
      );
      expect(await store.listTrips(), hasLength(1));
    },
  );

  test(
    'native fix without accuracy is durable and does not block later fixes',
    () async {
      final trip = await store.startTrip();
      final result = await store.ingestNativeRecord({
        'id': 'no-accuracy',
        'sessionId': trip.id,
        'type': 'fix',
        'timestampMs': now.millisecondsSinceEpoch,
        'latitude': 36.0,
        'longitude': -119.0,
        'accuracyMeters': null,
        'speedMetersPerSecond': null,
      });
      expect(result.committed, isTrue);
      expect(result.ignoredReason, 'missing_accuracy');
      expect(result.counted, isFalse);
      await fix(trip, 5, id: 'valid-after-missing');
      expect((await backup())['records'], hasLength(2));
      expect((await store.activeTrip())!.gpsMeters, 0);
    },
  );

  test('one active trip and exact native session ownership', () async {
    final trip = await store.startTrip();
    await expectLater(store.startTrip(), throwsA(isA<MileageException>()));
    final foreign = await store.ingestNativeRecord({
      'id': 'foreign',
      'sessionId': 'different-trip',
      'type': 'fix',
      'timestampMs': now.millisecondsSinceEpoch,
      'latitude': 36,
      'longitude': -119,
      'accuracyMeters': 5,
    });
    expect(foreign.committed, isTrue);
    expect(foreign.ignoredReason, 'unknown_session');
    expect((await store.activeTrip())!.id, trip.id);
    expect((await store.activeTrip())!.miles, 0);
    expect((await backup())['records'], hasLength(1));
  });

  test(
    'native retry after lost acknowledgment cannot double count distance',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      final first = await fix(trip, 5, latitude: 36.0004);
      final again = await fix(trip, 5, latitude: 36.0004);
      expect(first.counted, isTrue);
      expect(again.duplicate, isTrue);
      expect((await backup())['records'], hasLength(2));
      final miles = (await store.activeTrip())!.miles;
      expect(miles, greaterThan(.02));
      expect(miles, lessThan(.04));
      await expectLater(
        fix(trip, 5, latitude: 37),
        throwsA(isA<MileageException>()),
      );
      expect((await store.activeTrip())!.miles, miles);
    },
  );

  test(
    'out of order and pre-trip samples are retained without altering distance',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      await fix(trip, 10, latitude: 36.0006);
      final before = (await store.activeTrip())!.miles;
      final old = await fix(trip, 5, latitude: 37);
      expect(old.ignoredReason, 'out_of_order');
      final pre = await fix(trip, -2, id: 'pre-trip');
      expect(pre.ignoredReason, 'before_trip');
      expect((await store.activeTrip())!.miles, before);
      expect((await backup())['records'], hasLength(4));
    },
  );

  test(
    'missing first, middle and final GPS intervals remain visible',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 600);
      await fix(trip, 1200, latitude: 36.05);
      now = trip.startedAt.add(const Duration(seconds: 1800));
      final ended = await store.stopTrip();
      expect(ended.miles, 0);
      expect(ended.unresolvedGapCount, greaterThan(0));
      final gaps = await store.listGaps(tripId: trip.id);
      expect(gaps.first.startedAt, trip.startedAt);
      expect(gaps.last.endedAt, now);
      await expectLater(
        store.updateTrip(
          trip.id,
          purpose: 'Rideshare',
          startPlace: 'A',
          endPlace: 'B',
          reviewed: true,
        ),
        throwsA(isA<MileageException>()),
      );
    },
  );

  test(
    'small moving segments with unavailable speed accumulate above accuracy floor',
    () async {
      final trip = await store.startTrip();
      for (var i = 0; i <= 10; i++) {
        await fix(
          trip,
          i * 3,
          latitude: 36 + i * (10 / 111194.9266),
          accuracy: 30,
          speed: null,
        );
      }
      expect((await store.activeTrip())!.gpsMeters, greaterThan(80));
      expect((await store.activeTrip())!.gpsMeters, lessThan(101));
    },
  );

  test('stationary stale-speed samples do not manufacture distance', () async {
    final trip = await store.startTrip();
    for (var i = 0; i < 10; i++) {
      await fix(trip, i * 3, speed: 25);
    }
    expect((await store.activeTrip())!.gpsMeters, 0);
    expect(await store.listGaps(), isEmpty);
  });

  test(
    'bad accuracy and nonfinite coordinates never corrupt stored totals',
    () async {
      final trip = await store.startTrip();
      final inaccurate = await fix(trip, 0, accuracy: 100);
      expect(inaccurate.ignoredReason, 'poor_accuracy');
      await expectLater(
        fix(trip, 1, latitude: double.nan),
        throwsA(isA<MileageException>()),
      );
      await expectLater(
        fix(trip, 2, latitude: 91),
        throwsA(isA<MileageException>()),
      );
      expect((await store.activeTrip())!.gpsMeters, 0);
      expect((await backup())['records'], hasLength(1));
    },
  );

  test(
    'notification stop closes the exact session at native time and is idempotent',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      await fix(trip, 10, latitude: 36.0006);
      final stoppedAt = trip.startedAt.add(const Duration(seconds: 20));
      now = trip.startedAt.add(const Duration(hours: 3));
      final native = {
        'id': 'notification-stop',
        'sessionId': trip.id,
        'type': 'event',
        'event': 'stopped',
        'timestampMs': stoppedAt.millisecondsSinceEpoch,
        'utcOffsetMinutes': -480,
      };
      final result = await store.ingestNativeRecord(native);
      expect(result.committed, isTrue);
      expect(await store.activeTrip(), isNull);
      final ended = (await store.listTrips()).single;
      expect(ended.endedAt, stoppedAt);
      expect(ended.unresolvedGapCount, 0);
      expect((await store.stopTrip()).id, trip.id);
      expect((await store.ingestNativeRecord(native)).duplicate, isTrue);
      final next = await store.startTrip();
      await store.ingestNativeRecord({...native, 'id': 'old-stop-repeated'});
      expect((await store.activeTrip())!.id, next.id);
    },
  );

  test(
    'native stop preserves original local end date at a rate boundary',
    () async {
      now = DateTime.utc(2026, 7, 1, 6, 30);
      final trip = await store.startTrip(localDate: '2026-06-30');
      now = DateTime.utc(2026, 7, 1, 8, 30);
      await store.ingestNativeRecord({
        'id': 'stop-boundary',
        'sessionId': trip.id,
        'type': 'event',
        'event': 'stopped',
        'timestampMs': now.millisecondsSinceEpoch,
        'utcOffsetMinutes': -420,
      });
      final ended = (await store.listTrips()).single;
      expect(ended.endDate, '2026-07-01');
      expect(ended.taxBoundaryReview, isTrue);
      await expectLater(
        store.updateTrip(
          trip.id,
          purpose: 'Rideshare',
          startPlace: 'A',
          endPlace: 'B',
          correctedMiles: 10,
          correctionReason: 'Vehicle reading',
          reviewed: true,
        ),
        throwsA(isA<MileageException>()),
      );
    },
  );

  test(
    'interruption and explicit resume never bridge missing movement',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      now = trip.startedAt.add(const Duration(seconds: 10));
      await store.ingestNativeRecord({
        'id': 'interrupt',
        'sessionId': trip.id,
        'type': 'event',
        'event': 'interrupted',
        'timestampMs': now.millisecondsSinceEpoch,
      });
      now = trip.startedAt.add(const Duration(minutes: 10));
      await store.ingestNativeRecord({
        'id': 'resume',
        'sessionId': trip.id,
        'type': 'event',
        'event': 'resumed',
        'timestampMs': now.millisecondsSinceEpoch,
      });
      await fix(trip, 600, latitude: 36.1);
      expect((await store.activeTrip())!.gpsMeters, 0);
      expect((await store.activeTrip())!.unresolvedGapCount, greaterThan(0));
    },
  );

  test(
    'verified total resolves gaps without changing original measurements',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      await nativeGap(
        trip,
        5,
        45,
        id: 'permission-loss',
        event: 'permission_revoked',
      );
      await fix(trip, 600, latitude: 36.05);
      await store.stopTrip();
      final corrected = await store.updateTrip(
        trip.id,
        purpose: 'Rideshare',
        startPlace: 'Visalia',
        endPlace: 'Tulare',
        correctedMiles: 12,
        correctionReason: 'Dashboard trip odometer',
        reviewed: true,
      );
      expect(corrected.eligibleForTax, isTrue);
      expect(corrected.gpsMeters, 0);
      expect(corrected.miles, 12);
      expect(corrected.unresolvedGapCount, 0);
      expect(
        (await store.listGaps()).every((g) => g.status == GapStatus.resolved),
        isTrue,
      );
    },
  );

  test('withdrawing a correction reopens only its resolved gaps across reload', () async {
    final trip = await store.startTrip();
    await fix(trip, 0);
    await fix(trip, 20, latitude: 36.001);
    await nativeGap(trip, 1, 3, id: 'earlier-event', event: 'storage_error');
    await nativeGap(trip, 12, 15, id: 'later-event', event: 'interrupted');
    await store.stopTrip();
    final dismissed = (await store.listGaps()).first.id;
    await store.dismissGap(dismissed);
    final corrected = await store.updateTrip(trip.id, purpose: 'Rideshare',
      startPlace: 'Office', endPlace: 'Airport', correctedMiles: 12,
      correctionReason: 'Dashboard reading', reviewed: true);
    expect(corrected.eligibleForTax, isTrue);
    final legacy = await backup();
    final legacyTrip = (legacy['trips'] as List).single as Map;
    legacyTrip['correctedMiles'] = null;
    final changed = await store.updateTrip(trip.id, clearCorrection: true,
      correctionReason: 'Vehicle reading withdrawn', reviewed: true);
    expect(changed.unresolvedGapCount, 1);
    expect(changed.reviewed, isFalse);
    await store.close();
    store = await open('main');
    final saved = (await store.listTrips()).single;
    final gaps = await store.listGaps();
    expect(gaps.singleWhere((g) => g.id == dismissed).status, GapStatus.dismissed);
    expect(gaps.singleWhere((g) => g.id != dismissed).status, GapStatus.open);
    expect(saved.gpsMeters, corrected.gpsMeters);
    expect(buildMileageSummary([saved], from: DateTime(2026),
      to: DateTime(2026, 12, 31)).reviewedBusinessMiles, 0);

    final restored = await open('legacy-import');
    expect((await restored.importBackup(encode(legacy))).addedTrips, 1);
    expect((await restored.listTrips()).single.reviewRequired, isTrue);
    final repeat = await restored.importBackup(encode(legacy));
    expect(repeat.conflicts, isEmpty);
    expect((await restored.listGaps()).where((g) => g.isOpen), hasLength(1));

    // Recreate a previously installed ledger with the withdrawn correction.
    await store.close();
    final db = await databaseFactoryFfi.openDatabase('${directory.path}/main.db');
    await db.delete('settings', where: 'key = ?', whereArgs: ['reviewEvidenceV2']);
    await db.update('trips', {'json': jsonEncode(legacyTrip)}, where: 'id = ?', whereArgs: [trip.id]);
    for (final row in legacy['gaps'] as List) {
      await db.update('gaps', {'status': row['status'], 'json': jsonEncode(row)},
        where: 'id = ?', whereArgs: [row['id']]);
    }
    await db.close();
    store = await open('main');
    expect((await store.listTrips()).single.reviewed, isFalse);
    expect((await store.listGaps()).where((g) => g.isOpen), hasLength(1));
    await store.close();
    store = await open('main');
    final audit = (await backup())['audit'] as List;
    expect(audit.where((a) => a['action'] == 'correction_gaps_reopened'), hasLength(1));
  });

  test('soft deletion and restore keep evidence and audit', () async {
    final trip = await manual();
    await store.updateTrip(trip.id, reviewed: true);
    await store.deleteTrip(trip.id);
    expect(await store.listTrips(), isEmpty);
    expect(await store.listTrips(includeDeleted: true), hasLength(1));
    await store.restoreTrip(trip.id);
    expect((await store.listTrips()).single.eligibleForTax, isTrue);
    expect((await backup())['audit'], hasLength(4));
  });

  test('settings and manual date edits are validated and audited', () async {
    final trip = await manual();
    final changed = await store.updateTrip(
      trip.id,
      date: DateTime(2026, 7, 1),
      reviewed: true,
    );
    expect(changed.date, '2026-07-01');
    expect(
      buildMileageSummary(
        [changed],
        from: DateTime(2026),
        to: DateTime(2026, 12, 31),
      ).estimatedDeduction,
      7.60,
    );
    await store.saveSettings(
      const DriverSettings(
        driverName: 'KC',
        vehicle: 'My car',
        autoRate: false,
        manualRate: .8,
      ),
    );
    expect((await store.settings()).autoRate, isFalse);
    await store.saveSettings((await store.settings()).copyWith(autoRate: true));
    expect((await store.settings()).autoRate, isTrue);
    await expectLater(
      store.saveSettings(const DriverSettings(autoRate: false)),
      throwsA(isA<MileageException>()),
    );
  });

  test(
    'durable reopen retains trip, raw capture and pending active state',
    () async {
      final trip = await store.startTrip();
      await fix(trip, 0);
      await fix(trip, 5, latitude: 36.0004);
      final before = (await store.activeTrip())!.miles;
      await store.close();
      store = await open('main');
      expect((await store.activeTrip())!.id, trip.id);
      expect((await store.activeTrip())!.miles, before);
      expect((await backup())['records'], hasLength(2));
      final repeated = await fix(trip, 5, latitude: 36.0004);
      expect(repeated.duplicate, isTrue);
      expect((await store.activeTrip())!.miles, before);
    },
  );

  test(
    'backup restoration merges new IDs, deduplicates retries and preserves existing edits',
    () async {
      final trip = await manual();
      await store.updateTrip(trip.id, reviewed: true);
      final bytes = await store.exportBackup();
      final restored = await open('restored');
      final first = await restored.importBackup(bytes);
      expect(first.addedTrips, 1);
      expect(first.hasConflicts, isFalse);
      final again = await restored.importBackup(bytes);
      expect(again.addedTotal, 0);
      expect(again.hasConflicts, isFalse);
      await restored.updateTrip(
        trip.id,
        purpose: 'Updated business purpose',
        reviewed: true,
      );
      final conflict = await restored.importBackup(bytes);
      expect(conflict.hasConflicts, isTrue);
      expect(
        (await restored.listTrips()).single.purpose,
        'Updated business purpose',
      );
    },
  );

  test(
    'malformed backup is all-or-nothing and cannot delete the current log',
    () async {
      await manual();
      final data = await backup();
      final originalCount = (await store.listTrips()).length;
      final trips = List<Object?>.from(data['trips'] as List);
      final invalid = Map<String, Object?>.from(trips.single as Map)
        ..['id'] = 'new-bad-trip'
        ..['odometerEnd'] = -100;
      trips.add(invalid);
      data['trips'] = trips;
      await expectLater(
        store.importBackup(encode(data)),
        throwsA(isA<MileageException>()),
      );
      expect((await store.listTrips()).length, originalCount);
      await expectLater(
        store.importBackup(Uint8List.fromList([0, 1, 2])),
        throwsA(isA<MileageException>()),
      );
      expect((await store.listTrips()).length, originalCount);
    },
  );

  test(
    'backup validates duplicate IDs, references and gap count consistency',
    () async {
      await manual();
      final duplicate = await backup();
      (duplicate['trips'] as List).add((duplicate['trips'] as List).single);
      await expectLater(
        store.importBackup(encode(duplicate)),
        throwsA(isA<MileageException>()),
      );
      final missingReference = await backup();
      (missingReference['gaps'] as List).add({
        'id': 'bad-gap',
        'tripId': 'missing',
        'startedAt': now.toIso8601String(),
        'endedAt': now.toIso8601String(),
        'reason': 'Missing',
        'status': 'open',
        'createdAt': now.toIso8601String(),
      });
      await expectLater(
        store.importBackup(encode(missingReference)),
        throwsA(isA<MileageException>()),
      );
      final inconsistent = await backup();
      ((inconsistent['trips'] as List).single as Map)['unresolvedGapCount'] = 3;
      await expectLater(
        store.importBackup(encode(inconsistent)),
        throwsA(isA<MileageException>()),
      );
    },
  );

  test(
    'active-trip conflict never replaces an already active tracking session',
    () async {
      final old = await store.startTrip();
      final bytes = await store.exportBackup();
      final target = await open('target');
      final current = await target.startTrip();
      final result = await target.importBackup(bytes);
      expect(result.hasConflicts, isTrue);
      expect((await target.activeTrip())!.id, current.id);
      expect((await target.listTrips()).any((t) => t.id == old.id), isFalse);
    },
  );

  test('backup with raw evidence and GPS gaps round-trips safely', () async {
    final trip = await store.startTrip();
    await fix(trip, 0);
    await fix(trip, 120, latitude: 36.01);
    await store.stopTrip();
    final bytes = await store.exportBackup();
    final target = await open('target');
    final result = await target.importBackup(bytes);
    expect(result.addedTrips, 1);
    expect(result.addedRecords, 2);
    expect(result.addedGaps, 1);
    final restored = (await target.listTrips()).single;
    expect(restored.unresolvedGapCount, 0);
    expect((await target.listGaps()).single.status, GapStatus.recovered);
    expect(restored.reviewRequired, isTrue);
    expect(restored.gpsMeters, 0);
  });

  test(
    'Python migration fixture preserves unknown provenance without tax inclusion',
    () async {
      final bytes = await File(
        'test/data/fixtures/python_legacy_backup.json',
      ).readAsBytes();
      final imported = await store.importBackup(bytes);
      expect(imported.addedTrips, 4);
      expect(imported.addedGaps, 1);
      expect(imported.addedAuditEntries, 4);
      expect(imported.addedRecords, 0);
      final trips = await store.listTrips(includeDeleted: true);
      expect(trips.every((trip) => !trip.reviewed), isTrue);
      expect(
        trips.where((trip) => trip.source == TripSource.legacy),
        hasLength(2),
      );
      expect(trips.where((trip) => trip.isDeleted), hasLength(1));
      final report = buildMileageSummary(
        trips,
        from: DateTime(2025),
        to: DateTime(2026, 12, 31),
      );
      expect(report.reviewedBusinessMiles, 0);
      final originalUnknown = trips.firstWhere(
        (trip) =>
            trip.source == TripSource.legacy && trip.correctedMiles == null,
      );
      await store.restoreTrip(originalUnknown.id);
      await expectLater(
        store.updateTrip(
          originalUnknown.id,
          category: TripCategory.uber,
          purpose: 'Verified business purpose',
          startPlace: 'A',
          endPlace: 'B',
          reviewed: true,
        ),
        throwsA(isA<MileageException>()),
      );
      final verified = await store.updateTrip(
        originalUnknown.id,
        category: TripCategory.uber,
        purpose: 'Verified business purpose',
        startPlace: 'A',
        endPlace: 'B',
        correctedMiles: 3,
        correctionReason: 'Confirmed against the original vehicle trip record',
        reviewed: true,
      );
      expect(verified.eligibleForTax, isTrue);
      expect(verified.legacyStartMiles, closeTo(1000, .0001));
      expect(verified.odometerStart, isNull);
      final exported = await backup();
      final legacyAudit = (exported['audit'] as List)
          .cast<Map>()
          .where((a) => a['action'] == 'python_trip_imported_for_review')
          .toList();
      expect(legacyAudit, hasLength(4));
      expect((legacyAudit.first['detail'] as Map)['originalTrip'], isNotNull);
    },
  );
}
