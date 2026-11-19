import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:miles_by_kc/platform/native_tracker.dart';

// Real platform channels only. Run on a dedicated emulator/simulator with
// location (and Android notifications) pregranted externally. Feed location
// through adb emu geo fix / simctl location; there is no production test injector.
//
// Two launches, preserving app data:
//   NATIVE_TEST_PHASE=capture, NATIVE_TEST_SESSION=<unique CI token>
//   Force-stop/terminate the process, then:
//   NATIVE_TEST_PHASE=recover, NATIVE_TEST_SESSION=<same token>
// Capture intentionally leaves a second recording open for the forced process
// death. The recover phase must observe interruption, never automatic recording.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const tracker = NativeTracker();
  final phase = Platform.environment['MILES_SIMULATOR_PHASE'] ??
      const String.fromEnvironment('NATIVE_TEST_PHASE', defaultValue: 'smoke');
  const session = String.fromEnvironment(
    'NATIVE_TEST_SESSION',
    defaultValue: 'native-channel-smoke',
  );

  // simctl relaunches one installation after terminating the capture process.
  // Publish the binding's final assertion result atomically for the host.
  final resultPath = Platform.environment['MILES_SIMULATOR_RESULT'];
  if (Platform.isIOS && resultPath != null) {
    unawaited(binding.allTestsPassed.future.then((passed) {
      final temporary = File('$resultPath.tmp');
      temporary.writeAsStringSync(jsonEncode({
        'passed': passed,
        'pid': pid,
        'phase': phase,
        'session': session,
        'data': binding.reportData,
        'failures': binding.failureMethodsDetails.map((e) => e.details).toList(),
      }), flush: true);
      temporary.renameSync(resultPath);
    }));
  }

  testWidgets('real native recording and durable spool ($phase)', (
    tester,
  ) async {
    expect(['smoke', 'capture', 'recover'], contains(phase));
    expect(session.isNotEmpty && session.length <= 100, isTrue);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('Native recorder integration test')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      final initial = await tracker.status();
      _expectReady(initial);
      final rows = phase == 'recover'
          ? await _recover(tracker, session, initial)
          : await _capture(
              tracker,
              session,
              initial,
              leaveForRecovery: phase == 'capture',
            );
      binding.reportData = {
        'phase': phase,
        'sessionId': session,
        'platform': initial.platform,
        'recordCount': rows.length,
        'fixCount': rows.where((row) => row.isFix).length,
        'recordIds': rows.map((row) => row.id).toList(),
      };
    });
  }, timeout: const Timeout(Duration(minutes: 3)));
}

void _expectReady(TrackerStatus status) {
  expect(
    ['android', 'ios'],
    contains(status.platform),
    reason: 'A native device build is required.',
  );
  expect(status.supportsBackground, isTrue);
  expect(
    status.permission,
    'granted',
    reason:
        'Pregrant location externally; this test never opens permission prompts.',
  );
  expect(
    status.precise,
    isTrue,
    reason: 'Grant precise location on the dedicated test device.',
  );
  expect(status.locationEnabled, isTrue);
  if (status.platform == 'android') {
    expect(
      status.notificationsEnabled,
      isTrue,
      reason:
          'Pregrant POST_NOTIFICATIONS so the persistent Stop action is visible.',
    );
  }
}

