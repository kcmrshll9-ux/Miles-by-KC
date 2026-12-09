import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:sqflite/sqflite.dart' as sql;
import 'mileage_models.dart';

const _missingFixes = 'No reliable GPS measurements during this interval.';
const _nativeSignalLoss = 'Capture interruption: gap.';
const _mixedInterruption =
    'GPS was interrupted or unavailable. Verify the whole interval.';

bool _signalReason(String reason) =>
    reason == _missingFixes || reason == _nativeSignalLoss;

bool _acceptedFix(Map<String, Object?> record, Map<String, Object?> result) {
  final accuracy = record['accuracyMeters'];
  return record['type'] == 'fix' &&
      result['committed'] == true &&
      result['ignoredReason'] == null &&
      accuracy is num &&
      accuracy <= maximumGpsAccuracyMeters;
}

// Older records sometimes combined a native gap and an elapsed-time warning
// under a generic reason. Consult the capture evidence before classifying them.
class _SignalEvidence {
  final fixes = SplayTreeMap<int, bool>();
  final signalEvents = SplayTreeMap<int, bool>();
  final interruptions = SplayTreeMap<int, bool>();

  void add(Map<String, Object?> record, Map<String, Object?> result) {
    final at = record['timestampMs'] as int;
    if (_acceptedFix(record, result)) {
      fixes[at] = true;
    } else if (record['type'] == 'event' && result['ignoredReason'] == null) {
      final event = record['event'];
      if (event == 'gap') {
        signalEvents[at] = true;
      } else if (event != 'started' && event != 'stopped') {
        interruptions[at] = true;
      }
    }
  }

  int? recoveryTime(DateTime start, DateTime? end, String reason) {
    if (end == null ||
        (!_signalReason(reason) && reason != _mixedInterruption)) {
      return null;
    }
    final before = fixes.lastKeyBefore(start.millisecondsSinceEpoch + 1);
    if (before == null) return null;
    final after = fixes.firstKeyAfter(
      math.max(before, end.millisecondsSinceEpoch - 1),
    );
    if (after == null) return null;
    final interruption = interruptions.firstKeyAfter(before - 1);
    if (interruption != null && interruption <= after) return null;
    if (reason != _mixedInterruption) return after;
    final signal = signalEvents.firstKeyAfter(before - 1);
    return signal != null && signal <= after ? after : null;
  }
}

/// SQLite is the authority. Notifications and native acknowledgements happen
/// only after the transaction containing both raw evidence and changes commits.
class MileageStore {
  MileageStore._(this._database, this._now);
  final sql.Database _database;
  final DateTime Function() _now;
  final StreamController<void> _changes = StreamController<void>.broadcast();
  bool _closed = false;
  Stream<void> get changes => _changes.stream;

