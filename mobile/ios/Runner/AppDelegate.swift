import Flutter
import UIKit
import CoreLocation
import SQLite3
import CryptoKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    private var tracker: MilesNativeTracker?
    private var storagePreparationError: String?

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Establish the local-only storage boundary before Dart opens its ledger.
        // Metadata changes preserve existing database contents and file paths.
        do { try prepareLocalDataStorage() }
        catch { storagePreparationError = "Could not prepare private local storage: \(error.localizedDescription)" }
        // Launching the process never starts location recording.
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        tracker = MilesNativeTracker(messenger: engineBridge.applicationRegistrar.messenger(),
                                     preparationError: storagePreparationError)
    }
}

private let spoolTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private let trackingGapMilliseconds: Int64 = 30_000
private func nowMilliseconds() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
private func offsetMinutes(_ timestamp: Int64) -> Int {
    TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: Double(timestamp) / 1000)) / 60
}

private struct SpoolFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The app deliberately uses explicit user exports rather than automatic cloud backup.
/// Excluding parent directories also covers SQLite sidecars created after launch.
private func prepareLocalDataStorage() throws {
    let manager = FileManager.default
    let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    for directory in [FileManager.SearchPathDirectory.documentDirectory, .applicationSupportDirectory] {
        var folder = try manager.url(for: directory, in: .userDomainMask,
                                     appropriateFor: nil, create: true)
        try manager.setAttributes(protection, ofItemAtPath: folder.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        for suffix in ["", "-wal", "-shm"] {
            let ledger = folder.appendingPathComponent("miles_by_kc.db" + suffix).path
            if manager.fileExists(atPath: ledger) {
                try manager.setAttributes(protection, ofItemAtPath: ledger)
            }
        }
    }
}

/// Native durable outbox; no Flutter engine is needed while Core Location writes.
/// Kept in this source file so a generated Runner project already compiles it.
private final class MilesNativeSpool {
    private var database: OpaquePointer?
    private let queue = DispatchQueue(label: "com.kcmrshll9.milesbykc.native-spool")

    init() throws {
        let manager = FileManager.default
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: true)
        var folder = support.appendingPathComponent("NativeLocationSpool", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                  ofItemAtPath: folder.path)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let file = folder.appendingPathComponent("spool.sqlite").path
        for suffix in ["", "-wal", "-shm"] where manager.fileExists(atPath: file + suffix) {
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                      ofItemAtPath: file + suffix)
        }
        guard sqlite3_open_v2(file, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if database != nil { sqlite3_close(database); database = nil }
            throw SpoolFailure(message: "Could not open the private location spool. Existing files were preserved.")
        }
        do {
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=FULL")
            try execute("PRAGMA busy_timeout=5000")
            try execute("CREATE TABLE IF NOT EXISTS records(seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, payload TEXT NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
            // SQLite sidecar files must stay writable while an already-unlocked phone locks.
            for suffix in ["", "-wal", "-shm"] where manager.fileExists(atPath: file + suffix) {
                try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                          ofItemAtPath: file + suffix)
            }
        } catch { sqlite3_close(database); database = nil; throw error }
    }

    deinit { sqlite3_close(database) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw SpoolFailure(message: "The location spool could not be written. Free storage and protect existing records.")
        }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        var value: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &value, nil) == SQLITE_OK, let value = value else {
            throw SpoolFailure(message: "Could not access the native location spool.")
        }
        return value
    }

    private func bind(_ text: String, to statement: OpaquePointer, at index: Int32) throws {
        let result = text.withCString { sqlite3_bind_text(statement, index, $0, -1, spoolTransient) }
        guard result == SQLITE_OK else { throw SpoolFailure(message: "Could not prepare a location record.") }
    }

    private func meta(_ key: String) throws -> String? {
        let query = try statement("SELECT value FROM metadata WHERE key=?")
        defer { sqlite3_finalize(query) }
        try bind(key, to: query, at: 1)
        let result = sqlite3_step(query)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW, let text = sqlite3_column_text(query, 0) else { throw SpoolFailure(message: "Could not read recording state.") }
        return String(cString: text)
    }

    private func put(_ key: String, _ value: String?) throws {
        let query = try statement(value == nil ? "DELETE FROM metadata WHERE key=?" : "INSERT OR REPLACE INTO metadata(key,value) VALUES(?,?)")
        defer { sqlite3_finalize(query) }
        try bind(key, to: query, at: 1)
        if let value = value { try bind(value, to: query, at: 2) }
        guard sqlite3_step(query) == SQLITE_DONE else { throw SpoolFailure(message: "Could not save recording state.") }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do { let result = try body(); try execute("COMMIT"); return result }
        catch { try? execute("ROLLBACK"); throw error }
    }

    func value(_ key: String) throws -> String? { try queue.sync { try meta(key) } }

    private func append(_ record: [String: Any]) throws -> Bool {
        guard let id = record["id"] as? String,
              let payload = String(data: try JSONSerialization.data(withJSONObject: record), encoding: .utf8) else {
            throw SpoolFailure(message: "Invalid location record; recording paused.")
        }
        let query = try statement("INSERT OR IGNORE INTO records(id,payload) VALUES(?,?)")
        defer { sqlite3_finalize(query) }
        try bind(id, to: query, at: 1); try bind(payload, to: query, at: 2)
        guard sqlite3_step(query) == SQLITE_DONE else { throw SpoolFailure(message: "A location fix could not be saved.") }
        return sqlite3_changes(database) == 1
    }

    private func event(session: String, name: String, timestamp: Int64, message: String,
                       gapStart: Int64? = nil, gapEnd: Int64? = nil) throws {
        var record: [String: Any] = ["id": UUID().uuidString, "sessionId": session, "type": "event",
            "timestampMs": timestamp, "utcOffsetMinutes": offsetMinutes(timestamp), "event": name, "message": message]
        if let start = gapStart { record["gapStartTimestampMs"] = start }
        if let end = gapEnd { record["gapEndTimestampMs"] = end }
        guard try append(record) else { throw SpoolFailure(message: "A tracking event could not be saved.") }
    }

    private func gap(session: String, start: Int64, end: Int64) throws {
        let covered = Int64(try meta("gap_recorded_through") ?? "") ?? start
        let uncoveredStart = max(start, covered)
        if end - uncoveredStart > trackingGapMilliseconds {
            try event(session: session, name: "gap", timestamp: end,
                      message: "GPS readings were unavailable during this interval.", gapStart: uncoveredStart, gapEnd: end)
            try put("gap_recorded_through", String(end))
        }
    }

    func begin(session: String, timestamp: Int64) throws {
        try queue.sync { try transaction {
            let previous = try meta("session_id")
            guard previous == nil || previous == session else { throw SpoolFailure(message: "A different session is still open. Stop or resume it first.") }
            let resumed = previous == session
            if resumed {
                let savedLast = try meta("last_fix_ms")
                let savedSegment = try meta("segment_started_ms")
                let last = Int64(savedLast ?? "") ?? Int64(savedSegment ?? "") ?? timestamp
                try gap(session: session, start: last, end: timestamp)
            } else {
                try put("session_started_ms", String(timestamp)); try put("last_fix_ms", nil)
                try put("gap_recorded_through", String(timestamp))
                try put("last_accuracy", nil); try put("last_speed", nil)
            }
            try put("session_id", session); try put("phase", "running")
            try put("segment_started_ms", String(timestamp)); try put("reason", nil)
            try event(session: session, name: resumed ? "resumed" : "started", timestamp: timestamp,
                      message: resumed ? "The driver explicitly resumed native recording." : "The driver started native recording.")
        } }
    }

    func reconcile(actualRunning: Bool, timestamp: Int64) throws {
        let phase = try value("phase")
        if !actualRunning && phase == "running" {
            try interrupt(name: "interrupted", reason: "The recording process stopped. Review the interruption and explicitly resume.", timestamp: timestamp)
        }
    }

    func interrupt(name: String, reason: String, timestamp: Int64) throws {
        try queue.sync { try transaction {
            guard let session = try meta("session_id") else { return }
            if try meta("phase") != "interrupted" {
                let savedLast = try meta("last_fix_ms")
                let savedSegment = try meta("segment_started_ms")
                let last = Int64(savedLast ?? "") ?? Int64(savedSegment ?? "") ?? timestamp
                try gap(session: session, start: last, end: timestamp)
                try event(session: session, name: name, timestamp: timestamp, message: reason)
            }
            try put("phase", "interrupted"); try put("reason", reason)
        } }
    }

    func finish(expectedSession: String, timestamp: Int64) throws {
        try queue.sync { try transaction {
            guard let session = try meta("session_id") else { return }
            guard session == expectedSession else { throw SpoolFailure(message: "Session mismatch; the current recording was not stopped.") }
            let savedLast = try meta("last_fix_ms")
            let savedSegment = try meta("segment_started_ms")
            let last = Int64(savedLast ?? "") ?? Int64(savedSegment ?? "") ?? timestamp
            try gap(session: session, start: last, end: timestamp)
            try event(session: session, name: "stopped", timestamp: timestamp, message: "The driver stopped native recording.")
            try put("last_session_id", session); try put("session_id", nil)
            try put("phase", "stopped"); try put("reason", nil)
        } }
    }

    func capture(session: String, location: CLLocation, received: Int64) throws {
        try queue.sync { try transaction {
            guard try meta("session_id") == session, try meta("phase") == "running" else { return }
            let stamp = Int64(location.timestamp.timeIntervalSince1970 * 1000)
            let segment = Int64(try meta("segment_started_ms") ?? "") ?? received
            guard stamp >= segment, stamp <= received + 60_000,
                  CLLocationCoordinate2DIsValid(location.coordinate), location.horizontalAccuracy.isFinite,
                  location.horizontalAccuracy >= 0 else { return }
            var record: [String: Any] = ["sessionId": session, "type": "fix",
                "timestampMs": stamp, "utcOffsetMinutes": offsetMinutes(stamp),
                "latitude": location.coordinate.latitude, "longitude": location.coordinate.longitude,
                "accuracyMeters": location.horizontalAccuracy]
            if location.speed >= 0 && location.speed.isFinite { record["speedMetersPerSecond"] = location.speed }
            // A redelivery can revise accuracy, speed, or the local UTC offset.
            // Hash the entire immutable payload so a prior acknowledged ID is
            // never reused with changed data. Identical replay remains stable.
            let identity = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            record["id"] = "ios-" + SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
            let last = Int64(try meta("last_fix_ms") ?? "")
            // Deliver the gap before the next fix, which becomes the new anchor.
            if last == nil || stamp > last! {
                try gap(session: session, start: max(last ?? segment, segment), end: stamp)
            }
            if try append(record), last == nil || stamp > last! {
                try put("last_fix_ms", String(stamp)); try put("last_accuracy", String(location.horizontalAccuracy))
                try put("last_speed", location.speed >= 0 && location.speed.isFinite ? String(location.speed) : nil)
                try put("reason", nil)
            }
        } }
    }

    func readBatch(limit: Int) throws -> [[String: Any]] {
        guard (1...1000).contains(limit) else { throw SpoolFailure(message: "Read between 1 and 1,000 records.") }
        return try queue.sync {
            let query = try statement("SELECT payload FROM records ORDER BY seq LIMIT ?")
            defer { sqlite3_finalize(query) }
            sqlite3_bind_int(query, 1, Int32(limit))
            var rows: [[String: Any]] = []
            while true {
                let result = sqlite3_step(query)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW, let text = sqlite3_column_text(query, 0),
                      let data = String(cString: text).data(using: .utf8),
                      let record = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw SpoolFailure(message: "A buffered record could not be read. It has not been acknowledged or deleted.")
                }
                rows.append(record)
            }
            return rows
        }
    }

    func ack(ids: [String]) throws {
        guard ids.count <= 1000, ids.allSatisfy({ !$0.isEmpty }) else { throw SpoolFailure(message: "Invalid record acknowledgement.") }
        try queue.sync { try transaction {
            let query = try statement("DELETE FROM records WHERE id=?")
            defer { sqlite3_finalize(query) }
            for id in ids {
                sqlite3_reset(query); sqlite3_clear_bindings(query); try bind(id, to: query, at: 1)
                guard sqlite3_step(query) == SQLITE_DONE else { throw SpoolFailure(message: "Could not acknowledge the saved records.") }
            }
        } }
    }

    func pendingCount() throws -> Int {
        try queue.sync {
            let query = try statement("SELECT COUNT(*) FROM records"); defer { sqlite3_finalize(query) }
            guard sqlite3_step(query) == SQLITE_ROW else { throw SpoolFailure(message: "Could not inspect the native spool.") }
            return Int(sqlite3_column_int64(query, 0))
        }
    }
}

