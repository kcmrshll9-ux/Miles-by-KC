package com.kcmrshll9.milesbykc

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class NativeTrackerBridge(private val activity: Activity, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    companion object { const val PERMISSION_REQUEST = 7204 }
    private val channel = MethodChannel(messenger, "com.kcmrshll9.milesbykc/tracker")
    private val spool = NativeSpool.get(activity)
    private val main = Handler(Looper.getMainLooper())
    private var permissionResult: MethodChannel.Result? = null
    private var startPending = false
    private var startupError: String? = null

    init {
        try { spool.reconcile(MileageTrackingService.running, System.currentTimeMillis()) }
        catch (error: Exception) { startupError = error.message ?: "Native location storage is unavailable." }
        channel.setMethodCallHandler(this)
    }

    private fun has(permission: String) = activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun status(): Map<String, Any?> {
        spool.reconcile(MileageTrackingService.running, System.currentTimeMillis())
        val precise = has(Manifest.permission.ACCESS_FINE_LOCATION)
        val granted = precise || has(Manifest.permission.ACCESS_COARSE_LOCATION)
        val permission = when {
            granted -> "granted"
            spool.value("permission_requested") != "1" -> "notDetermined"
            activity.shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_FINE_LOCATION) ||
                activity.shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_COARSE_LOCATION) -> "denied"
            else -> "deniedForever"
        }
        val location = activity.getSystemService(LocationManager::class.java)
        val enabled = if (Build.VERSION.SDK_INT >= 28) location.isLocationEnabled
            else location.isProviderEnabled(LocationManager.GPS_PROVIDER) || location.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        val session = spool.value("session_id")
        val last = spool.value("last_fix_ms")?.toLongOrNull()
        val stale = MileageTrackingService.running && (System.currentTimeMillis() - (last ?: spool.value("segment_started_ms")?.toLongOrNull() ?: System.currentTimeMillis()) > NativeSpool.GAP_MS)
        return mapOf(
            "platform" to "android", "permission" to permission, "precise" to precise,
            "locationEnabled" to enabled, "running" to MileageTrackingService.running,
            "sessionId" to session, "lastFixTimestampMs" to last,
            "lastAccuracyMeters" to spool.value("last_accuracy")?.toDoubleOrNull(),
            "lastSpeedMetersPerSecond" to spool.value("last_speed")?.toDoubleOrNull(),
            "interruptionReason" to (MileageTrackingService.runtimeError ?: spool.value("reason") ?: if (stale) "Waiting for GPS signal. Recording resumes automatically when the signal returns." else null),
            "pendingCount" to spool.pendingCount(), "supportsBackground" to true,
            "requiresExplicitResume" to (session != null && !MileageTrackingService.running),
            "notificationsEnabled" to MileageTrackingService.notificationsEnabled(activity)
        )
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            startupError?.let { throw IllegalStateException(it) }
            when (call.method) {
                "status" -> result.success(status())
                "requestPermission" -> requestPermission(result)
                "openSettings" -> {
                    activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}")))
                    result.success(null)
                }
                "start" -> start(call.argument<String>("sessionId"), result)
                "stop" -> {
                    check(!startPending) { "Wait for the pending start request." }
                    val current = spool.value("session_id")
                    if (current != null) {
                        val expected = call.argument<String>("sessionId")
                        require(expected == current) { "Session mismatch; the current recording was not stopped." }
                        MileageTrackingService.stopCurrent(activity, current)
                    }
                    result.success(status())
                }
                "readBatch" -> result.success(spool.readBatch(call.argument<Number>("limit")?.toInt() ?: 200))
                "ack" -> {
                    val ids = call.argument<List<String>>("ids") ?: throw IllegalArgumentException("Record IDs are required")
                    spool.ack(ids); result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: Exception) { result.error("tracker_error", error.message ?: "Native tracker operation failed", null) }
    }

    private fun requestPermission(result: MethodChannel.Result) {
        check(permissionResult == null) { "A permission request is already open." }
        val required = mutableListOf<String>()
        if (!has(Manifest.permission.ACCESS_FINE_LOCATION)) {
            required += Manifest.permission.ACCESS_COARSE_LOCATION
            required += Manifest.permission.ACCESS_FINE_LOCATION
        }
        if (Build.VERSION.SDK_INT >= 33 && !has(Manifest.permission.POST_NOTIFICATIONS)) required += Manifest.permission.POST_NOTIFICATIONS
        if (required.isEmpty()) { result.success(status()); return }
        spool.setValue("permission_requested", "1")
        permissionResult = result
        activity.requestPermissions(required.toTypedArray(), PERMISSION_REQUEST)
    }

    fun onPermissionResult(requestCode: Int): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        val pending = permissionResult; permissionResult = null
        try { pending?.success(status()) } catch (error: Exception) { pending?.error("tracker_error", error.message, null) }
        return true
    }

    private fun start(session: String?, result: MethodChannel.Result) {
        require(!session.isNullOrBlank() && session.length <= 128) { "A nonempty session ID is required." }
        check(!startPending) { "A recording start request is already in progress." }
        val current = spool.value("session_id")
        check(current == null || current == session) { "A different session is still open. Stop or resume it first." }
        if (MileageTrackingService.running) { result.success(status()); return }
        check(has(Manifest.permission.ACCESS_FINE_LOCATION) || has(Manifest.permission.ACCESS_COARSE_LOCATION)) { "Allow location before starting." }
        check(MileageTrackingService.notificationsEnabled(activity)) { "Enable recording notifications before starting. Use app settings if needed." }
        startPending = true
        MileageTrackingService.prepareStart()
        try {
            activity.startForegroundService(Intent(activity, MileageTrackingService::class.java)
                .setAction(MileageTrackingService.ACTION_START).putExtra(MileageTrackingService.SESSION, session))
        } catch (error: Exception) { startPending = false; throw error }
        val deadline = System.currentTimeMillis() + 8_000
        fun poll() {
            try {
                if (MileageTrackingService.running && spool.value("session_id") == session) {
                    startPending = false; result.success(status())
                } else if (MileageTrackingService.runtimeError != null || System.currentTimeMillis() >= deadline) {
                    startPending = false
                    result.error("start_failed", MileageTrackingService.runtimeError ?: "Recording did not start. Check permission and battery settings.", null)
                } else main.postDelayed({ poll() }, 100)
            } catch (error: Exception) { startPending = false; result.error("tracker_error", error.message, null) }
        }
        main.postDelayed({ poll() }, 100)
    }

    fun detach() {
        channel.setMethodCallHandler(null)
        permissionResult?.error("activity_closed", "The permission screen closed. Check status before retrying.", null)
        permissionResult = null
        // The service owns recording. Detaching Flutter must never stop a shift.
    }
}