  static Future<MileageStore> open({
    String? path,
    sql.DatabaseFactory? databaseFactory,
    DateTime Function()? now,
  }) async {
    final factory = databaseFactory ?? sql.databaseFactory;
    final location =
        path ?? '${await factory.getDatabasesPath()}/miles_by_kc.db';
    await _verifyExistingLedger(factory, location);
    final database = await factory.openDatabase(
      location,
      options: sql.OpenDatabaseOptions(
        version: 1,
        singleInstance: false,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          await db.execute(
            'CREATE TABLE trips (id TEXT PRIMARY KEY, started_at INTEGER NOT NULL, '
            'ended_at INTEGER, deleted_at INTEGER, active_slot INTEGER UNIQUE, json TEXT NOT NULL)',
          );
          await db.execute('CREATE INDEX trips_started ON trips(started_at)');
          await db.execute(
            'CREATE TABLE native_records (id TEXT PRIMARY KEY, trip_id TEXT NOT NULL, '
            'captured_at INTEGER NOT NULL, json TEXT NOT NULL, result TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE INDEX records_trip ON native_records(trip_id, captured_at)',
          );
          await db.execute(
            'CREATE TABLE tracking_state (trip_id TEXT PRIMARY KEY, json TEXT NOT NULL, '
            'FOREIGN KEY(trip_id) REFERENCES trips(id))',
          );
          await db.execute(
            'CREATE TABLE gaps (id TEXT PRIMARY KEY, trip_id TEXT NOT NULL, '
            'status TEXT NOT NULL, json TEXT NOT NULL, FOREIGN KEY(trip_id) REFERENCES trips(id))',
          );
          await db.execute('CREATE INDEX gaps_trip ON gaps(trip_id, status)');
          await db.execute(
            'CREATE TABLE audit (id TEXT PRIMARY KEY, trip_id TEXT, '
            'created_at INTEGER NOT NULL, json TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE settings (key TEXT PRIMARY KEY, json TEXT NOT NULL)',
          );
        },
      ),
    );
    final store = MileageStore._(database, now ?? DateTime.now);
    try {
      await database.transaction((tx) async {
        await store._repairLegacyReviewEvidence(tx);
        await store._recoverLegacySignalLoss(tx);
      });
      return store;
    } catch (_) {
      await store.close();
      rethrow;
    }
  }

  Future<void> _repairLegacyReviewEvidence(sql.Transaction tx) async {
    const marker = 'reviewEvidenceV2';
    if ((await tx.query('settings', where: 'key = ?', whereArgs: [marker])).isNotEmpty) {
      return;
    }
    final rows = await tx.rawQuery(
      'SELECT DISTINCT trip_id FROM gaps WHERE status = ?', [GapStatus.resolved.name],
    );
    for (final row in rows) {
      final before = await _trip(tx, row['trip_id'] as String);
      if (before == null || before.correctedMiles != null) continue;
      final after = await _applyGapReview(tx, before);
      await _saveTrip(tx, after);
      await _audit(tx, 'correction_gaps_reopened', before: before, after: after);
    }
    await tx.insert('settings', {'key': marker, 'json': 'true'});
  }

  Future<_SignalEvidence> _signalEvidence(
    sql.DatabaseExecutor tx,
    String tripId,
  ) async {
    final evidence = _SignalEvidence();
    var lastTime = 0, lastRow = 0;
    while (true) {
      final page = await tx.rawQuery(
        'SELECT captured_at, rowid AS seq, json, result FROM native_records '
        'WHERE trip_id = ? AND (captured_at, rowid) > (?, ?) '
        'ORDER BY captured_at, rowid LIMIT 512',
        [tripId, lastTime, lastRow],
      );
      for (final row in page) {
        evidence.add(
          _decode(row['json'] as String),
          _decode(row['result'] as String),
        );
      }
      if (page.length < 512) return evidence;
      lastTime = page.last['captured_at'] as int;
      lastRow = page.last['seq'] as int;
    }
  }

  static MileageGap _recoverFromEvidence(
    MileageGap gap,
    _SignalEvidence evidence,
  ) {
    if (!gap.isOpen ||
        evidence.recoveryTime(gap.startedAt, gap.endedAt, gap.reason) == null) {
      return gap;
    }
    return MileageGap.fromJson({
      ...gap.toJson(),
      'status': GapStatus.recovered.name,
    });
  }

  Future<void> _recoverLegacySignalLoss(sql.Transaction tx) async {
    const marker = 'recoveredSignalLossV1';
    if ((await tx.query(
      'settings',
      where: 'key = ?',
      whereArgs: [marker],
    )).isNotEmpty) {
      return;
    }
    final rows = await tx.rawQuery(
      'SELECT DISTINCT trip_id FROM gaps WHERE status = ?',
      [GapStatus.open.name],
    );
    for (final row in rows) {
      final trip = (await _trip(tx, row['trip_id'] as String))!;
      if (trip.source != TripSource.gps) continue;
      final evidence = await _signalEvidence(tx, trip.id);
      var changed = false;
      var open = 0;
      for (final gap in await _gaps(tx, tripId: trip.id)) {
        final next = _recoverFromEvidence(gap, evidence);
        if (next != gap) {
          await _saveGap(tx, next);
          changed = true;
        }
        if (next.isOpen) open++;
      }
      if (changed) {
        final after = trip.withValues({'unresolvedGapCount': open});
        await _saveTrip(tx, after);
        await _audit(
          tx,
          'signal_recovery_recognized',
          before: trip,
          after: after,
        );
      }
    }
    await tx.insert('settings', {'key': marker, 'json': 'true'});
  }

  static Future<void> _verifyExistingLedger(
    sql.DatabaseFactory factory,
    String location,
  ) async {
    if (location == sql.inMemoryDatabasePath ||
        !await factory.databaseExists(location)) {
      return;
    }
    sql.Database? reader;
    try {
      // sqflite_android's read-only open installs a non-deleting corruption
      // handler. Check existing files before its writable open can invoke the
      // platform default handler. Never reset a damaged ledger automatically.
      reader = await factory.openDatabase(
        location,
        options: sql.OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      final result = await reader.rawQuery('PRAGMA quick_check');
      if (result.length != 1 ||
          result.single.values.length != 1 ||
          result.single.values.single != 'ok') {
        throw const MileageException(
          'The saved log did not pass its integrity check.',
        );
      }
    } catch (_) {
      throw const MileageException(
        'The saved mileage log could not be verified. It was not reset. '
        'Keep the app and its data intact while checking storage or recovering a backup.',
      );
    } finally {
      await reader?.close();
    }
  }

  void _notify() {
    if (!_closed) _changes.add(null);
  }

  static String _id() {
    final random = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  static Map<String, Object?> _map(Object? value, [String name = 'Record']) {
    if (value is! Map || value.keys.any((key) => key is! String)) {
      throw MileageException('$name must be a JSON object.');
    }
    return Map<String, Object?>.from(value);
  }

  static Map<String, Object?> _decode(String value) => _map(jsonDecode(value));

  static String _canonical(Object? value) {
    Object? sorted(Object? input) {
      if (input is Map) {
        final keys = input.keys.cast<String>().toList()..sort();
        return {for (final key in keys) key: sorted(input[key])};
      }
      if (input is List) return input.map(sorted).toList();
      return input;
    }

    return jsonEncode(sorted(value));
  }

  Future<Trip?> _trip(sql.DatabaseExecutor db, String id) async {
    final rows = await db.query(
      'trips',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty
        ? null
        : Trip.fromJson(_decode(rows.first['json'] as String));
  }

  Future<Trip?> _active(sql.DatabaseExecutor db) async {
    final rows = await db.query('trips', where: 'active_slot = 1', limit: 1);
    return rows.isEmpty
        ? null
        : Trip.fromJson(_decode(rows.first['json'] as String));
  }

  Future<void> _saveTrip(
    sql.DatabaseExecutor db,
    Trip trip, {
    bool insert = false,
  }) async {
    final validated = Trip.fromJson(trip.toJson());
    final values = <String, Object?>{
      'id': validated.id,
      'started_at': validated.startedAt.millisecondsSinceEpoch,
      'ended_at': validated.endedAt?.millisecondsSinceEpoch,
      'deleted_at': validated.deletedAt?.millisecondsSinceEpoch,
      'active_slot': validated.isActive ? 1 : null,
      'json': _canonical(validated.toJson()),
    };
    if (insert) {
      await db.insert('trips', values);
    } else {
      await db.update('trips', values, where: 'id = ?', whereArgs: [trip.id]);
    }
  }

  Future<void> _audit(
    sql.DatabaseExecutor db,
    String action, {
    Trip? before,
    Trip? after,
    String? tripId,
    Map<String, Object?>? detail,
  }) async {
    final at = _now().toUtc(), id = _id();
    final record = <String, Object?>{
      'id': id,
      'tripId': after?.id ?? before?.id ?? tripId,
      'action': action,
      'at': at.toIso8601String(),
      'before': before?.toJson(),
      'after': after?.toJson(),
      'detail': detail,
    };
    await db.insert('audit', {
      'id': id,
      'trip_id': record['tripId'],
      'created_at': at.millisecondsSinceEpoch,
      'json': _canonical(record),
    });
  }

  Future<DriverSettings> _settings(sql.DatabaseExecutor db) async {
    final rows = await db.query(
      'settings',
      where: 'key = ?',
      whereArgs: ['driver'],
    );
    return rows.isEmpty
        ? const DriverSettings()
        : DriverSettings.fromJson(_decode(rows.first['json'] as String));
  }

  Future<DriverSettings> settings() => _settings(_database);

  Future<void> saveSettings(DriverSettings value) async {
    final validated = DriverSettings.fromJson(value.toJson());
    if (!validated.autoRate && validated.manualRate == null) {
      throw const MileageException(
        'Enter a manual rate or select automatic IRS rates.',
      );
    }
    await _database.transaction((tx) async {
      await tx.insert('settings', {
        'key': 'driver',
        'json': _canonical(validated.toJson()),
      }, conflictAlgorithm: sql.ConflictAlgorithm.replace);
      await _audit(tx, 'settings_changed', detail: validated.toJson());
    });
    _notify();
  }

  Future<List<Trip>> listTrips({bool includeDeleted = false}) async {
    final rows = await _database.query(
      'trips',
      where: includeDeleted ? null : 'deleted_at IS NULL',
      orderBy: 'started_at DESC, id DESC',
    );
    return rows
        .map((r) => Trip.fromJson(_decode(r['json'] as String)))
        .toList();
  }

  Future<Trip?> activeTrip() => _active(_database);

  DateTime _validatedActionTime(DateTime? at) {
    final value = (at ?? _now()).toUtc();
    if (value.year < 2000 ||
        value.isAfter(_now().toUtc().add(const Duration(minutes: 1)))) {
      throw const MileageException(
        'The action time is invalid. Check the phone clock.',
      );
    }
    return value;
  }

  Future<Trip> startTrip({
    TripCategory category = TripCategory.uber,
    String purpose = '',
    String startPlace = '',
    String vehicle = '',
    DateTime? at,
    String? localDate,
  }) async {
    final started = _validatedActionTime(at);
    final day = localDate ?? dateKey((at ?? _now()).toLocal());
    parseDateKey(day);
    final result = await _database.transaction((tx) async {
      if (await _active(tx) != null) {
        throw const MileageException(
          'Finish the current trip before starting another.',
        );
      }
      final config = await _settings(tx);
      final now = _now().toUtc();
      final trip = Trip.fromJson(
        Trip(
          id: _id(),
          startedAt: started,
          date: day,
          category: category,
          source: TripSource.gps,
          purpose: purpose,
          startPlace: startPlace,
          vehicle: vehicle.isEmpty ? config.vehicle : vehicle,
          createdAt: now,
          updatedAt: now,
        ).toJson(),
      );
      await _saveTrip(tx, trip, insert: true);
      await _audit(tx, 'trip_started', after: trip);
      return trip;
    });
    _notify();
    return result;
  }

  Future<Trip> _finishTrip(
    sql.DatabaseExecutor tx,
    Trip trip,
    DateTime at,
    String day, {
    String endPlace = '',
    String action = 'trip_stopped',
  }) async {
    if (trip.endedAt != null) return trip;
    if (at.isBefore(trip.startedAt)) {
      throw const MileageException('Stop time precedes the trip start.');
    }
    parseDateKey(day);
    final state = await _state(tx, trip.id);
    final lastMs = state['lastAcceptedMs'] as int?;
    final lastFix = lastMs == null
        ? trip.startedAt
        : DateTime.fromMillisecondsSinceEpoch(lastMs, isUtc: true);
    if (at.difference(lastFix) > maximumGpsGap) {
      await _addGap(
        tx,
        trip,
        lastFix,
        at,
        'GPS was unavailable before the trip ended.',
        startsAtFix: lastMs != null,
      );
    } else if (state['pendingJumpMs'] != null && !lastFix.isAfter(at)) {
      // Recording ended before another accepted position confirmed recovery.
      await _addGap(
        tx,
        trip,
        lastFix,
        at,
        'The trip ended before GPS recovered from a location jump.',
        force: true,
        startsAtFix: lastMs != null,
      );
    }
    if (lastFix.isAfter(at)) {
      await _addGap(
        tx,
        trip,
        at,
        lastFix,
        'Capture time crossed the stop time. Verify the distance.',
      );
    }
    final refreshed = (await _trip(tx, trip.id))!;
    final ended = refreshed.withValues({
      'endedAt': at.toUtc().toIso8601String(),
      'endDate': day,
      'endPlace': endPlace.isEmpty ? refreshed.endPlace : endPlace,
      'reviewed': false,
      'updatedAt': _now().toUtc().toIso8601String(),
    });
    await _saveTrip(tx, ended);
    await _audit(tx, action, before: trip, after: ended);
    return ended;
  }

  Future<Trip> stopTrip({
    String endPlace = '',
    DateTime? at,
    String? localDate,
  }) async {
    final stop = _validatedActionTime(at);
    final result = await _database.transaction((tx) async {
      final active = await _active(tx);
      if (active == null) {
        // A notification stop may already have committed while draining native
        // records. Return that closed trip instead of creating a second action.
        final rows = await tx.query(
          'trips',
          where: 'deleted_at IS NULL AND ended_at IS NOT NULL',
          orderBy: 'ended_at DESC',
          limit: 1,
        );
        if (rows.isEmpty) {
          throw const MileageException('There is no active trip to stop.');
        }
        return Trip.fromJson(_decode(rows.first['json'] as String));
      }
      return _finishTrip(
        tx,
        active,
        stop,
        localDate ?? dateKey((at ?? _now()).toLocal()),
        endPlace: requireText(endPlace, 'End place', max: 300),
      );
    });
    _notify();
    return result;
  }

  Future<Trip> addManualTrip({
    required DateTime date,
    required double odometerStart,
    required double odometerEnd,
    required TripCategory category,
    required String purpose,
    required String startPlace,
    required String endPlace,
    String vehicle = '',
  }) async {
    final day = dateKey(date), parsed = parseDateKey(dateKey(date));
    if (parsed.isAfter(parseDateKey(dateKey(_now())))) {
      throw const MileageException(
        'A completed trip cannot be dated in the future.',
      );
    }
    final result = await _database.transaction((tx) async {
      final config = await _settings(tx), now = _now().toUtc();
      final timestamp = DateTime.utc(parsed.year, parsed.month, parsed.day, 12);
      final trip = Trip.fromJson(
        Trip(
          id: _id(),
          startedAt: timestamp,
          endedAt: timestamp,
          date: day,
          endDate: day,
          category: category,
          source: TripSource.manual,
          purpose: purpose,
          startPlace: startPlace,
          endPlace: endPlace,
          vehicle: vehicle.isEmpty ? config.vehicle : vehicle,
          odometerStart: odometerStart,
          odometerEnd: odometerEnd,
          createdAt: now,
          updatedAt: now,
        ).toJson(),
      );
      await _saveTrip(tx, trip, insert: true);
      await _audit(tx, 'manual_trip_added', after: trip);
      return trip;
    });
    _notify();
    return result;
  }

  Future<Trip> updateTrip(
    String id, {
    TripCategory? category,
    String? purpose,
    String? startPlace,
    String? endPlace,
    String? vehicle,
    bool? reviewed,
    double? correctedMiles,
    String? correctionReason,
    DateTime? date,
    bool clearCorrection = false,
  }) async {
    final result = await _database.transaction((tx) async {
      final before = await _trip(tx, requireId(id, 'Trip ID'));
      if (before == null || before.isDeleted) {
        throw const MileageException('Trip not found.');
      }
      if (before.isActive) {
        throw const MileageException(
          'Finish the trip before reviewing or correcting it.',
        );
      }
      final changes = <String, Object?>{};
      if (category != null) changes['category'] = category.name;
      if (purpose != null) changes['purpose'] = purpose;
      if (startPlace != null) changes['startPlace'] = startPlace;
      if (endPlace != null) changes['endPlace'] = endPlace;
      if (vehicle != null) changes['vehicle'] = vehicle;
      if (correctedMiles != null || clearCorrection) {
        final reason = requireText(
          correctionReason ?? '',
          'Correction reason',
          max: 500,
        );
        if (reason.length < 3) {
          throw const MileageException(
            'Explain the evidence for this mileage correction.',
          );
        }
        changes['correctedMiles'] = clearCorrection
            ? null
            : requireFinite(correctedMiles, 'Corrected total miles', max: 5000);
        changes['correctionReason'] = reason;
      }
      if (date != null) {
        if (before.source != TripSource.manual) {
          throw const MileageException(
            'GPS capture dates cannot be overwritten. Add a documented manual replacement.',
          );
        }
        final day = parseDateKey(dateKey(date));
        if (day.isAfter(parseDateKey(dateKey(_now())))) {
          throw const MileageException('Trip date cannot be in the future.');
        }
        final timestamp = DateTime.utc(
          day.year,
          day.month,
          day.day,
          12,
        ).toIso8601String();
        changes.addAll({
          'date': dateKey(day),
          'endDate': dateKey(day),
          'startedAt': timestamp,
          'endedAt': timestamp,
        });
      }
      if (changes.isNotEmpty) changes['reviewed'] = false;
      if (reviewed != null) changes['reviewed'] = reviewed;
      changes['updatedAt'] = _now().toUtc().toIso8601String();
      var after = before.withValues(changes);
      if (clearCorrection) after = await _applyGapReview(tx, after);
      if (after.reviewed && reviewed == true) {
        if (after.category == TripCategory.unclassified) {
          throw const MileageException(
            'Choose a trip category before marking it reviewed.',
          );
        }
        if (after.isBusiness && !after.hasBusinessDetails) {
          throw const MileageException(
            'Business trips need a purpose, start place and destination.',
          );
        }
        if (after.isBusiness && after.requiresDistanceVerification) {
          throw const MileageException(
            'This imported counter has an unverified distance source. Enter the verified TOTAL miles and the evidence used before marking it reviewed.',
          );
        }
        if (after.needsDatedSplit(after.category)) {
          throw const MileageException(
            'This trip crosses a tax year or rate change. Replace it with separately verified manual records for each date.',
          );
        }
        if (after.unresolvedGapCount > 0) {
          if (after.correctedMiles == null) {
            throw const MileageException(
              'Review the GPS gap first. Enter the verified TOTAL miles, or dismiss the gap after checking your records.',
            );
          }
          after = await _applyGapReview(tx, after);
        }
      }
      await _saveTrip(tx, after);
      await _audit(tx, 'trip_edited', before: before, after: after);
      return after;
    });
    _notify();
    return result;
  }

  Future<Trip> _applyGapReview(sql.DatabaseExecutor tx, Trip trip) async {
    var open = 0;
    _SignalEvidence? evidence;
    for (final gap in await _gaps(tx, tripId: trip.id)) {
      var next = gap.forReview(trip);
      if (gap.status == GapStatus.resolved &&
          next.isOpen &&
          (_signalReason(gap.reason) || gap.reason == _mixedInterruption)) {
        evidence ??= await _signalEvidence(tx, trip.id);
        next = _recoverFromEvidence(next, evidence);
      }
      if (next != gap) await _saveGap(tx, next);
      if (next.isOpen) open++;
    }
    return trip.withValues({
      'unresolvedGapCount': open,
      'reviewed': trip.reviewed && open == 0,
    });
  }

  Future<void> deleteTrip(String id) async {
    await _database.transaction((tx) async {
      final trip = await _trip(tx, requireId(id, 'Trip ID'));
      if (trip == null) throw const MileageException('Trip not found.');
      if (trip.isDeleted) return;
      if (trip.isActive) {
        throw const MileageException(
          'Finish the active trip before deleting it.',
        );
      }
      final after = trip.withValues({
        'deletedAt': _now().toUtc().toIso8601String(),
        'updatedAt': _now().toUtc().toIso8601String(),
      });
      await _saveTrip(tx, after);
      await _audit(tx, 'trip_deleted', before: trip, after: after);
    });
    _notify();
  }

  Future<void> restoreTrip(String id) async {
    await _database.transaction((tx) async {
      final trip = await _trip(tx, requireId(id, 'Trip ID'));
      if (trip == null) throw const MileageException('Trip not found.');
      if (!trip.isDeleted) return;
      final after = trip.withValues({
        'deletedAt': null,
        'updatedAt': _now().toUtc().toIso8601String(),
      });
      await _saveTrip(tx, after);
      await _audit(tx, 'trip_restored', before: trip, after: after);
    });
    _notify();
  }

  Future<Map<String, Object?>> _state(
    sql.DatabaseExecutor db,
    String tripId,
  ) async {
    final rows = await db.query(
      'tracking_state',
      where: 'trip_id = ?',
      whereArgs: [tripId],
    );
    return rows.isEmpty ? {} : _decode(rows.first['json'] as String);
  }

  Future<void> _saveState(
    sql.DatabaseExecutor db,
    String tripId,
    Map<String, Object?> state,
  ) => db
      .insert('tracking_state', {
        'trip_id': tripId,
        'json': _canonical(state),
      }, conflictAlgorithm: sql.ConflictAlgorithm.replace)
      .then((_) {});

  Future<List<MileageGap>> _gaps(
    sql.DatabaseExecutor db, {
    String? tripId,
  }) async {
    final rows = await db.query(
      'gaps',
      where: tripId == null ? null : 'trip_id = ?',
      whereArgs: tripId == null ? null : [tripId],
    );
    final result =
        rows
            .map((r) => MileageGap.fromJson(_decode(r['json'] as String)))
            .toList()
          ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    return result;
  }

  Future<List<MileageGap>> listGaps({String? tripId}) =>
      _gaps(_database, tripId: tripId);

  Future<GapLocations> gapLocations(MileageGap gap) =>
      _database.transaction((tx) async {
        final before = await _nearestAcceptedFix(
          tx, gap.tripId, gap.startedAt, before: true,
        );
        final end = gap.endedAt;
        final after = end == null
            ? null
            : await _nearestAcceptedFix(
                tx, gap.tripId, end, before: false,
                inclusive: before?.capturedAt.isAtSameMomentAs(end) != true,
              );
        return (before: before, after: after);
      });

  Future<GpsPoint?> _nearestAcceptedFix(
    sql.DatabaseExecutor tx, String tripId, DateTime boundary, {
    required bool before,
    bool inclusive = true,
  }) async {
    final direction = before ? 'DESC' : 'ASC';
    final comparison = before ? '<' : '>';
    final bound = inclusive ? '$comparison=' : comparison;
    int? cursorTime, cursorRow;
    // Rejected fixes and recorder events can cluster at the gap boundary.
    // Walk the trip/time index in bounded pages until we find an accepted fix.
    const pageSize = 32;
    while (true) {
      final continuation = cursorTime == null
          ? ''
          : 'AND (captured_at, rowid) $comparison (?, ?) ';
      final rows = await tx.rawQuery(
        'SELECT rowid AS seq, captured_at, json, result FROM native_records '
        'WHERE trip_id = ? AND captured_at $bound ? $continuation'
        'ORDER BY captured_at $direction, rowid $direction LIMIT $pageSize',
        [
          tripId,
          boundary.millisecondsSinceEpoch,
          if (cursorTime != null) ...[cursorTime, cursorRow],
        ],
      );
      for (final row in rows) {
        final result = _decode(row['result'] as String);
        final record = _decode(row['json'] as String);
        if (!_acceptedFix(record, result)) continue;
        return GpsPoint(
          id: record['id'] as String,
          tripId: tripId,
          capturedAt: DateTime.fromMillisecondsSinceEpoch(
            row['captured_at'] as int, isUtc: true,
          ),
          latitude: (record['latitude'] as num).toDouble(),
          longitude: (record['longitude'] as num).toDouble(),
          accuracyMeters: (record['accuracyMeters'] as num).toDouble(),
        );
      }
      if (rows.length < pageSize) return null;
      cursorTime = rows.last['captured_at'] as int;
      cursorRow = rows.last['seq'] as int;
    }
  }

  Future<void> _saveGap(sql.DatabaseExecutor tx, MileageGap gap) async {
    final values = {
      'id': gap.id,
      'trip_id': gap.tripId,
      'status': gap.status.name,
      'json': _canonical(gap.toJson()),
    };
    await tx.insert(
      'gaps',
      values,
      conflictAlgorithm: sql.ConflictAlgorithm.replace,
    );
  }

  Future<bool> _addGap(
    sql.DatabaseExecutor tx,
    Trip trip,
    DateTime start,
    DateTime? end,
    String reason, {
    bool force = false,
    bool startsAtFix = false,
    int? recoveryFixMs,
  }) async {
    if (start.isBefore(trip.startedAt)) start = trip.startedAt;
    if (end != null && end.isBefore(start)) end = start;
    if (!force && end != null && end.difference(start) <= maximumGpsGap) {
      return false;
    }
    final overlapping = <MileageGap>[];
    for (final gap in await _gaps(tx, tripId: trip.id)) {
      final recovered = gap.status == GapStatus.recovered;
      if (!gap.isOpen && !recovered) continue;
      final gapEnd = gap.endedAt;
      if (end != null && gap.startedAt.isAfter(end)) continue;
      if (gapEnd != null && gapEnd.isBefore(start)) continue;
      // A late native event for the same dropout keeps its original history.
      if (recovered &&
          _signalReason(reason) &&
          !gap.startedAt.isAfter(start) &&
          end != null &&
          gapEnd != null &&
          !gapEnd.isBefore(end)) {
        return false;
      }
      // Two loss intervals may meet at a reliable fix without overlapping.
      if (recovered && (gapEnd == start || gap.startedAt == end)) continue;
      if (startsAtFix &&
          gap.startedAt.isBefore(start) &&
          gapEnd == start &&
          end != start) {
        continue;
      }
      overlapping.add(gap);
    }
    var recovered = recoveryFixMs != null;
    final now = _now().toUtc();
    final proposedStart = start, proposedEnd = end;
    MileageGap? mergedGap;
    if (overlapping.isEmpty) {
      await _saveGap(
        tx,
        MileageGap(
          id: _id(),
          tripId: trip.id,
          startedAt: start,
          endedAt: end,
          reason: reason,
          status: recovered ? GapStatus.recovered : GapStatus.open,
          createdAt: now,
        ),
      );
    } else {
      final first = overlapping.first;
      for (final gap in overlapping) {
        if (gap.startedAt.isBefore(start)) start = gap.startedAt;
        if (gap.endedAt == null || end == null) {
          end = null;
        } else if (gap.endedAt!.isAfter(end)) {
          end = gap.endedAt;
        }
      }
      // Keep the actionable cause when a recorder failure and a signal gap
      // overlap. Later recovery must never hide a permission or storage issue.
      final causes = [reason, ...overlapping.map((g) => g.reason)];
      final mergedReason = causes.firstWhere(
        (cause) => !_signalReason(cause),
        orElse: () =>
            causes.every((cause) => cause == reason) ? reason : _missingFixes,
      );
      if (recovered &&
          (mergedReason == _mixedInterruption ||
              proposedStart != start ||
              proposedEnd != end)) {
        final evidence = await _signalEvidence(tx, trip.id);
        // _ingestFix writes the corroborating raw fix later in this transaction.
        evidence.fixes[recoveryFixMs] = true;
        recovered = evidence.recoveryTime(start, end, mergedReason) != null;
      } else {
        recovered = recovered && _signalReason(mergedReason);
      }
      mergedGap = MileageGap(
        id: first.id,
        tripId: trip.id,
        startedAt: start,
        endedAt: end,
        reason: mergedReason,
        status: recovered ? GapStatus.recovered : GapStatus.open,
        createdAt: first.createdAt,
      );
      await _saveGap(tx, mergedGap);
      for (final extra in overlapping.skip(1)) {
        await tx.delete('gaps', where: 'id = ?', whereArgs: [extra.id]);
      }
    }
    final current = (await _trip(tx, trip.id))!;
    final open = (await _gaps(
      tx,
      tripId: trip.id,
    )).where((g) => g.isOpen).length;
    final after = current.withValues({
      'unresolvedGapCount': open,
      'reviewed': false,
      'updatedAt': now.toIso8601String(),
    });
    await _saveTrip(tx, after);
    if (overlapping.length > 1) {
      // New evidence can show that old warning rows describe one continuous
      // unreliable interval. Keep every original ID, bound and reason in the
      // same transaction instead of silently discarding the merged evidence.
      // Large old backlogs need several bounded entries so this evidence stays
      // restorable under the existing 64 KiB audit-entry validation limit.
      var batch = <Map<String, Object?>>[];
      var batchLength = 0;
      Future<void> saveBatch() => _audit(
        tx,
        'gaps_coalesced',
        tripId: trip.id,
        detail: {
          'gapsBefore': batch,
          'gapAfter': mergedGap!.toJson(),
          'openGapsBefore': current.unresolvedGapCount,
          'openGapsAfter': open,
        },
      );
      for (final gap in overlapping) {
        final original = gap.toJson();
        final length = _canonical(original).length;
        if (batch.isNotEmpty && batchLength + length > 32 * 1024) {
          await saveBatch();
          batch = <Map<String, Object?>>[];
          batchLength = 0;
        }
        batch.add(original);
        batchLength += length;
      }
      if (batch.isNotEmpty) await saveBatch();
    }
    return true;
  }

  Future<void> dismissGap(String id) async {
    await _database.transaction((tx) async {
      final rows = await tx.query(
        'gaps',
        where: 'id = ?',
        whereArgs: [requireId(id, 'Gap ID')],
      );
      if (rows.isEmpty) throw const MileageException('GPS gap not found.');
      final gap = MileageGap.fromJson(_decode(rows.first['json'] as String));
      if (!gap.isOpen) return;
      final trip = (await _trip(tx, gap.tripId))!;
      if (trip.isActive) {
        throw const MileageException(
          'Finish the trip before dismissing a GPS gap.',
        );
      }
      await _saveGap(
        tx,
        MileageGap.fromJson({
          ...gap.toJson(),
          'status': GapStatus.dismissed.name,
        }),
      );
      final open = (await _gaps(
        tx,
        tripId: trip.id,
      )).where((g) => g.isOpen).length;
      final after = trip.withValues({
        'unresolvedGapCount': open,
        'reviewed': false,
        'updatedAt': _now().toUtc().toIso8601String(),
      });
      await _saveTrip(tx, after);
      await _audit(
        tx,
        'gap_dismissed',
        before: trip,
        after: after,
        detail: gap.toJson(),
      );
    });
    _notify();
  }

  Future<IngestResult> recordPoint(GpsPoint point) =>
      ingestNativeRecord(point.toNativeRecord());

  Map<String, Object?> _validateNative(Map<String, Object?> input) {
    final record = Map<String, Object?>.from(input);
    record['id'] = requireId(record['id'], 'Native record ID');
    record['sessionId'] = requireId(record['sessionId'], 'Capture session');
    if (record['type'] != 'fix' && record['type'] != 'event') {
      throw const MileageException('Unknown native record type.');
    }
    final ms = requireFinite(
      record['timestampMs'],
      'Capture timestamp',
      min: DateTime.utc(2000).millisecondsSinceEpoch.toDouble(),
      max: DateTime.utc(2101).millisecondsSinceEpoch.toDouble(),
    );
    if (ms != ms.roundToDouble()) {
      throw const MileageException(
        'Capture timestamp must use whole milliseconds.',
      );
    }
    record['timestampMs'] = ms.toInt();
    if (record['utcOffsetMinutes'] != null) {
      final offset = requireFinite(
        record['utcOffsetMinutes'],
        'UTC offset',
        min: -840,
        max: 840,
      );
      if (offset != offset.roundToDouble()) {
        throw const MileageException('UTC offset must use whole minutes.');
      }
      record['utcOffsetMinutes'] = offset.toInt();
    }
    if (record['type'] == 'fix') {
      record['latitude'] = requireFinite(
        record['latitude'],
        'Latitude',
        min: -90,
        max: 90,
      );
      record['longitude'] = requireFinite(
        record['longitude'],
        'Longitude',
        min: -180,
        max: 180,
      );
      if (record['accuracyMeters'] != null) {
        record['accuracyMeters'] = requireFinite(
          record['accuracyMeters'],
          'GPS accuracy',
          max: 100000,
        );
      }
      if (record['speedMetersPerSecond'] != null) {
        record['speedMetersPerSecond'] = requireFinite(
          record['speedMetersPerSecond'],
          'GPS speed',
          max: 1000,
        );
      }
    } else {
      record['event'] = requireText(record['event'], 'Capture event', max: 100);
      if (record['message'] != null) {
        record['message'] = requireText(
          record['message'],
          'Capture message',
          max: 1000,
        );
      }
      for (final key in ['gapStartTimestampMs', 'gapEndTimestampMs']) {
        if (record[key] != null) {
          final value = requireFinite(
            record[key],
            key,
            min: DateTime.utc(2000).millisecondsSinceEpoch.toDouble(),
            max: DateTime.utc(2101).millisecondsSinceEpoch.toDouble(),
          );
          if (value != value.roundToDouble()) {
            throw MileageException('$key must use whole milliseconds.');
          }
          record[key] = value.toInt();
        }
      }
    }
    // JSON encoding also rejects non-finite values in unexpected extra fields.
    _canonical(record);
    return record;
  }

  Future<IngestResult> ingestNativeRecord(Map<String, Object?> raw) async {
    final record = _validateNative(raw);
    final encoded = _canonical(record);
    final id = record['id'] as String, tripId = record['sessionId'] as String;
    final captured = DateTime.fromMillisecondsSinceEpoch(
      record['timestampMs'] as int,
      isUtc: true,
    );
    final result = await _database.transaction((tx) async {
      final previous = await tx.query(
        'native_records',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (previous.isNotEmpty) {
        if (previous.first['json'] != encoded) {
          throw const MileageException(
            'A capture ID was reused for different data. The conflicting record was not accepted.',
          );
        }
        return IngestResult.fromJson(
          _decode(previous.first['result'] as String),
          duplicate: true,
        );
      }
      final trip = await _trip(tx, tripId);
      IngestResult outcome;
      if (trip == null) {
        outcome = const IngestResult(ignoredReason: 'unknown_session');
      } else if (captured.isAfter(
        _now().toUtc().add(const Duration(minutes: 1)),
      )) {
        await _addGap(
          tx,
          trip,
          trip.startedAt,
          null,
          'The phone capture clock was inconsistent.',
          force: true,
        );
        outcome = const IngestResult(
          ignoredReason: 'future_timestamp',
          gapAdded: true,
        );
      } else if (record['type'] == 'event') {
        outcome = await _ingestEvent(tx, trip, record, captured);
      } else {
        outcome = await _ingestFix(tx, trip, record, captured);
      }
      await tx.insert('native_records', {
        'id': id,
        'trip_id': tripId,
        'captured_at': captured.millisecondsSinceEpoch,
        'json': encoded,
        'result': _canonical(outcome.toJson()),
      });
      return outcome;
    });
    _notify();
    return result;
  }

  String _capturedDay(Map<String, Object?> record, DateTime at) {
    final offset = record['utcOffsetMinutes'] as int?;
    return offset == null
        ? dateKey(at.toLocal())
        : dateKey(at.add(Duration(minutes: offset)));
  }

  Future<IngestResult> _ingestEvent(
    sql.DatabaseExecutor tx,
    Trip trip,
    Map<String, Object?> record,
    DateTime at,
  ) async {
    final event = record['event'] as String;
    if (trip.isDeleted) {
      return const IngestResult(ignoredReason: 'deleted_trip');
    }
    if (at.isBefore(trip.startedAt)) {
      return const IngestResult(ignoredReason: 'before_trip');
    }
    if (event == 'stopped') {
      if (trip.endedAt != null) {
        return const IngestResult(ignoredReason: 'already_stopped');
      }
      final ended = await _finishTrip(
        tx,
        trip,
        at,
        _capturedDay(record, at),
        action: 'native_stop',
      );
      return IngestResult(
        gapAdded: ended.unresolvedGapCount > trip.unresolvedGapCount,
      );
    }
    if (!trip.isActive) return const IngestResult(ignoredReason: 'closed_trip');
    final interruptions = {
      'interrupted',
      'permission_revoked',
      'location_unavailable',
      'storage_error',
      'gap',
    };
    if (interruptions.contains(event)) {
      final state = await _state(tx, trip.id);
      final lastAcceptedMs = state['lastAcceptedMs'] as int?;
      final trustedBoundary = lastAcceptedMs == null
          ? trip.startedAt
          : DateTime.fromMillisecondsSinceEpoch(lastAcceptedMs, isUtc: true);
      final endMs = record['gapEndTimestampMs'] as int?;
      final end = endMs == null
          ? at
          : DateTime.fromMillisecondsSinceEpoch(endMs, isUtc: true);
      final historical =
          lastAcceptedMs != null &&
          (end.isBefore(trustedBoundary) ||
              (endMs != null && end.isAtSameMomentAs(trustedBoundary)));
      final nativeStartMs = record['gapStartTimestampMs'] as int?;
      var start = nativeStartMs == null
          ? (historical ? end : trustedBoundary)
          : DateTime.fromMillisecondsSinceEpoch(nativeStartMs, isUtc: true);
      // Native heartbeat timestamps include poor-accuracy/outlier fixes that
      // this ledger has rejected. They cannot establish recovery or split one
      // ongoing loss of reliable GPS into many review intervals.
      if (!historical && trustedBoundary.isBefore(start)) {
        start = trustedBoundary;
      }
      int? recoveryFixMs;
      var startsAtFix = lastAcceptedMs != null && start == trustedBoundary;
      if (historical && event == 'gap') {
        final evidence = await _signalEvidence(tx, trip.id);
        recoveryFixMs = evidence.recoveryTime(start, end, _nativeSignalLoss);
        startsAtFix = evidence.fixes.containsKey(start.millisecondsSinceEpoch);
      }
      final added = await _addGap(
        tx,
        trip,
        start,
        end,
        'Capture interruption: $event.',
        force: true,
        startsAtFix: startsAtFix,
        recoveryFixMs: recoveryFixMs,
      );
      if (!historical) {
        // A delayed historical warning must not erase a recovered anchor.
        // Preserve the latest interruption boundary even if events arrive late.
        state.remove('anchorLatitude');
        state.remove('anchorLongitude');
        state.remove('anchorMs');
        if (end.millisecondsSinceEpoch >= (state['pendingJumpMs'] as int? ?? 0)) {
          state.remove('pendingJumpMs');
        }
        state['interruptedAtMs'] = math.max(
          state['interruptedAtMs'] as int? ?? end.millisecondsSinceEpoch,
          end.millisecondsSinceEpoch,
        );
        await _saveState(tx, trip.id, state);
      }
      return IngestResult(gapAdded: added);
    }
    // Started/resumed are evidence; actual distance begins at a valid fix.
    return IngestResult(
      ignoredReason: event == 'started' || event == 'resumed'
          ? null
          : 'informational_event',
    );
  }

  // A previously rejected position can corroborate a new baseline only after
  // another nearby-in-time fix agrees with it. Never count the relocation.
  Future<bool> _confirmsNewAnchor(
    sql.DatabaseExecutor tx,
    String tripId,
    int rejectedMs,
    int ms,
    double latitude,
    double longitude,
  ) async {
    final elapsedMs = ms - rejectedMs;
    if (elapsedMs <= 0 || elapsedMs > maximumGpsGap.inMilliseconds) return false;
    final rows = await tx.query(
      'native_records',
      columns: ['json', 'result'],
      where: 'trip_id = ? AND captured_at = ?',
      whereArgs: [tripId, rejectedMs],
      limit: 2,
    );
    if (rows.length != 1) return false;
    final row = rows.single;
    if (_decode(row['result'] as String)['ignoredReason'] != 'implausible_jump') {
      return false;
    }
    final previous = _decode(row['json'] as String);
    if (previous['type'] != 'fix') return false;
    final distance = haversineMeters(
      (previous['latitude'] as num).toDouble(),
      (previous['longitude'] as num).toDouble(),
      latitude,
      longitude,
    );
    return distance <= maximumDrivingMetersPerSecond * elapsedMs / 1000;
  }

  Future<IngestResult> _ingestFix(
    sql.DatabaseExecutor tx,
    Trip trip,
    Map<String, Object?> point,
    DateTime at,
  ) async {
    if (trip.source != TripSource.gps) {
      return const IngestResult(ignoredReason: 'manual_trip');
    }
    if (trip.isDeleted) {
      return const IngestResult(ignoredReason: 'deleted_trip');
    }
    if (!trip.isActive) return const IngestResult(ignoredReason: 'closed_trip');
    if (at.isBefore(trip.startedAt)) {
      return const IngestResult(ignoredReason: 'before_trip');
    }
    if (_now().toUtc().difference(at) > const Duration(days: 31)) {
      return const IngestResult(ignoredReason: 'capture_too_old');
    }
    final state = await _state(tx, trip.id), ms = at.millisecondsSinceEpoch;
    final previousMs = state['lastAcceptedMs'] as int?;
    if (previousMs != null && ms <= previousMs) {
      return const IngestResult(ignoredReason: 'out_of_order');
    }
    final interruptedMs = state['interruptedAtMs'] as int?;
    if (interruptedMs != null && ms < interruptedMs) {
      return const IngestResult(ignoredReason: 'before_interruption');
    }
    final accuracy = point['accuracyMeters'] as double?;
    if (accuracy == null) {
      return const IngestResult(ignoredReason: 'missing_accuracy');
    }
    if (accuracy > maximumGpsAccuracyMeters) {
      return const IngestResult(ignoredReason: 'poor_accuracy');
    }
    final latitude = point['latitude'] as double,
        longitude = point['longitude'] as double;
    final speed = point['speedMetersPerSecond'] as double?;
    final anchorLat = (state['anchorLatitude'] as num?)?.toDouble();
    final anchorLon = (state['anchorLongitude'] as num?)?.toDouble();
    final anchorMs = state['anchorMs'] as int?;
    final previous = previousMs == null
        ? trip.startedAt
        : DateTime.fromMillisecondsSinceEpoch(previousMs, isUtc: true);
    final elapsed = at.difference(previous);
    var gapAdded = false, step = 0.0, retainAnchor = false;
    final pendingJumpMs = state['pendingJumpMs'] as int?;
    if (elapsed > maximumGpsGap || interruptedMs != null) {
      final stillJumping =
          pendingJumpMs != null &&
          !await _confirmsNewAnchor(
            tx,
            trip.id,
            pendingJumpMs,
            ms,
            latitude,
            longitude,
          );
      gapAdded = await _addGap(
        tx,
        trip,
        previous,
        at,
        _missingFixes,
        startsAtFix: previousMs != null,
        force: interruptedMs != null,
        recoveryFixMs: previousMs != null && !stillJumping ? ms : null,
      );
      if (stillJumping) {
        state['pendingJumpMs'] = math.max(pendingJumpMs, ms);
        await _saveState(tx, trip.id, state);
        return IngestResult(ignoredReason: 'implausible_jump', gapAdded: gapAdded);
      }
    } else if (anchorLat != null && anchorLon != null && anchorMs != null) {
      final seconds = math.max(.001, (ms - anchorMs) / 1000);
      final distance = haversineMeters(
        anchorLat,
        anchorLon,
        latitude,
        longitude,
      );
      final implied = distance / seconds;
      final moving = speed != null ? speed >= .8 : implied >= 1;
      if (implied > maximumDrivingMetersPerSecond) {
        // The raw rejection is durable. Wait for recovery, a real outage, or
        // Stop before deciding whether any recording interval was lost.
        state['pendingJumpMs'] = math.max(pendingJumpMs ?? ms, ms);
        await _saveState(tx, trip.id, state);
        return const IngestResult(ignoredReason: 'implausible_jump');
      } else if (distance >= 3 && distance >= .6 * accuracy && moving) {
        step = distance;
      } else {
        retainAnchor = moving;
      }
    }
    if (pendingJumpMs != null && ms >= pendingJumpMs) {
      state.remove('pendingJumpMs');
    }
    state['lastAcceptedMs'] = ms;
    state['lastAccuracyMeters'] = accuracy;
    if (!retainAnchor) {
      state['anchorLatitude'] = latitude;
      state['anchorLongitude'] = longitude;
      state['anchorMs'] = ms;
    }
    state.remove('interruptedAtMs');
    await _saveState(tx, trip.id, state);
    var current = (await _trip(tx, trip.id))!;
    current = current.withValues({
      'gpsMeters': current.gpsMeters + step,
      'updatedAt': _now().toUtc().toIso8601String(),
      'reviewed': false,
    });
    await _saveTrip(tx, current);
    return IngestResult(counted: step > 0, gapAdded: gapAdded);
  }

  /// A consistent logical backup, including raw capture evidence and audit.
  /// Native pending records must be drained first by the UI when available.
  Future<Uint8List> exportBackup() async {
    final document = await _database.transaction((tx) async {
      // Use small aggregate results before loading JSON rows. The exporter and
      // importer must share limits: never offer a backup this version refuses
      // to restore. Stored UTF-8 bytes are a conservative lower bound; the final
      // encoded document is checked again for wrapper/metadata overhead.
      const tables = {
        'trips': 'trips',
        'records': 'native_records',
        'gaps': 'gaps',
        'audit': 'audit',
        'trackingStates': 'tracking_state',
      };
      var storedBytes = 0;
      for (final entry in tables.entries) {
        final valueBytes = entry.key == 'records'
            ? 'length(CAST(json AS BLOB)) + length(CAST(result AS BLOB))'
            : 'length(CAST(json AS BLOB))';
        final stats = (await tx.rawQuery(
          'SELECT COUNT(*) AS entries, COALESCE(SUM($valueBytes), 0) AS bytes '
          'FROM ${entry.value}',
        )).single;
        final maximum = maximumBackupEntries[entry.key]!;
        if ((stats['entries'] as num).toInt() > maximum) {
          throw MileageException(
            'Full backup exceeds this version\'s $maximum ${entry.key} limit. '
            'No backup file was created. Your saved log was not changed; '
            'keep it intact. PDF/CSV reports remain available.',
          );
        }
        storedBytes += (stats['bytes'] as num).toInt();
        if (storedBytes > maximumBackupBytes) {
          throw const MileageException(
            'Full backup exceeds this version\'s 100 MiB restore limit. '
            'No backup file was created. Your saved log was not changed; '
            'keep it intact. PDF/CSV reports remain available.',
          );
        }
      }
      final trips = await tx.query('trips', orderBy: 'started_at, id');
      final records = await tx.query(
        'native_records',
        orderBy: 'captured_at, id',
      );
      final gaps = await tx.query('gaps', orderBy: 'id');
      final audits = await tx.query('audit', orderBy: 'created_at, id');
      final states = await tx.query('tracking_state', orderBy: 'trip_id');
      return <String, Object?>{
        'format': 'miles-by-kc-backup',
        'schemaVersion': 1,
        'exportedAt': _now().toUtc().toIso8601String(),
        'settings': (await _settings(tx)).toJson(),
        'trips': trips.map((r) => _decode(r['json'] as String)).toList(),
        'records': records
            .map(
              (r) => {
                'record': _decode(r['json'] as String),
                'result': _decode(r['result'] as String),
              },
            )
            .toList(),
        'gaps': gaps.map((r) => _decode(r['json'] as String)).toList(),
        'audit': audits.map((r) => _decode(r['json'] as String)).toList(),
        'trackingStates': states
            .map(
              (r) => {
                'tripId': r['trip_id'],
                'state': _decode(r['json'] as String),
              },
            )
            .toList(),
      };
    });
    final bytes = Uint8List.fromList(utf8.encode(_canonical(document)));
    if (bytes.length > maximumBackupBytes) {
      throw const MileageException(
        'Full backup exceeds this version\'s 100 MiB restore limit. '
        'No backup file was created. Your saved log was not changed; '
        'keep it intact. PDF/CSV reports remain available.',
      );
    }
    return bytes;
  }

  List<Map<String, Object?>> _backupList(
    Map<String, Object?> document,
    String key,
    int maximum,
  ) {
    final value = document[key];
    if (value is! List || value.length > maximum) {
      throw MileageException('Backup $key is missing or too large.');
    }
    return value.map((v) => _map(v, 'Backup $key entry')).toList();
  }

  void _uniqueIds(Iterable<String> ids, String name) {
    final seen = <String>{};
    for (final id in ids) {
      if (!seen.add(id)) {
        throw MileageException('Backup contains a repeated $name ID.');
      }
    }
  }

  Map<String, Object?> _validatedAudit(Map<String, Object?> value) {
    requireId(value['id'], 'Audit ID');
    requireTimestamp(value['at'], 'Audit time');
    requireText(value['action'], 'Audit action', max: 100);
    final tripId = value['tripId'];
    if (tripId != null) requireId(tripId, 'Audit trip ID');
    for (final key in ['before', 'after']) {
      if (value[key] != null) {
        final trip = Trip.fromJson(_map(value[key]));
        if (trip.id != tripId) {
          throw const MileageException(
            'Audit entry refers to a different trip.',
          );
        }
      }
    }
    if (_canonical(value).length > 64 * 1024) {
      throw const MileageException('Audit entry is too large.');
    }
    return value;
  }

  Map<String, Object?> _validatedTrackingState(Map<String, Object?> value) {
    final state = Map<String, Object?>.from(value);
    for (final key in ['lastAcceptedMs', 'anchorMs', 'interruptedAtMs', 'pendingJumpMs']) {
      if (state[key] != null) {
        final number = requireFinite(
          state[key],
          key,
          min: DateTime.utc(2000).millisecondsSinceEpoch.toDouble(),
          max: DateTime.utc(2101).millisecondsSinceEpoch.toDouble(),
        );
        if (number != number.roundToDouble()) {
          throw MileageException('$key must use whole milliseconds.');
        }
        state[key] = number.toInt();
      }
    }
    final hasLat = state['anchorLatitude'] != null,
        hasLon = state['anchorLongitude'] != null;
    if (hasLat != hasLon || hasLat != (state['anchorMs'] != null)) {
      throw const MileageException('Tracking anchor is incomplete.');
    }
    if (hasLat) {
      state['anchorLatitude'] = requireFinite(
        state['anchorLatitude'],
        'Anchor latitude',
        min: -90,
        max: 90,
      );
      state['anchorLongitude'] = requireFinite(
        state['anchorLongitude'],
        'Anchor longitude',
        min: -180,
        max: 180,
      );
    }
    if (state['lastAccuracyMeters'] != null) {
      state['lastAccuracyMeters'] = requireFinite(
        state['lastAccuracyMeters'],
        'Last accuracy',
        max: 100000,
      );
    }
    if (state['anchorMs'] != null &&
        state['lastAcceptedMs'] != null &&
        (state['anchorMs'] as int) > (state['lastAcceptedMs'] as int)) {
      throw const MileageException(
        'Tracking anchor follows the latest GPS fix.',
      );
    }
    return state;
  }

  /// Validate every entity and reference before writing. Existing IDs are
  /// never overwritten; conflicting revisions are reported to the user.
  Future<ImportResult> importBackup(Uint8List bytes) async {
    if (bytes.length > maximumBackupBytes) {
      throw const MileageException('Backup exceeds the 100 MiB import limit.');
    }
    Map<String, Object?> document;
    try {
      document = _map(jsonDecode(utf8.decode(bytes)), 'Backup');
    } on FormatException {
      throw const MileageException(
        'This file is not a valid UTF-8 JSON backup.',
      );
    }
    if (document['format'] != 'miles-by-kc-backup' ||
        document['schemaVersion'] != 1) {
      throw const MileageException(
        'Unsupported backup format or version. No records were changed.',
      );
    }
    requireTimestamp(document['exportedAt'], 'Backup date');
    final importedSettings = DriverSettings.fromJson(
      _map(document['settings']),
    );
    final trips = _backupList(
      document,
      'trips',
      maximumBackupEntries['trips']!,
    ).map(Trip.fromJson).toList();
    final gaps = _backupList(
      document,
      'gaps',
      maximumBackupEntries['gaps']!,
    ).map(MileageGap.fromJson).toList();
    final audits = _backupList(
      document,
      'audit',
      maximumBackupEntries['audit']!,
    ).map(_validatedAudit).toList();
    final records =
        _backupList(document, 'records', maximumBackupEntries['records']!).map((
          entry,
        ) {
          final record = _validateNative(_map(entry['record']));
          final result = _map(entry['result']);
          for (final key in ['committed', 'duplicate', 'counted', 'gapAdded']) {
            if (result[key] is! bool) {
              throw const MileageException('Capture result flags are invalid.');
            }
          }
          if (result['committed'] != true) {
            throw const MileageException(
              'Backup contains an uncommitted capture.',
            );
          }
          if (result['ignoredReason'] != null) {
            requireText(
              result['ignoredReason'],
              'Capture result reason',
              max: 100,
            );
          }
          return <String, Object?>{'record': record, 'result': result};
        }).toList();
    final states =
        _backupList(
              document,
              'trackingStates',
              maximumBackupEntries['trackingStates']!,
            )
            .map(
              (entry) => <String, Object?>{
                'tripId': requireId(entry['tripId'], 'Tracking trip ID'),
                'state': _validatedTrackingState(_map(entry['state'])),
              },
            )
            .toList();
    _uniqueIds(trips.map((t) => t.id), 'trip');
    _uniqueIds(gaps.map((g) => g.id), 'gap');
    _uniqueIds(audits.map((a) => a['id'] as String), 'audit');
    _uniqueIds(
      records.map((r) => _map(r['record'])['id'] as String),
      'capture',
    );
    _uniqueIds(states.map((s) => s['tripId'] as String), 'tracking');
    final tripIds = trips.map((t) => t.id).toSet();
    if (trips.where((t) => t.isActive).length > 1) {
      throw const MileageException(
        'Backup contains more than one active trip.',
      );
    }
    for (final gap in gaps) {
      if (!tripIds.contains(gap.tripId)) {
        throw const MileageException('A GPS gap has no matching trip.');
      }
    }
    for (final audit in audits) {
      if (audit['tripId'] != null && !tripIds.contains(audit['tripId'])) {
        throw const MileageException('An audit entry has no matching trip.');
      }
    }
    for (final state in states) {
      if (!tripIds.contains(state['tripId'])) {
        throw const MileageException('Tracking state has no matching trip.');
      }
    }
    for (final trip in trips) {
      final actualGaps = gaps
          .where((g) => g.tripId == trip.id && g.isOpen)
          .length;
      if (actualGaps != trip.unresolvedGapCount) {
        throw const MileageException(
          'Backup GPS gap counts do not match their trip.',
        );
      }
      if (parseDateKey(
        trip.date,
      ).isAfter(parseDateKey(dateKey(_now().add(const Duration(days: 1)))))) {
        throw const MileageException(
          'Backup contains a trip dated in the future. Check the phone clock.',
        );
      }
    }
    // Unknown-session captures are intentionally exportable: they are retained
    // evidence after a native/database mismatch, never attributed to a trip.
    for (final entry in records) {
      final record = _map(entry['record']), result = _map(entry['result']);
      if (!tripIds.contains(record['sessionId']) &&
          result['ignoredReason'] != 'unknown_session') {
        throw const MileageException('A capture refers to a missing trip.');
      }
    }
    // Normalize older review decisions before conflict comparisons so importing
    // the same backup remains idempotent, including after an in-place upgrade.
    final tripsById = {for (final trip in trips) trip.id: trip};
    final evidence = <String, _SignalEvidence>{};
    for (final gap in gaps) {
      if (tripsById[gap.tripId]!.source == TripSource.gps &&
          (gap.isOpen || gap.status == GapStatus.resolved) &&
          (_signalReason(gap.reason) || gap.reason == _mixedInterruption)) {
        evidence.putIfAbsent(gap.tripId, _SignalEvidence.new);
      }
    }
    for (final entry in records) {
      final record = entry['record'] as Map<String, Object?>;
      evidence[record['sessionId']]?.add(
        record,
        entry['result'] as Map<String, Object?>,
      );
    }
    final countChanges = <String, int>{};
    final withdrawn = <String>{};
    for (var i = 0; i < gaps.length; i++) {
      final gap = gaps[i];
      var next = gap;
      if (gap.status == GapStatus.resolved) {
        next = gap.forReview(tripsById[gap.tripId]!);
        if (next.isOpen) withdrawn.add(gap.tripId);
      }
      final saved = evidence[gap.tripId];
      if (saved != null) next = _recoverFromEvidence(next, saved);
      gaps[i] = next;
      if (next.isOpen != gap.isOpen) {
        countChanges[gap.tripId] =
            (countChanges[gap.tripId] ?? 0) + (next.isOpen ? 1 : -1);
      }
    }
    for (var i = 0; i < trips.length; i++) {
      final trip = trips[i];
      final change = countChanges[trip.id] ?? 0;
      if (change != 0 || withdrawn.contains(trip.id)) {
        trips[i] = trip.withValues({
          'unresolvedGapCount': trip.unresolvedGapCount + change,
          'reviewed': trip.reviewed && !withdrawn.contains(trip.id),
        });
      }
    }
    final imported = await _database.transaction((tx) async {
      var addedTrips = 0,
          addedRecords = 0,
          addedGaps = 0,
          addedAudit = 0,
          skipped = 0;
      final conflicts = <String>[];
      final blockedTrips = <String>{}, newTrips = <String>{};
      final initiallyEmpty = (await tx.query('trips', limit: 1)).isEmpty;
      var active = await _active(tx);
      for (final trip in trips) {
        final existing = await _trip(tx, trip.id);
        if (existing != null) {
          skipped++;
          if (_canonical(existing.toJson()) != _canonical(trip.toJson())) {
            conflicts.add('Trip ${trip.id}: kept the current record.');
            blockedTrips.add(trip.id);
          }
          continue;
        }
        if (trip.isActive && active != null) {
          conflicts.add(
            'Active trip ${trip.id}: finish the current trip before importing this one.',
          );
          blockedTrips.add(trip.id);
          skipped++;
          continue;
        }
        await _saveTrip(tx, trip, insert: true);
        newTrips.add(trip.id);
        addedTrips++;
        if (trip.isActive) active = trip;
      }
      for (final entry in records) {
        final record = _map(entry['record']), result = _map(entry['result']);
        final id = record['id'] as String,
            tripId = record['sessionId'] as String;
        if (blockedTrips.contains(tripId)) {
          skipped++;
          continue;
        }
        final existing = await tx.query(
          'native_records',
          where: 'id = ?',
          whereArgs: [id],
        );
        if (existing.isNotEmpty) {
          skipped++;
          if (existing.first['json'] != _canonical(record)) {
            conflicts.add('Capture $id: kept the current evidence.');
          }
        } else {
          await tx.insert('native_records', {
            'id': id,
            'trip_id': tripId,
            'captured_at': record['timestampMs'],
            'json': _canonical(record),
            'result': _canonical(result),
          });
          addedRecords++;
        }
      }
      for (final gap in gaps) {
        if (blockedTrips.contains(gap.tripId)) {
          skipped++;
          continue;
        }
        final existing = await tx.query(
          'gaps',
          where: 'id = ?',
          whereArgs: [gap.id],
        );
        if (existing.isNotEmpty) {
          skipped++;
          if (existing.first['json'] != _canonical(gap.toJson())) {
            conflicts.add('GPS gap ${gap.id}: kept the current status.');
          }
        } else {
          await _saveGap(tx, gap);
          addedGaps++;
        }
      }
      for (final audit in audits) {
        if (blockedTrips.contains(audit['tripId'])) {
          skipped++;
          continue;
        }
        final existing = await tx.query(
          'audit',
          where: 'id = ?',
          whereArgs: [audit['id']],
        );
        if (existing.isNotEmpty) {
          skipped++;
          if (existing.first['json'] != _canonical(audit)) {
            conflicts.add('Audit ${audit['id']}: kept the current entry.');
          }
        } else {
          await tx.insert('audit', {
            'id': audit['id'],
            'trip_id': audit['tripId'],
            'created_at': requireTimestamp(
              audit['at'],
              'Audit time',
            ).millisecondsSinceEpoch,
            'json': _canonical(audit),
          });
          addedAudit++;
        }
      }
      for (final state in states) {
        if (newTrips.contains(state['tripId'])) {
          await _saveState(tx, state['tripId'] as String, _map(state['state']));
        }
      }
      // Imported gaps may conservatively add a review requirement to otherwise
      // identical existing records. A backup never clears an existing open gap.
      for (final trip in trips.where((t) => !blockedTrips.contains(t.id))) {
        final current = await _trip(tx, trip.id);
        if (current == null) continue;
        final open = (await _gaps(
          tx,
          tripId: trip.id,
        )).where((g) => g.isOpen).length;
        if (open != current.unresolvedGapCount) {
          await _saveTrip(
            tx,
            current.withValues({
              'unresolvedGapCount': open,
              'reviewed': open > 0 ? false : current.reviewed,
            }),
          );
        }
      }
      if (initiallyEmpty &&
          _canonical((await _settings(tx)).toJson()) ==
              _canonical(const DriverSettings().toJson())) {
        await tx.insert('settings', {
          'key': 'driver',
          'json': _canonical(importedSettings.toJson()),
        }, conflictAlgorithm: sql.ConflictAlgorithm.replace);
      }
      if (addedTrips + addedRecords + addedGaps + addedAudit > 0) {
        await _audit(
          tx,
          'backup_merged',
          detail: {
            'addedTrips': addedTrips,
            'addedRecords': addedRecords,
            'addedGaps': addedGaps,
            'addedAuditEntries': addedAudit,
            'conflicts': conflicts.length,
          },
        );
      }
      return ImportResult(
        addedTrips: addedTrips,
        addedRecords: addedRecords,
        addedGaps: addedGaps,
        addedAuditEntries: addedAudit,
        skippedExisting: skipped,
        conflicts: List.unmodifiable(conflicts),
      );
    });
    _notify();
    return imported;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _database.close();
    await _changes.close();
  }
}
