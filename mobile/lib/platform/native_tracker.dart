import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native capture is deliberately independent of Flutter's visible screen.
/// A record is acknowledged only after the application ledger commits it.
abstract interface class TrackerPlatform {
  Future<TrackerStatus> status();
  Future<TrackerStatus> requestPermission();
  Future<void> openSettings();
  Future<TrackerStatus> start(String sessionId);
  Future<TrackerStatus> stop({String? sessionId});
  Future<List<TrackerRecord>> readBatch({int limit = 200});
  Future<void> ack(List<String> ids);
}

class TrackerStatus {
  const TrackerStatus({
    this.permission = 'notDetermined',
    this.precise = false,
    this.locationEnabled = false,
    this.running = false,
    this.sessionId,
    this.lastFixTimestampMs,
    this.lastAccuracyMeters,
    this.lastSpeedMetersPerSecond,
    this.interruptionReason,
    this.pendingCount = 0,
    this.supportsBackground = false,
    this.requiresExplicitResume = false,
    this.notificationsEnabled = true,
    this.platform = 'unsupported',
  });

  final String permission;
  final bool precise;
  final bool locationEnabled;
  final bool running;
  final String? sessionId;
  final int? lastFixTimestampMs;
  final double? lastAccuracyMeters;
  final double? lastSpeedMetersPerSecond;
  final String? interruptionReason;
  final int pendingCount;
  final bool supportsBackground;
  final bool requiresExplicitResume;
  final bool notificationsEnabled;
  final String platform;

  factory TrackerStatus.fromMap(Map<String, dynamic> map) => TrackerStatus(
    permission: map['permission'] as String? ?? 'notDetermined',
    precise: map['precise'] == true,
    locationEnabled: map['locationEnabled'] == true,
    running: map['running'] == true,
    sessionId: map['sessionId'] as String?,
    lastFixTimestampMs: (map['lastFixTimestampMs'] as num?)?.toInt(),
    lastAccuracyMeters: (map['lastAccuracyMeters'] as num?)?.toDouble(),
    lastSpeedMetersPerSecond: (map['lastSpeedMetersPerSecond'] as num?)
        ?.toDouble(),
    interruptionReason: map['interruptionReason'] as String?,
    pendingCount: (map['pendingCount'] as num?)?.toInt() ?? 0,
    supportsBackground: map['supportsBackground'] == true,
    requiresExplicitResume: map['requiresExplicitResume'] == true,
    notificationsEnabled: map['notificationsEnabled'] != false,
    platform: map['platform'] as String? ?? 'unsupported',
  );
}

class TrackerRecord {
  const TrackerRecord({
    required this.id,
    required this.sessionId,
    required this.type,
    required this.timestampMs,
    this.utcOffsetMinutes,
    this.latitude,
    this.longitude,
    this.accuracyMeters,
    this.speedMetersPerSecond,
    this.event,
    this.message,
    this.gapStartTimestampMs,
    this.gapEndTimestampMs,
  });

  final String id;
  final String sessionId;
  final String type;
  final int timestampMs;
  final int? utcOffsetMinutes;
  final double? latitude;
  final double? longitude;
  final double? accuracyMeters;
  final double? speedMetersPerSecond;
  final String? event;
  final String? message;
  final int? gapStartTimestampMs;
  final int? gapEndTimestampMs;

  bool get isFix => type == 'fix';
  bool get isEvent => type == 'event';

