package com.dartnexuslab.swiftride

import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import org.json.JSONObject

/**
 * In-house Android FCM service replacing the `firebase_messaging` Flutter plugin.
 * Handles token rotation, foreground dispatch events, and high-priority
 * `swift_ride_dispatch` notifications when the app is backgrounded or locked.
 */
class SwiftRideMessagingService : FirebaseMessagingService() {

    companion object {
        const val CHANNEL_ID_DISPATCH = "swift_ride_dispatch"
        const val CHANNEL_ID_EMERGENCY = "swiftride_emergency"
        const val PREFS_NAME = "swiftride_push_prefs"
        const val KEY_LAST_TOKEN = "last_fcm_token"
    }

    override fun onNewToken(token: String) {
        super.onNewToken(token)
        try {
            getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_LAST_TOKEN, token)
                .apply()
        } catch (_: Exception) {}
        NativePushHandler.emitTokenRefresh(token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        super.onMessageReceived(message)
        val dataMap = HashMap<String, Any>(message.data.size)
        for ((k, v) in message.data) {
            dataMap[k] = v
        }

        val title = message.notification?.title ?: dataMap["title"]?.toString() ?: "SwiftRide"
        val body = message.notification?.body ?: dataMap["body"]?.toString() ?: ""

        val payload = mapOf<String, Any?>(
            "event" to "foreground",
            "messageId" to (message.messageId ?: ""),
            "title" to title,
            "body" to body,
            "data" to dataMap
        )

        if (isAppInForeground()) {
            NativePushHandler.emitNotificationEvent(payload)
            return
        }

        postDispatchNotification(
            title = title,
            body = body,
            data = message.data
        )
    }

    private fun isAppInForeground(): Boolean {
        return try {
            val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return false
            val procs = am.runningAppProcesses ?: return false
            procs.any {
                it.processName == packageName &&
                    it.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun postDispatchNotification(
        title: String,
        body: String,
        data: Map<String, String>
    ) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val type = data["type"] ?: ""
        val isEmergency = type == "SOS"
        val channelId = if (isEmergency) CHANNEL_ID_EMERGENCY else CHANNEL_ID_DISPATCH

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val existing = nm.getNotificationChannel(channelId)
            if (existing == null) {
                val channelName = if (isEmergency) {
                    "SwiftRide Emergency SOS"
                } else {
                    "SwiftRide Ride Dispatch"
                }
                val ch = NotificationChannel(
                    channelId,
                    channelName,
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    enableVibration(true)
                    setShowBadge(true)
                }
                nm.createNotificationChannel(ch)
            }
        }

        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("swiftride_from_push", true)
            if (data.isNotEmpty()) {
                putExtra("swiftride_push_data_json", JSONObject(data).toString())
            }
            data["type"]?.let { putExtra("type", it) }
            data["rideId"]?.let { putExtra("rideId", it) }
        }

        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            (data["rideId"] ?: title).hashCode(),
            launchIntent,
            pendingFlags
        )

        val notification = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(if (isEmergency) NotificationCompat.CATEGORY_ALARM else NotificationCompat.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setContentIntent(contentIntent)
            .build()

        val notifId = (data["rideId"] ?: System.currentTimeMillis().toString()).hashCode()
        nm.notify(notifId, notification)
    }
}
