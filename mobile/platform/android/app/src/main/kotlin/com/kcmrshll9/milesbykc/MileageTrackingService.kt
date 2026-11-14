package com.kcmrshll9.milesbykc

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper

/** Native GPS keeps running without a Dart isolate or visible Activity. */
class MileageTrackingService : Service(), LocationListener {
    companion object {
        const val ACTION_START = "com.kcmrshll9.milesbykc.START"
        const val ACTION_STOP = "com.kcmrshll9.milesbykc.STOP"
        const val SESSION = "sessionId"
        const val CHANNEL = "miles_by_kc_recording"
        private const val NOTIFICATION_ID = 7201
        @Volatile var running = false
            private set
        @Volatile var runtimeError: String? = null
            private set
        @Volatile private var live: MileageTrackingService? = null

        fun prepareStart() { runtimeError = null }

        fun stopCurrent(context: Context, expected: String) {
            val service = live
            if (service != null && running) service.end(expected, "the app")
            else NativeSpool.get(context).finish(expected, System.currentTimeMillis(), "the app")
        }

        fun notificationsEnabled(context: Context): Boolean {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) return false
            if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return false
            return manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var spool: NativeSpool
    private lateinit var locations: LocationManager
    private var session: String? = null
    private var intentionalShutdown = false
    private val heartbeat = object : Runnable {
        override fun run() {
            if (!running) return
            try {
                if (!hasLocationPermission()) { fail("permission_revoked", "Location permission was revoked. Allow location and explicitly resume."); return }
                if (!locationEnabled()) { fail("location_unavailable", "Device location is turned off. Enable it and explicitly resume."); return }
                if (!notificationsEnabled(this@MileageTrackingService)) { fail("interrupted", "Tracking notifications were disabled. Enable them and explicitly resume."); return }
                getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification())
                handler.postDelayed(this, 5_000)
            } catch (error: Exception) { fail("interrupted", "Native recording stopped: ${error.message ?: "system error"}") }
        }
    }

    override fun onCreate() {
        super.onCreate(); live = this
        spool = NativeSpool.get(this)
        locations = getSystemService(LocationManager::class.java)
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Mileage recording", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shows when location is recording and lets you stop the current shift."
                setShowBadge(false)
            }
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            val expected = intent.getStringExtra(SESSION)
            try {
                if (expected != null && expected == spool.value("session_id")) end(expected, "the notification")
                else if (!running) stopSelf()
            } catch (_: Exception) { fail("storage_error", "Recording stopped, but the Stop record could not be saved. Review this session.") }
            return START_NOT_STICKY
        }
        // Android must never silently resume a session after process recreation.
        if (intent?.action != ACTION_START) {
            if (!running) {
                try { spool.reconcile(false, System.currentTimeMillis()) } catch (_: Exception) { }
                stopSelf()
            }
            return START_NOT_STICKY
        }
        val requested = intent.getStringExtra(SESSION)
        if (requested.isNullOrBlank() || requested.length > 128) {
            runtimeError = "Invalid recording session."; stopSelf(); return START_NOT_STICKY
        }
        if (running) {
            if (requested != session) runtimeError = "Another recording session is already open."
            return START_NOT_STICKY
        }
        session = requested
        try {
            check(hasLocationPermission()) { "Allow location before starting a shift." }
            check(locationEnabled()) { "Enable device location before starting a shift." }
            check(notificationsEnabled(this)) { "Enable notifications so the recording indicator and Stop action remain visible." }
            if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            else startForeground(NOTIFICATION_ID, notification())
            spool.begin(requested, System.currentTimeMillis())
            runtimeError = null
            running = true
            var subscribed = false
            if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED && locations.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                locations.requestLocationUpdates(LocationManager.GPS_PROVIDER, 2_000L, 0f, this, Looper.getMainLooper()); subscribed = true
            }
            if (locations.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                locations.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 2_000L, 0f, this, Looper.getMainLooper()); subscribed = true
            }
            check(subscribed) { "No location provider is available. Enable precise device location." }
            handler.post(heartbeat)
        } catch (error: Exception) { fail("interrupted", error.message ?: "Android could not start native recording.") }
        return START_NOT_STICKY
    }

    private fun hasLocationPermission(): Boolean =
        checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun locationEnabled(): Boolean = if (Build.VERSION.SDK_INT >= 28) locations.isLocationEnabled
        else locations.isProviderEnabled(LocationManager.GPS_PROVIDER) || locations.isProviderEnabled(LocationManager.NETWORK_PROVIDER)

    private fun notification(): Notification {
        val sessionId = session ?: spool.value("session_id") ?: ""
        val stop = PendingIntent.getService(this, 7202,
            Intent(this, MileageTrackingService::class.java).setAction(ACTION_STOP).putExtra(SESSION, sessionId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val open = PendingIntent.getActivity(this, 7203,
            Intent(this, MainActivity::class.java).setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val last = spool.value("last_fix_ms")?.toLongOrNull()
        val text = when {
            last == null -> "Waiting for location · Stop after parking"
            System.currentTimeMillis() - last > NativeSpool.GAP_MS -> "No recent location fix · Review missing mileage"
            else -> "Recording mileage · Stop after parking"
        }
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_mileage).setContentTitle("Miles by KC")
            .setContentText(text).setOngoing(true).setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE).setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(open).addAction(Notification.Action.Builder(null, "Stop shift", stop).build())
            .build()
    }

    override fun onLocationChanged(location: Location) {
        val current = session ?: return
        if (!running) return
        try { spool.capture(current, location, System.currentTimeMillis()) }
        catch (error: Exception) { fail("storage_error", "A location fix could not be saved. Recording paused; protect your existing records.") }
    }

    override fun onProviderDisabled(provider: String) {
        if (running && !locationEnabled()) fail("location_unavailable", "Device location was turned off. Explicitly resume after enabling it.")
    }
    override fun onProviderEnabled(provider: String) { /* Explicit resume after interruption. */ }
    @Deprecated("Required for old LocationListener implementations")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) { }

    private fun end(expected: String, source: String) {
        check(spool.value("session_id") == expected) { "Session mismatch; the current recording was not stopped." }
        // Persist the Stop event before stopping sensors or removing notification.
        try { spool.finish(expected, System.currentTimeMillis(), source) }
        catch (error: Exception) {
            runtimeError = "Recording stopped, but the Stop record could not be saved. Review this session."
            throw error
        } finally { intentionalShutdown = true; shutdown() }
    }

    private fun fail(event: String, reason: String) {
        runtimeError = reason
        try { spool.interrupt(event, reason, System.currentTimeMillis()) } catch (_: Exception) { /* Never fall back to memory-only recording. */ }
        intentionalShutdown = true; shutdown()
    }

    private fun shutdown() {
        running = false; handler.removeCallbacks(heartbeat)
        try { locations.removeUpdates(this) } catch (_: Exception) { }
        stopForeground(STOP_FOREGROUND_REMOVE); stopSelf()
    }

    override fun onDestroy() {
        if (running && !intentionalShutdown) {
            try { spool.interrupt("interrupted", "Android stopped the recording service. Explicitly resume after reviewing the gap.", System.currentTimeMillis()) } catch (_: Exception) { }
        }
        running = false; handler.removeCallbacks(heartbeat)
        try { locations.removeUpdates(this) } catch (_: Exception) { }
        if (live === this) live = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