Future<List<TrackerRecord>> _capture(
  NativeTracker tracker,
  String session,
  TrackerStatus initial, {
  required bool leaveForRecovery,
}) async {
  expect(
    initial.running,
    isFalse,
    reason: 'Launching the app must not begin location access.',
  );
  expect(
    initial.sessionId,
    isNull,
    reason: 'Use an isolated test installation, with no personal shift open.',
  );
  expect(
    initial.pendingCount,
    0,
    reason:
        'The capture phase needs a clean test spool; it does not erase other records.',
  );
  final interruptedSession = '$session-interrupted';
  var preserveRunningSession = false;
  try {
    final beforeStart = DateTime.now().millisecondsSinceEpoch;
    final started = await tracker.start(session);
    expect(started.running, isTrue);
    expect(started.sessionId, session);
    await expectLater(
      tracker.stop(sessionId: '$session-wrong'),
      throwsA(isA<PlatformException>()),
    );
    final afterRejectedStop = await tracker.status();
    expect(afterRejectedStop.running, isTrue);
    expect(afterRejectedStop.sessionId, session);
    await expectLater(
      tracker.start('$session-other'),
      throwsA(isA<PlatformException>()),
    );
    expect((await tracker.status()).sessionId, session);

    final fix = await _waitForFix(tracker, session, after: beforeStart);
    _expectFix(fix);
    final live = await tracker.status();
    expect(live.lastFixTimestampMs, greaterThanOrEqualTo(fix.timestampMs));
    expect(live.running, isTrue);
    final stopped = await tracker.stop(sessionId: session);
    expect(stopped.running, isFalse);
    expect(stopped.sessionId, isNull);
    final completed = await _ownedRecords(tracker, {session});
    _expectCompleted(completed, session);
    await _expectStableReads(tracker, {session}, completed);

    if (leaveForRecovery) {
      final secondStart = DateTime.now().millisecondsSinceEpoch;
      expect((await tracker.start(interruptedSession)).running, isTrue);
      _expectFix(
        await _waitForFix(tracker, interruptedSession, after: secondStart),
      );
      // The host now terminates the process. A successful first phase must not
      // stop or acknowledge this evidence before the second process opens it.
      final pending = await _ownedRecords(tracker, {
        session,
        interruptedSession,
      });
      preserveRunningSession = true;
      return pending;
    }

    await _expectExactAcknowledgement(tracker, {session}, completed);
    expect((await tracker.status()).running, isFalse);
    return completed;
  } finally {
    if (!preserveRunningSession) {
      await _stopOnlyOwnedSession(tracker, {session, interruptedSession});
    }
  }
}

Future<List<TrackerRecord>> _recover(
  NativeTracker tracker,
  String session,
  TrackerStatus initial,
) async {
  final reopenedAt = DateTime.now().millisecondsSinceEpoch;
  final interruptedSession = '$session-interrupted';
  final owned = {session, interruptedSession};
  expect(
    initial.running,
    isFalse,
    reason:
        'The host must terminate the capture process; launch must not resume GPS.',
  );
  expect(initial.sessionId, interruptedSession);
  expect(initial.requiresExplicitResume, isTrue);
  expect(initial.interruptionReason, isNotEmpty);

  try {
    final persisted = await _ownedRecords(tracker, owned);
    _expectCompleted(persisted, session);
    final interruptedRows = persisted
        .where((row) => row.sessionId == interruptedSession)
        .toList();
    expect(interruptedRows.any((row) => row.event == 'interrupted'), isTrue);
    final oldFixes = interruptedRows.where((row) => row.isFix).toList();
    expect(
      oldFixes,
      isNotEmpty,
      reason: 'An unacknowledged native fix must survive a new process.',
    );
    for (final fix in oldFixes) {
      _expectFix(fix);
      expect(
        fix.timestampMs,
        lessThan(reopenedAt),
        reason: 'Replay must preserve the original capture time.',
      );
    }
    await _expectStableReads(tracker, owned, persisted);

    await expectLater(
      tracker.stop(sessionId: '$session-wrong'),
      throwsA(isA<PlatformException>()),
    );
    expect((await tracker.status()).sessionId, interruptedSession);
    final resumedAt = DateTime.now().millisecondsSinceEpoch;
    final resumed = await tracker.start(interruptedSession);
    expect(resumed.running, isTrue);
    expect(resumed.requiresExplicitResume, isFalse);
    _expectFix(
      await _waitForFix(tracker, interruptedSession, after: resumedAt),
    );
    final stopped = await tracker.stop(sessionId: interruptedSession);
    expect(stopped.running, isFalse);
    expect(stopped.sessionId, isNull);
    final complete = await _ownedRecords(tracker, owned);
    expect(
      complete.any(
        (row) => row.sessionId == interruptedSession && row.event == 'resumed',
      ),
      isTrue,
    );
    _expectCompleted(complete, interruptedSession);
    await _expectExactAcknowledgement(tracker, owned, complete);
    return complete;
  } finally {
    await _stopOnlyOwnedSession(tracker, owned);
  }
}

