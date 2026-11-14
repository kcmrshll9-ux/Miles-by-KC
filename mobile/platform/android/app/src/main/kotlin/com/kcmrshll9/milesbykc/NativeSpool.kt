package com.kcmrshll9.milesbykc

import android.content.ContentValues
import android.content.Context
import android.database.DatabaseErrorHandler
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteDatabaseCorruptException
import android.database.sqlite.SQLiteOpenHelper
import android.location.Location
import org.json.JSONObject
import java.io.File
import java.util.TimeZone
import java.util.UUID

/** Private, durable native outbox. Flutter must commit its ledger before ack. */
internal class NativeSpool private constructor(context: Context) : SQLiteOpenHelper(
    context.applicationContext,
    File(context.noBackupFilesDir, "native-location-spool.db").absolutePath,
    null,
    1,
    // Android's default corruption handler deletes the database. Preserve the
    // original outbox for recovery and fail capture instead of erasing evidence.
    DatabaseErrorHandler {
        throw SQLiteDatabaseCorruptException("The native location spool is damaged. Recording is paused; existing files were preserved.")
    }
) {
    companion object {
        const val GAP_MS = 30_000L
        @Volatile private var instance: NativeSpool? = null
        fun get(context: Context): NativeSpool = instance ?: synchronized(this) {
            instance ?: NativeSpool(context).also { instance = it }
        }
    }

    init { setWriteAheadLoggingEnabled(true) }

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        db.execSQL("PRAGMA synchronous=FULL")
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE records(seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL UNIQUE, payload TEXT NOT NULL)")
        db.execSQL("CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        error("Unsupported native spool version; preserving the existing database")
    }

    private fun meta(db: SQLiteDatabase, key: String): String? = db.rawQuery(
        "SELECT value FROM metadata WHERE key=?", arrayOf(key)
    ).use { if (it.moveToFirst()) it.getString(0) else null }

    private fun put(db: SQLiteDatabase, key: String, value: String?) {
        if (value == null) db.delete("metadata", "key=?", arrayOf(key))
        else db.insertWithOnConflict("metadata", null, ContentValues().apply {
            put("key", key); put("value", value)
        }, SQLiteDatabase.CONFLICT_REPLACE).also { check(it != -1L) }
    }

    @Synchronized fun value(key: String): String? = meta(readableDatabase, key)
    @Synchronized fun setValue(key: String, value: String?) = transaction { put(it, key, value) }

    private fun <T> transaction(body: (SQLiteDatabase) -> T): T {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val result = body(db)
            db.setTransactionSuccessful()
            return result
        } finally { db.endTransaction() }
    }

    private fun append(db: SQLiteDatabase, record: JSONObject): Boolean {
        val result = db.insertWithOnConflict("records", null, ContentValues().apply {
            put("id", record.getString("id")); put("payload", record.toString())
        }, SQLiteDatabase.CONFLICT_IGNORE)
        return result != -1L
    }

    private fun event(db: SQLiteDatabase, session: String, name: String, stamp: Long,
                      message: String, gapStart: Long? = null, gapEnd: Long? = null) {
        val record = JSONObject().put("id", UUID.randomUUID().toString())
            .put("sessionId", session).put("type", "event").put("timestampMs", stamp)
            .put("utcOffsetMinutes", TimeZone.getDefault().getOffset(stamp) / 60_000)
            .put("event", name).put("message", message)
        if (gapStart != null) record.put("gapStartTimestampMs", gapStart)
        if (gapEnd != null) record.put("gapEndTimestampMs", gapEnd)
        check(append(db, record)) { "Could not persist a tracking event" }
    }

    private fun gap(db: SQLiteDatabase, session: String, start: Long, end: Long) {
        val uncoveredStart = maxOf(start, meta(db, "gap_recorded_through")?.toLongOrNull() ?: start)
        if (end - uncoveredStart > GAP_MS) {
            event(db, session, "gap", end,
                "Location was not measured during this interval. Verify the trip against vehicle records.", uncoveredStart, end)
            put(db, "gap_recorded_through", end.toString())
        }
    }

    @Synchronized fun begin(session: String, now: Long) = transaction { db ->
        val existing = meta(db, "session_id")
        check(existing == null || existing == session) { "A different session is still open. Stop that session first." }
        val resumed = existing == session
        if (resumed) gap(db, session,
            meta(db, "last_fix_ms")?.toLongOrNull() ?: meta(db, "segment_started_ms")?.toLongOrNull() ?: now, now)
        if (!resumed) {
            put(db, "last_fix_ms", null); put(db, "last_accuracy", null); put(db, "last_speed", null)
            put(db, "session_started_ms", now.toString())
            put(db, "gap_recorded_through", now.toString())
        }
        put(db, "session_id", session); put(db, "phase", "running")
        put(db, "segment_started_ms", now.toString()); put(db, "reason", null)
        event(db, session, if (resumed) "resumed" else "started", now,
            if (resumed) "The driver explicitly resumed native recording." else "The driver started native recording.")
    }

    /** Never resumes tracking. An old running flag is evidence of interruption. */
    @Synchronized fun reconcile(actualRunning: Boolean, now: Long) {
        if (actualRunning || value("phase") != "running") return
        interrupt("interrupted", "The recording process stopped. Review the interruption and explicitly resume.", now)
    }

    @Synchronized fun interrupt(eventName: String, reason: String, now: Long) = transaction { db ->
        val session = meta(db, "session_id") ?: return@transaction
        if (meta(db, "phase") != "interrupted") {
            val last = meta(db, "last_fix_ms")?.toLongOrNull() ?: meta(db, "segment_started_ms")?.toLongOrNull() ?: now
            gap(db, session, last, now)
            event(db, session, eventName, now, reason)
        }
        put(db, "phase", "interrupted"); put(db, "reason", reason)
    }

    @Synchronized fun finish(expectedSession: String, now: Long, source: String) = transaction { db ->
        val session = meta(db, "session_id") ?: return@transaction
        check(session == expectedSession) { "Session mismatch; the current recording was not stopped." }
        val last = meta(db, "last_fix_ms")?.toLongOrNull() ?: meta(db, "segment_started_ms")?.toLongOrNull() ?: now
        gap(db, session, last, now)
        event(db, session, "stopped", now, "The driver stopped recording from $source.")
        put(db, "last_session_id", session); put(db, "session_id", null)
        put(db, "phase", "stopped"); put(db, "reason", null)
    }

    @Synchronized fun capture(session: String, location: Location, received: Long) = transaction { db ->
        if (meta(db, "session_id") != session || meta(db, "phase") != "running") return@transaction
        val stamp = location.time
        val segmentStart = meta(db, "segment_started_ms")?.toLongOrNull() ?: received
        if (stamp < segmentStart || stamp > received + 60_000L) return@transaction
        if (!location.latitude.isFinite() || !location.longitude.isFinite() ||
            location.latitude !in -90.0..90.0 || location.longitude !in -180.0..180.0) return@transaction
        val accuracy = if (location.hasAccuracy() && location.accuracy.isFinite() && location.accuracy >= 0) location.accuracy.toDouble() else null
        val speed = if (location.hasSpeed() && location.speed.isFinite() && location.speed >= 0) location.speed.toDouble() else null
        val offset = TimeZone.getDefault().getOffset(stamp) / 60_000
        // Include EVERY emitted fix value. An OS redelivery can revise accuracy
        // or speed after the first copy was acknowledged; it must not reuse the
        // same ID with different immutable data in the application ledger.
        val stable = "fix-v2|$session|$stamp|${location.latitude}|${location.longitude}|$accuracy|$speed|$offset"
        val id = UUID.nameUUIDFromBytes(stable.toByteArray(Charsets.UTF_8)).toString()
        val record = JSONObject().put("id", id).put("sessionId", session).put("type", "fix")
            .put("timestampMs", stamp).put("utcOffsetMinutes", offset)
            .put("latitude", location.latitude).put("longitude", location.longitude)
        record.put("accuracyMeters", accuracy ?: JSONObject.NULL)
        record.put("speedMetersPerSecond", speed ?: JSONObject.NULL)
        val last = meta(db, "last_fix_ms")?.toLongOrNull()
        // The gap must reach Dart BEFORE the following fix, so resetting an
        // interrupted anchor cannot erase the first valid resumed position.
        if (last == null || stamp > last) gap(db, session, maxOf(last ?: segmentStart, segmentStart), stamp)
        // Append before acknowledgement and advance the heartbeat in one transaction.
        if (append(db, record) && (last == null || stamp > last)) {
            put(db, "last_fix_ms", stamp.toString())
            put(db, "last_accuracy", accuracy?.toString()); put(db, "last_speed", speed?.toString())
            put(db, "reason", null)
        }
    }

    @Synchronized fun readBatch(limit: Int): List<Map<String, Any?>> {
        require(limit in 1..1000)
        return readableDatabase.rawQuery("SELECT payload FROM records ORDER BY seq LIMIT ?", arrayOf(limit.toString())).use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    val value = JSONObject(cursor.getString(0))
                    add(value.keys().asSequence().associateWith { key -> value.get(key).let { if (it === JSONObject.NULL) null else it } })
                }
            }
        }
    }

    @Synchronized fun ack(ids: List<String>) = transaction { db ->
        require(ids.size <= 1000 && ids.all { it.isNotBlank() })
        val statement = db.compileStatement("DELETE FROM records WHERE id=?")
        statement.use { for (id in ids) { it.clearBindings(); it.bindString(1, id); it.executeUpdateDelete() } }
    }

    @Synchronized fun pendingCount(): Long = readableDatabase.rawQuery("SELECT COUNT(*) FROM records", null)
        .use { it.moveToFirst(); it.getLong(0) }
}