  factory TrackerRecord.fromMap(Map<String, dynamic> map) {
    final id = map['id'];
    final sessionId = map['sessionId'];
    final type = map['type'];
    final stamp = map['timestampMs'];
    if (id is! String ||
        id.isEmpty ||
        sessionId is! String ||
        sessionId.isEmpty ||
        (type != 'fix' && type != 'event') ||
        stamp is! num ||
        !stamp.isFinite) {
      throw const FormatException(
        'Invalid native tracker record; not acknowledged.',
      );
    }
    return TrackerRecord(
      id: id,
      sessionId: sessionId,
      type: type as String,
      timestampMs: stamp.toInt(),
      utcOffsetMinutes: (map['utcOffsetMinutes'] as num?)?.toInt(),
      latitude: (map['latitude'] as num?)?.toDouble(),
      longitude: (map['longitude'] as num?)?.toDouble(),
      accuracyMeters: (map['accuracyMeters'] as num?)?.toDouble(),
      speedMetersPerSecond: (map['speedMetersPerSecond'] as num?)?.toDouble(),
      event: map['event'] as String?,
      message: map['message'] as String?,
      gapStartTimestampMs: (map['gapStartTimestampMs'] as num?)?.toInt(),
      gapEndTimestampMs: (map['gapEndTimestampMs'] as num?)?.toInt(),
    );
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'sessionId': sessionId,
    'type': type,
    'timestampMs': timestampMs,
    if (utcOffsetMinutes != null) 'utcOffsetMinutes': utcOffsetMinutes,
    if (latitude != null) 'latitude': latitude,
    if (longitude != null) 'longitude': longitude,
    if (accuracyMeters != null) 'accuracyMeters': accuracyMeters,
    if (speedMetersPerSecond != null)
      'speedMetersPerSecond': speedMetersPerSecond,
    if (event != null) 'event': event,
    if (message != null) 'message': message,
    if (gapStartTimestampMs != null) 'gapStartTimestampMs': gapStartTimestampMs,
    if (gapEndTimestampMs != null) 'gapEndTimestampMs': gapEndTimestampMs,
  };

  Map<String, Object?> toJson() => toMap();
}

class NativeTracker implements TrackerPlatform {
  const NativeTracker({
    this.channel = const MethodChannel('com.kcmrshll9.milesbykc/tracker'),
  });

  final MethodChannel channel;

  Future<TrackerStatus> _statusCall(
    String method, [
    Map<String, Object?>? args,
  ]) async {
    final value = await channel.invokeMapMethod<String, dynamic>(method, args);
    if (value == null) throw StateError('Native tracking returned no status.');
    return TrackerStatus.fromMap(value);
  }

  @override
  Future<TrackerStatus> status() async {
    final isPhone = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    try {
      final result = await _statusCall('status');
      if (isPhone && result.platform == 'unsupported') {
        throw StateError('The phone recorder returned an unknown platform.');
      }
      return result;
    } on MissingPluginException {
      if (isPhone) {
        throw StateError('The phone recorder is unavailable. Please retry.');
      }
      return const TrackerStatus(
        interruptionReason:
            'Native location tracking needs an Android or iPhone build.',
      );
    }
  }

  @override
  Future<TrackerStatus> requestPermission() => _statusCall('requestPermission');

  @override
  Future<void> openSettings() => channel.invokeMethod<void>('openSettings');

  @override
  Future<TrackerStatus> start(String sessionId) =>
      _statusCall('start', {'sessionId': sessionId});

  @override
  Future<TrackerStatus> stop({String? sessionId}) =>
      _statusCall('stop', {'sessionId': sessionId});

  @override
  Future<List<TrackerRecord>> readBatch({int limit = 200}) async {
    if (limit < 1 || limit > 1000) throw ArgumentError.value(limit, 'limit');
    final rows = await channel.invokeListMethod<dynamic>('readBatch', {
      'limit': limit,
    });
    if (rows == null) throw StateError('Native spool returned no batch.');
    return rows
        .map(
          (row) => TrackerRecord.fromMap(Map<String, dynamic>.from(row as Map)),
        )
        .toList(growable: false);
  }

  @override
  Future<void> ack(List<String> ids) async {
    if (ids.length > 1000 || ids.any((id) => id.isEmpty)) {
      throw ArgumentError('Acknowledge at most 1,000 nonempty record IDs.');
    }
    await channel.invokeMethod<void>('ack', {'ids': ids});
  }
}