private final class MilesNativeTracker: NSObject, CLLocationManagerDelegate {
    private let channel: FlutterMethodChannel
    private let manager = CLLocationManager()
    private var spool: MilesNativeSpool?
    private var startupError: String?
    private var runtimeError: String?
    private var running = false
    private var permissionResult: FlutterResult?
    private var session: String?

    init(messenger: FlutterBinaryMessenger, preparationError: String? = nil) {
        channel = FlutterMethodChannel(name: "com.kcmrshll9.milesbykc/tracker", binaryMessenger: messenger)
        super.init()
        do {
            if let preparationError = preparationError { throw SpoolFailure(message: preparationError) }
            spool = try MilesNativeSpool()
            try spool?.reconcile(actualRunning: false, timestamp: nowMilliseconds())
        } catch { startupError = error.localizedDescription }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result: result) }
    }

    private func requireSpool() throws -> MilesNativeSpool {
        guard let spool = spool, startupError == nil else { throw SpoolFailure(message: startupError ?? "Native storage is unavailable.") }
        return spool
    }

    private func status() throws -> [String: Any] {
        let store = try requireSpool()
        let authorization = manager.authorizationStatus
        let permission: String
        switch authorization {
        case .authorizedAlways, .authorizedWhenInUse: permission = "granted"
        case .denied: permission = "deniedForever"
        case .restricted: permission = "restricted"
        case .notDetermined: permission = "notDetermined"
        @unknown default: permission = "denied"
        }
        let activeSession = try store.value("session_id")
        let last = Int64(try store.value("last_fix_ms") ?? "")
        let segment = Int64(try store.value("segment_started_ms") ?? "") ?? nowMilliseconds()
        let stale = running && nowMilliseconds() - (last ?? segment) > trackingGapMilliseconds
        let savedReason = try store.value("reason")
        let reason = runtimeError ?? savedReason ?? (stale ? "Waiting for GPS signal. Recording resumes automatically when the signal returns." : nil)
        return ["platform": "ios", "permission": permission,
            "precise": manager.accuracyAuthorization == .fullAccuracy,
            "locationEnabled": CLLocationManager.locationServicesEnabled(), "running": running,
            "sessionId": activeSession as Any? ?? NSNull(), "lastFixTimestampMs": last as Any? ?? NSNull(),
            "lastAccuracyMeters": Double(try store.value("last_accuracy") ?? "") as Any? ?? NSNull(),
            "lastSpeedMetersPerSecond": Double(try store.value("last_speed") ?? "") as Any? ?? NSNull(),
            "interruptionReason": reason as Any? ?? NSNull(), "pendingCount": try store.pendingCount(),
            "supportsBackground": true, "requiresExplicitResume": activeSession != nil && !running,
            "notificationsEnabled": true]
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        do {
            let args = call.arguments as? [String: Any] ?? [:]
            switch call.method {
            case "status": result(try status())
            case "requestPermission":
                guard permissionResult == nil else { throw SpoolFailure(message: "A permission request is already open.") }
                if manager.authorizationStatus != .notDetermined { result(try status()); return }
                permissionResult = result
                manager.requestWhenInUseAuthorization()
            case "openSettings":
                guard let url = URL(string: UIApplication.openSettingsURLString) else { throw SpoolFailure(message: "App settings are unavailable.") }
                UIApplication.shared.open(url) { opened in
                    result(opened ? nil : FlutterError(code: "settings_unavailable", message: "Open Miles by KC in iPhone Settings.", details: nil))
                }
            case "start":
                guard let requested = args["sessionId"] as? String, !requested.isEmpty, requested.count <= 128 else { throw SpoolFailure(message: "A session ID is required.") }
                let store = try requireSpool()
                let existing = try store.value("session_id")
                guard existing == nil || existing == requested else { throw SpoolFailure(message: "A different session is open. Stop or resume that session first.") }
                if running { result(try status()); return }
                guard UIApplication.shared.applicationState == .active else { throw SpoolFailure(message: "Start or resume recording while this app is visible.") }
                guard [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) else { throw SpoolFailure(message: "Allow location before starting a shift.") }
                guard CLLocationManager.locationServicesEnabled() else { throw SpoolFailure(message: "Enable iPhone Location Services before starting.") }
                try store.begin(session: requested, timestamp: nowMilliseconds())
                session = requested; runtimeError = nil; running = true
                manager.startUpdatingLocation()
                result(try status())
            case "stop":
                let store = try requireSpool()
                if let existing = try store.value("session_id") {
                    guard let expected = args["sessionId"] as? String, expected == existing else { throw SpoolFailure(message: "Session mismatch; the current recording was not stopped.") }
                    do { try store.finish(expectedSession: expected, timestamp: nowMilliseconds()) }
                    catch {
                        manager.stopUpdatingLocation(); running = false
                        runtimeError = "Recording stopped, but the Stop record could not be saved. Review this session before resuming."
                        throw error
                    }
                    manager.stopUpdatingLocation(); running = false; session = nil; runtimeError = nil
                }
                result(try status())
            case "readBatch": result(try requireSpool().readBatch(limit: (args["limit"] as? NSNumber)?.intValue ?? 200))
            case "ack":
                guard let ids = args["ids"] as? [String] else { throw SpoolFailure(message: "Record IDs are required.") }
                try requireSpool().ack(ids: ids); result(nil)
            default: result(FlutterMethodNotImplemented)
            }
        } catch { result(FlutterError(code: "tracker_error", message: error.localizedDescription, details: nil)) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if running && ![.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) {
            interrupt(name: "permission_revoked", reason: "Location permission was revoked. Allow location and explicitly resume.")
        }
        if manager.authorizationStatus != .notDetermined, let pending = permissionResult {
            permissionResult = nil
            do { pending(try status()) }
            catch { pending(FlutterError(code: "tracker_error", message: error.localizedDescription, details: nil)) }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard running, let session = session else { return }
        do {
            let store = try requireSpool()
            for location in locations.sorted(by: { $0.timestamp < $1.timestamp }) {
                try store.capture(session: session, location: location, received: nowMilliseconds())
            }
            runtimeError = nil
        } catch { interrupt(name: "storage_error", reason: "A location fix could not be saved. Recording paused; protect your existing records.") }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard running else { return }
        if let locationError = error as? CLError, locationError.code == .locationUnknown {
            // Transient loss is visible now and becomes a durable gap at the next fix or Stop.
            runtimeError = "Waiting for GPS signal. Recording resumes automatically when the signal returns."
        } else {
            interrupt(name: "location_unavailable", reason: "Location recording stopped: \(error.localizedDescription). Explicitly resume after resolving it.")
        }
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        if running { interrupt(name: "interrupted", reason: "iOS paused location updates. Review the gap and explicitly resume.") }
    }

    private func interrupt(name: String, reason: String) {
        runtimeError = reason
        do { try requireSpool().interrupt(name: name, reason: reason, timestamp: nowMilliseconds()) }
        catch { runtimeError = reason + " The interruption record could not be saved." }
        manager.stopUpdatingLocation(); running = false
    }
}
