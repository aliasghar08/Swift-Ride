package com.dartnexuslab.swiftride

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/**
 * Native Android push notification bridge on `com.dartnexuslab.swiftride/push`
 * and `com.dartnexuslab.swiftride/push_events`.
 */
class NativePushHandler(private val activity: Activity) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL = "com.dartnexuslab.swiftride/push"
        const val EVENT_CHANNEL = "com.dartnexuslab.swiftride/push_events"
        private const val REQ_CODE_NOTIF_PERMISSION = 4901

        private val mainHandler = Handler(Looper.getMainLooper())
        @Volatile
        private var eventSink: EventChannel.EventSink? = null

        fun emitTokenRefresh(token: String) {
            mainHandler.post {
                eventSink?.success(
                    mapOf(
                        "event" to "token_refresh",
                        "token" to token
                    )
                )
            }
        }

        fun emitNotificationEvent(payload: Map<String, Any?>) {
            mainHandler.post {
                eventSink?.success(payload)
            }
        }
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingInitialNotification: Map<String, Any?>? = null

    fun attachChannels(messenger: BinaryMessenger) {
        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler(this)
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(this)
    }

    fun handleIntent(intent: Intent?, isColdStart: Boolean) {
        if (intent == null) return
        val dataMap = extractDataFromIntent(intent)
        if (dataMap.isEmpty()) return

        val payload = mapOf<String, Any?>(
            "event" to "opened",
            "title" to (intent.getStringExtra("title") ?: ""),
            "body" to (intent.getStringExtra("body") ?: ""),
            "data" to dataMap
        )

        if (isColdStart && eventSink == null) {
            pendingInitialNotification = payload
        } else {
            emitNotificationEvent(payload)
        }
    }

    private fun extractDataFromIntent(intent: Intent): Map<String, Any?> {
        val out = mutableMapOf<String, Any?>()
        val jsonStr = intent.getStringExtra("swiftride_push_data_json")
        if (!jsonStr.isNullOrBlank()) {
            try {
                val obj = JSONObject(jsonStr)
                val keys = obj.keys()
                while (keys.hasNext()) {
                    val k = keys.next()
                    out[k] = obj.opt(k)
                }
            } catch (_: Exception) {}
        }
        val rideId = intent.getStringExtra("rideId")
        val type = intent.getStringExtra("type")
        if (!rideId.isNullOrBlank()) out["rideId"] = rideId
        if (!type.isNullOrBlank()) out["type"] = type
        return out
    }

    fun handleRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQ_CODE_NOTIF_PERMISSION) return false
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val cb = pendingPermissionResult
        pendingPermissionResult = null
        cb?.success(granted)
        return true
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasPermission" -> {
                result.success(isNotificationPermissionGranted())
            }
            "requestPermission" -> {
                if (isNotificationPermissionGranted()) {
                    result.success(true)
                    return
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    if (pendingPermissionResult != null) {
                        result.success(false)
                        return
                    }
                    pendingPermissionResult = result
                    ActivityCompat.requestPermissions(
                        activity,
                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                        REQ_CODE_NOTIF_PERMISSION
                    )
                } else {
                    result.success(true)
                }
            }
            "getToken" -> {
                try {
                    FirebaseMessaging.getInstance().token
                        .addOnSuccessListener { token ->
                            result.success(token)
                        }
                        .addOnFailureListener {
                            val cached = activity
                                .getSharedPreferences(SwiftRideMessagingService.PREFS_NAME, Context.MODE_PRIVATE)
                                .getString(SwiftRideMessagingService.KEY_LAST_TOKEN, null)
                            result.success(cached)
                        }
                } catch (_: Exception) {
                    result.success(null)
                }
            }
            "deleteToken" -> {
                try {
                    FirebaseMessaging.getInstance().deleteToken()
                        .addOnSuccessListener { result.success(true) }
                        .addOnFailureListener { result.success(false) }
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            "getInitialNotification" -> {
                val initial = pendingInitialNotification
                pendingInitialNotification = null
                result.success(initial)
            }
            else -> result.notImplemented()
        }
    }

    private fun isNotificationPermissionGranted(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }
}