Future<TrackerRecord> _waitForFix(
  NativeTracker tracker,
  String session, {
  required int after,
}) async {
  final waitStartedAt = DateTime.now();
  final deadline = waitStartedAt.add(const Duration(seconds: 50));
  final elapsed = Stopwatch()..start();
  List<TrackerRecord> lastRows = const [];
  TrackerStatus? lastStatus;
  int? lastPollAtMs;
  while (DateTime.now().isBefore(deadline)) {
    final rows = await _ownedRecords(tracker, {session});
    lastRows = rows;
    final fresh = rows
        .where((row) => row.isFix && row.timestampMs >= after)
        .toList();
    if (fresh.isNotEmpty) return fresh.last;
    final status = await tracker.status();
    lastStatus = status;
    lastPollAtMs = DateTime.now().millisecondsSinceEpoch;
    expect(
      status.running,
      isTrue,
      reason:
          status.interruptionReason ?? 'Native capture unexpectedly stopped.',
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  elapsed.stop();
  final deviceNowMs = DateTime.now().millisecondsSinceEpoch;
  final diagnostics = jsonEncode(
    _fixTimeoutContext(
      session: session,
      after: after,
      waitStartedAtMs: waitStartedAt.millisecondsSinceEpoch,
      deviceNowMs: deviceNowMs,
      monotonicElapsedMs: elapsed.elapsedMilliseconds,
      lastPollAtMs: lastPollAtMs,
      lastStatus: lastStatus,
      rows: lastRows,
    ),
  );
  throw TimeoutException(
    'No native GPS fix arrived. Feed simulator/emulator location during both phases. '
    'Native fix timeout context: $diagnostics',
  );
}

// Failure evidence only: this never requests, changes, acknowledges, or invents
// a location. Keep the original timestamps and cap samples/strings in CI logs.
Map<String, Object?> _fixTimeoutContext({
  required String session,
  required int after,
  required int waitStartedAtMs,
  required int deviceNowMs,
  required int monotonicElapsedMs,
  required int? lastPollAtMs,
  required TrackerStatus? lastStatus,
  required List<TrackerRecord> rows,
}) {
  final types = <String, int>{};
  final events = <String, int>{};
  var otherEventCount = 0;
  int? earliestStamp;
  int? latestStamp;
  int? latestFixStamp;
  var freshFixCount = 0;
  for (final row in rows) {
    types.update(row.type, (count) => count + 1, ifAbsent: () => 1);
    if (row.isEvent) {
      final event = _diagnosticText(row.event, 64) ?? '(missing)';
      if (events.containsKey(event) || events.length < 8) {
        events.update(event, (count) => count + 1, ifAbsent: () => 1);
      } else {
        otherEventCount++;
      }
    }
    if (earliestStamp == null || row.timestampMs < earliestStamp) {
      earliestStamp = row.timestampMs;
    }
    if (latestStamp == null || row.timestampMs > latestStamp) {
      latestStamp = row.timestampMs;
    }
    if (row.isFix) {
      if (latestFixStamp == null || row.timestampMs > latestFixStamp) {
        latestFixStamp = row.timestampMs;
      }
      if (row.timestampMs >= after) freshFixCount++;
    }
  }
  final sampleStart = rows.length > 8 ? rows.length - 8 : 0;
  return {
    'schemaVersion': 1,
    'sessionId': session,
    'timeoutSeconds': 50,
    'expectedAfterMs': after,
    'deviceNowMs': deviceNowMs,
    'expectedCutoffAgeMs': deviceNowMs - after,
    'waitStartedAtMs': waitStartedAtMs,
    'wallElapsedMs': deviceNowMs - waitStartedAtMs,
    'monotonicElapsedMs': monotonicElapsedMs,
    'lastPollAtMs': lastPollAtMs,
    'lastNativeStatus': lastStatus == null
        ? null
        : {
            'platform': lastStatus.platform,
            'permission': lastStatus.permission,
            'precise': lastStatus.precise,
            'locationEnabled': lastStatus.locationEnabled,
            'notificationsEnabled': lastStatus.notificationsEnabled,
            'running': lastStatus.running,
            'sessionId': lastStatus.sessionId,
            'lastFixTimestampMs': lastStatus.lastFixTimestampMs,
            'lastAccuracyMeters': lastStatus.lastAccuracyMeters,
            'lastSpeedMetersPerSecond': lastStatus.lastSpeedMetersPerSecond,
            'pendingCount': lastStatus.pendingCount,
            'supportsBackground': lastStatus.supportsBackground,
            'requiresExplicitResume': lastStatus.requiresExplicitResume,
            'interruptionReason': _diagnosticText(
              lastStatus.interruptionReason,
              240,
            ),
          },
    'ownedRecords': {
      'count': rows.length,
      'typeCounts': types,
      'eventCounts': events,
      'otherEventCount': otherEventCount,
      'earliestTimestampMs': earliestStamp,
      'latestTimestampMs': latestStamp,
      'latestFixTimestampMs': latestFixStamp,
      'latestFixMinusCutoffMs': latestFixStamp == null
          ? null
          : latestFixStamp - after,
      'freshFixCount': freshFixCount,
      'omittedSampleCount': sampleStart,
      'recentSamples': [
        for (final row in rows.skip(sampleStart))
          {
            'type': row.type,
            if (row.isEvent) 'event': _diagnosticText(row.event, 64),
            'timestampMs': row.timestampMs,
            'timestampMinusCutoffMs': row.timestampMs - after,
          },
      ],
    },
  };
}

String? _diagnosticText(String? value, int limit) {
  if (value == null || value.length <= limit) return value;
  return '${String.fromCharCodes(value.runes.take(limit))}…';
}

void _expectFix(TrackerRecord fix) {
  expect(fix.id, isNotEmpty);
  expect(fix.timestampMs, greaterThan(0));
  expect(fix.latitude, inInclusiveRange(-90, 90));
  expect(fix.longitude, inInclusiveRange(-180, 180));
  expect(
    fix.accuracyMeters,
    isNotNull,
    reason: 'Use a simulator fixture with valid horizontal accuracy.',
  );
  expect(fix.accuracyMeters, greaterThanOrEqualTo(0));
  expect(fix.utcOffsetMinutes, inInclusiveRange(-14 * 60, 14 * 60));
}

void _expectCompleted(List<TrackerRecord> rows, String session) {
  final own = rows.where((row) => row.sessionId == session).toList();
  expect(own.any((row) => row.event == 'started'), isTrue);
  expect(own.any((row) => row.isFix), isTrue);
  final stop = own.where((row) => row.event == 'stopped').single;
  expect(stop.utcOffsetMinutes, inInclusiveRange(-14 * 60, 14 * 60));
  for (final fix in own.where((row) => row.isFix)) {
    expect(fix.timestampMs, lessThanOrEqualTo(stop.timestampMs));
  }
}

Future<List<TrackerRecord>> _ownedRecords(
  NativeTracker tracker,
  Set<String> sessions,
) async {
  final rows = await tracker.readBatch(limit: 1000);
  expect(
    rows.length,
    lessThan(1000),
    reason:
        'Use a dedicated test spool so the tested records fit in a complete batch.',
  );
  expect(
    rows.map((row) => row.id).toSet().length,
    rows.length,
    reason: 'Native IDs must be unique and stable.',
  );
  return rows.where((row) => sessions.contains(row.sessionId)).toList();
}

Future<void> _expectStableReads(
  NativeTracker tracker,
  Set<String> sessions,
  List<TrackerRecord> expected,
) async {
  // A fresh Dart wrapper still reads the same native database; read never acks.
  const anotherWrapper = NativeTracker();
  final repeated = await _ownedRecords(anotherWrapper, sessions);
  expect(
    repeated.map((row) => row.toMap()).toList(),
    expected.map((row) => row.toMap()).toList(),
  );
  expect(
    (await tracker.status()).pendingCount,
    greaterThanOrEqualTo(expected.length),
  );
}

Future<void> _expectExactAcknowledgement(
  NativeTracker tracker,
  Set<String> sessions,
  List<TrackerRecord> rows,
) async {
  expect(rows.length, greaterThan(1));
  final retained = rows.last;
  final acknowledged = rows.take(rows.length - 1).map((row) => row.id).toList();
  await tracker.ack(acknowledged);
  final remaining = await _ownedRecords(tracker, sessions);
  expect(remaining.map((row) => row.id).toList(), [retained.id]);
  expect(remaining.single.toMap(), retained.toMap());
  await tracker.ack(
    acknowledged,
  ); // Retry is harmless and cannot delete others.
  expect((await _ownedRecords(tracker, sessions)).single.id, retained.id);
  await tracker.ack([retained.id]);
  expect(await _ownedRecords(tracker, sessions), isEmpty);
}

Future<void> _stopOnlyOwnedSession(
  NativeTracker tracker,
  Set<String> sessions,
) async {
  // Failure cleanup never stops an unrelated session and never deletes evidence.
  final status = await tracker.status();
  if (sessions.contains(status.sessionId)) {
    await tracker.stop(sessionId: status.sessionId);
  }
}
