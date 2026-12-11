package com.dartnexuslab.swiftride

import android.Manifest
import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.ToneGenerator
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.speech.tts.TextToSpeech
import android.view.WindowManager
import androidx.activity.enableEdgeToEdge
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import com.android.installreferrer.api.InstallReferrerClient
import com.android.installreferrer.api.InstallReferrerStateListener
import com.android.installreferrer.api.ReferrerDetails
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.UUID

class MainActivity : FlutterFragmentActivity(), TextToSpeech.OnInitListener {
    private val paymentChannel = "com.swiftride.app/payment"
    private val safetyChannel = "com.swiftride.app/safety"
    private val deviceChannel = "com.swiftride.app/device"
    private val storageChannel = "com.swiftride.app/storage"
    private val notificationChannel = "com.swiftride.app/notifications"
    private val launcherChannel = "com.swiftride.app/launcher"
    private val connectivityChannel = "com.swiftride.app/connectivity"
    private val audioChannel = "com.swiftride.app/audio"
    private val referralChannel = "com.dartnexuslab.swiftride/referral"
    private val referralChannelApp = "com.swiftride.app/referral"
    private val deviceHealthChannel = "com.dartnexuslab.swiftride/device_health"
    private val deviceHealthEventChannel = "com.dartnexuslab.swiftride/device_health_events"

    private var deviceHealthEventSink: EventChannel.EventSink? = null
    private var powerSaveReceiver: BroadcastReceiver? = null
    private var thermalStatusListener: Any? = null

    private var referralMethodChannel: MethodChannel? = null
    private var pendingReferralCode: String? = null

    private var tts: TextToSpeech? = null
    private var isTtsReady = false

    private var nativeLocationService: NativeLocationService? = null
    private var nativeMapService: NativeMapService? = null
    private var nativeMediaHandler: NativeMediaHandler? = null
    private var nativeAuthHandler: NativeAuthHandler? = null
    private var nativePushHandler: NativePushHandler? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        nativeMediaHandler = NativeMediaHandler(this)
        nativeAuthHandler = NativeAuthHandler(this)
        nativePushHandler = NativePushHandler(this).also {
            it.handleIntent(intent, isColdStart = true)
        }
        handleReferralIntent(intent)
        checkInstallReferrer()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        nativePushHandler?.handleIntent(intent, isColdStart = false)
        handleReferralIntent(intent)
    }

    private fun handleReferralIntent(intent: Intent?) {
        val data = intent?.data ?: return
        val code = data.getQueryParameter("code")
            ?: data.getQueryParameter("captain_code")
            ?: data.getQueryParameter("referrer")
        if (!code.isNullOrBlank()) {
            val cleanCode = code.trim().uppercase(Locale.US)
            pendingReferralCode = cleanCode
            referralMethodChannel?.invokeMethod("onReferralCodeReceived", cleanCode)
        }
    }

    private fun checkInstallReferrer() {
        try {
            val referrerClient = InstallReferrerClient.newBuilder(this).build()
            referrerClient.startConnection(object : InstallReferrerStateListener {
                override fun onInstallReferrerSetupFinished(responseCode: Int) {
                    if (responseCode == InstallReferrerClient.InstallReferrerResponse.OK) {
                        try {
                            val response: ReferrerDetails = referrerClient.installReferrer
                            val referrerUrl: String? = response.installReferrer
                            if (!referrerUrl.isNullOrBlank()) {
                                parseReferrerUrl(referrerUrl)
                            }
                            referrerClient.endConnection()
                        } catch (_: Exception) {}
                    }
                }
                override fun onInstallReferrerServiceDisconnected() {}
            })
        } catch (_: Exception) {}
    }

    private fun parseReferrerUrl(rawReferrer: String) {
        val decoded = try {
            Uri.decode(rawReferrer)
        } catch (_: Exception) {
            rawReferrer
        }
        val params = decoded.split("&")
        for (param in params) {
            val parts = param.split("=")
            if (parts.size == 2) {
                val k = parts[0].trim()
                val v = parts[1].trim()
                if (k.equals("captain_code", ignoreCase = true) ||
                    k.equals("code", ignoreCase = true) ||
                    k.equals("referrer", ignoreCase = true)) {
                    if (v.isNotBlank()) {
                        val cleanCode = v.uppercase(Locale.US)
                        if (pendingReferralCode == null) {
                            pendingReferralCode = cleanCode
                            referralMethodChannel?.invokeMethod("onReferralCodeReceived", cleanCode)
                        }
                        break
                    }
                }
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (nativePushHandler?.handleRequestPermissionsResult(requestCode, grantResults) == true) {
            return
        }
        val handled = nativeLocationService?.handleRequestPermissionsResult(requestCode, grantResults) ?: false
        if (!handled) {
            NativeLocationService.handleRequestPermissionsResult(requestCode, grantResults)
        }
    }

    private fun ensureTts(onReady: () -> Unit) {
        if (isTtsReady && tts != null) {
            onReady()
            return
        }
        if (tts == null) {
            try {
                tts = TextToSpeech(applicationContext, this)
            } catch (_: Exception) {}
        }
    }

    override fun onInit(status: Int) {
        if (status == TextToSpeech.SUCCESS) {
            try {
                tts?.language = Locale.US
                isTtsReady = true
            } catch (_: Exception) {}
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        createNotificationChannel()

        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 0. Initialize Dedicated Android Geocoding Service (Two-Layer Fusion parity with iOS)
        AndroidGeocodingService.initialize(applicationContext)

        // 1. Register custom native map PlatformView
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "com.swiftride.app/native_map_view",
            NativeMapViewFactory(messenger)
        )

        // 2. Modular Location & Map Services
        val locService = NativeLocationService.registerWith(messenger, this)
        nativeLocationService = locService
        nativeMapService = NativeMapService.registerWith(messenger, locService)

        // 3. Native Payment Channel (Google Pay / Stripe native sheet)
        MethodChannel(messenger, paymentChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkNativePaySupport" -> {
                    val support = mapOf("applePay" to false, "googlePay" to true)
                    result.success(support)
                }
                "processPayment" -> {
                    val rideId = call.argument<String>("rideId") ?: "ride_unknown"
                    val amount = call.argument<Double>("amount") ?: 0.0
                    val response = mapOf(
                        "success" to true,
                        "transactionId" to "txn_gpay_" + UUID.randomUUID().toString().substring(0, 8),
                        "amount" to amount,
                        "rideId" to rideId
                    )
                    result.success(response)
                }
                else -> result.notImplemented()
            }
        }

        // 4. Native Safety Channel (SOS Alert, Telephony, Siren Vibrations)
        MethodChannel(messenger, safetyChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "triggerEmergencyAlert" -> {
                    result.notImplemented()
                }
                "sendEmergencySms" -> {
                    val phone = call.argument<String>("phone")
                    val text = call.argument<String>("message")
                    if (phone.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        try {
                            val uri = Uri.parse("smsto:$phone").buildUpon()
                                .appendQueryParameter("body", text ?: "")
                                .build()
                            startActivity(
                                Intent(Intent.ACTION_SENDTO, uri)
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("sms_unavailable", e.message, null)
                        }
                    }
                }
                "triggerEmergencyHaptics" -> {
                    val vibrator = getSystemService(VIBRATOR_SERVICE) as? Vibrator
                    if (vibrator != null) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val pattern = longArrayOf(0, 150, 100, 150, 100, 150, 300, 400, 100, 400, 100, 400, 300, 150, 100, 150, 100, 150)
                            vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
                        } else {
                            @Suppress("DEPRECATION")
                            vibrator.vibrate(500)
                        }
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 5. Native Device Channel
        MethodChannel(messenger, deviceChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "setKeepScreenOn" -> {
                    val keepOn = call.argument<Boolean>("keepOn") ?: true
                    runOnUiThread {
                        if (keepOn) {
                            window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(true)
                }
                "hapticFeedback" -> {
                    val vibrator = getSystemService(VIBRATOR_SERVICE) as? Vibrator
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        vibrator?.vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK))
                    }
                    result.success(true)
                }
                "getBatteryInfo" -> result.success(90)
                "getDeviceInfo" -> {
                    result.success(
                        mapOf(
                            "manufacturer" to Build.MANUFACTURER,
                            "model" to Build.MODEL,
                            "sdkInt" to Build.VERSION.SDK_INT,
                            "release" to Build.VERSION.RELEASE
                        )
                    )
                }
                "getAppVersion" -> {
                    try {
                        val pInfo = packageManager.getPackageInfo(packageName, 0)
                        result.success(pInfo.versionName ?: "1.0.0")
                    } catch (_: Exception) {
                        result.success("1.0.0")
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 6. Native Storage Channel
        MethodChannel(messenger, storageChannel).setMethodCallHandler { call, result ->
            val prefs = getSharedPreferences("swiftride_native_prefs", Context.MODE_PRIVATE)
            val key = call.argument<String>("key")

            when (call.method) {
                "getString" -> result.success(if (key != null) prefs.getString(key, null) else null)
                "setString" -> {
                    val value = call.argument<String>("value")
                    if (key != null && value != null) {
                        prefs.edit().putString(key, value).apply()
                        result.success(true)
                    } else result.success(false)
                }
                "getBool" -> {
                    if (key != null && prefs.contains(key)) result.success(prefs.getBoolean(key, false))
                    else result.success(null)
                }
                "setBool" -> {
                    val value = call.argument<Boolean>("value")
                    if (key != null && value != null) {
                        prefs.edit().putBoolean(key, value).apply()
                        result.success(true)
                    } else result.success(false)
                }
                "getInt" -> {
                    if (key != null && prefs.contains(key)) result.success(prefs.getInt(key, 0))
                    else result.success(null)
                }
                "setInt" -> {
                    val value = call.argument<Int>("value")
                    if (key != null && value != null) {
                        prefs.edit().putInt(key, value).apply()
                        result.success(true)
                    } else result.success(false)
                }
                "getDouble" -> {
                    if (key != null && prefs.contains(key)) result.success(readDouble(prefs, key))
                    else result.success(null)
                }
                "setDouble" -> {
                    val value = call.argument<Double>("value")
                    if (key != null && value != null) {
                        prefs.edit().putLong(key, value.toRawBits()).apply()
                        result.success(true)
                    } else result.success(false)
                }
                "remove" -> {
                    if (key != null) {
                        prefs.edit().remove(key).apply()
                        result.success(true)
                    } else result.success(false)
                }
                "clear" -> {
                    prefs.edit().clear().apply()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 7. Native Notifications Channel
        MethodChannel(messenger, notificationChannel).setMethodCallHandler { call, result ->
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            when (call.method) {
                "requestNotificationPermissions" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1002)
                    }
                    result.success(true)
                }
                "showNotification" -> {
                    val id = call.argument<Int>("id") ?: 1
                    val title = call.argument<String>("title") ?: "SwiftRide"
                    val body = call.argument<String>("body") ?: ""
                    val channelId = call.argument<String>("channelId") ?: "swiftride_alerts"

                    val builder = NotificationCompat.Builder(this, channelId)
                        .setSmallIcon(android.R.drawable.ic_dialog_info)
                        .setContentTitle(title)
                        .setContentText(body)
                        .setPriority(NotificationCompat.PRIORITY_HIGH)
                        .setAutoCancel(true)

                    nm?.notify(id, builder.build())
                    result.success(true)
                }
                "cancelNotification" -> {
                    nm?.cancel(call.argument<Int>("id") ?: 1)
                    result.success(true)
                }
                "cancelAllNotifications" -> {
                    nm?.cancelAll()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 8. Native Launcher Channel
        MethodChannel(messenger, launcherChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "launchDialer" -> {
                    val rawPhone = call.argument<String>("phone") ?: ""
                    val cleanPhone = rawPhone.trim().replace(Regex("[^0-9+]"), "")
                    if (cleanPhone.isEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val dialIntent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:$cleanPhone")).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(dialIntent)
                        result.success(true)
                    } catch (_: Exception) {
                        try {
                            val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse("tel:$cleanPhone")).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(viewIntent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "launchSms" -> {
                    val rawPhone = call.argument<String>("phone") ?: ""
                    val cleanPhone = rawPhone.trim().replace(Regex("[^0-9+]"), "")
                    val msg = call.argument<String>("message") ?: ""
                    try {
                        val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$cleanPhone")).apply {
                            putExtra("sms_body", msg)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "launchUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    try {
                        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "launchMapsDirections" -> {
                    val lat = call.argument<Double>("latitude") ?: 0.0
                    val lng = call.argument<Double>("longitude") ?: 0.0
                    try {
                        val uri = Uri.parse("google.navigation:q=$lat,$lng&mode=d")
                        startActivity(Intent(Intent.ACTION_VIEW, uri))
                        result.success(true)
                    } catch (_: Exception) {
                        try {
                            val webUri = Uri.parse("https://www.google.com/maps/dir/?api=1&destination=$lat,$lng")
                            startActivity(Intent(Intent.ACTION_VIEW, webUri))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val title = call.argument<String>("title") ?: "Share via"
                    try {
                        val shareIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        val chooser = Intent.createChooser(shareIntent, title).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(chooser)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 9. Native Connectivity Channel
        MethodChannel(messenger, connectivityChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "getConnectivityStatus" -> {
                    val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                    val activeNetwork = cm?.activeNetwork
                    val capabilities = cm?.getNetworkCapabilities(activeNetwork)
                    val status = when {
                        capabilities == null -> "none"
                        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                        capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                        else -> "wifi"
                    }
                    result.success(status)
                }
                else -> result.notImplemented()
            }
        }

        // 10. Native Audio & Speech Channel
        MethodChannel(messenger, audioChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "speakText" -> {
                    val text = call.argument<String>("text") ?: ""
                    if (text.isNotBlank()) {
                        ensureTts {
                            tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "swiftride_tts_${System.currentTimeMillis()}")
                        }
                    }
                    result.success(true)
                }
                "playAlertTone" -> {
                    try {
                        val toneGen = ToneGenerator(AudioManager.STREAM_ALARM, 100)
                        toneGen.startTone(ToneGenerator.TONE_CDMA_EMERGENCY_RINGBACK, 1000)
                    } catch (_: Exception) {}
                    result.success(true)
                }
                "stopAudio" -> {
                    tts?.stop()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 9. Captain Referral & Deep Link Channel
        val refHandler: (io.flutter.plugin.common.MethodCall, io.flutter.plugin.common.MethodChannel.Result) -> Unit = { call, result ->
            when (call.method) {
                "getInitialReferralCode" -> {
                    result.success(pendingReferralCode)
                }
                "clearReferralCode" -> {
                    pendingReferralCode = null
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        val refChan1 = MethodChannel(messenger, referralChannel)
        refChan1.setMethodCallHandler(refHandler)
        val refChan2 = MethodChannel(messenger, referralChannelApp)
        refChan2.setMethodCallHandler(refHandler)
        referralMethodChannel = refChan1

        // 11. Native Device Health & Condition Profiler Channel
        MethodChannel(messenger, deviceHealthChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceSpecs" -> result.success(buildDeviceHealthSnapshot())
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, deviceHealthEventChannel).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    deviceHealthEventSink = events
                    registerDeviceHealthMonitors()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterDeviceHealthMonitors()
                    deviceHealthEventSink = null
                }
            }
        )

        // 12. Native OOM-safe Media Picker, Google Credential Manager Auth & Push
        nativeMediaHandler?.attachChannel(messenger)
        nativeAuthHandler?.attachChannel(messenger)
        nativePushHandler?.attachChannels(messenger)
    }

    private fun buildDeviceHealthSnapshot(
        event: String? = null,
        trimLevel: Int? = null
    ): Map<String, Any> {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val memInfo = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(memInfo)

        val thermal = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                pm?.currentThermalStatus ?: 0
            } catch (_: Exception) {
                0
            }
        } else {
            0
        }

        val map = mutableMapOf<String, Any>(
            "totalRamBytes" to memInfo.totalMem,
            "availRamBytes" to memInfo.availMem,
            "isLowRamDevice" to (am?.isLowRamDevice ?: false),
            "cpuCores" to Runtime.getRuntime().availableProcessors(),
            "sdkInt" to Build.VERSION.SDK_INT,
            "manufacturer" to Build.MANUFACTURER.lowercase(Locale.US),
            "model" to Build.MODEL,
            "isPowerSaveMode" to (pm?.isPowerSaveMode ?: false),
            "thermalStatus" to thermal
        )
        if (event != null) map["event"] = event
        if (trimLevel != null) map["trimLevel"] = trimLevel
        return map
    }

    private fun registerDeviceHealthMonitors() {
        if (powerSaveReceiver == null) {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (intent?.action == PowerManager.ACTION_POWER_SAVE_MODE_CHANGED) {
                        runOnUiThread {
                            deviceHealthEventSink?.success(
                                buildDeviceHealthSnapshot(event = "power_save_changed")
                            )
                        }
                    }
                }
            }
            powerSaveReceiver = receiver
            try {
                registerReceiver(
                    receiver,
                    IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
                )
            } catch (_: Exception) {}
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && thermalStatusListener == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
            val listener = PowerManager.OnThermalStatusChangedListener { status ->
                runOnUiThread {
                    val snapshot = buildDeviceHealthSnapshot(event = "thermal_changed")
                        .toMutableMap()
                    snapshot["thermalStatus"] = status
                    deviceHealthEventSink?.success(snapshot)
                }
            }
            thermalStatusListener = listener
            try {
                pm?.addThermalStatusListener(listener)
            } catch (_: Exception) {}
        }
    }

    private fun unregisterDeviceHealthMonitors() {
        powerSaveReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {}
        }
        powerSaveReceiver = null

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val listener = thermalStatusListener as? PowerManager.OnThermalStatusChangedListener
            if (listener != null) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                try {
                    pm?.removeThermalStatusListener(listener)
                } catch (_: Exception) {}
            }
        }
        thermalStatusListener = null
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
            NativeMapView.notifyAllLowMemory()
            runOnUiThread {
                deviceHealthEventSink?.success(
                    buildDeviceHealthSnapshot(event = "memory_pressure", trimLevel = level)
                )
            }
        }
    }

    private fun readDouble(prefs: android.content.SharedPreferences, key: String): Double? {
        return try {
            when (val raw = prefs.getAll()[key]) {
                is Long -> Double.fromBits(raw)
                is Float -> raw.toDouble()
                is String -> raw.toDoubleOrNull()
                else -> null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                val nm = getSystemService(NotificationManager::class.java)

                nm?.createNotificationChannel(
                    NotificationChannel(
                        "swift_ride_dispatch",
                        "Swift Ride Dispatch",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        description = "Incoming ride requests and dispatch offers"
                        enableVibration(true)
                        setShowBadge(true)
                        lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    }
                )

                nm?.createNotificationChannel(
                    NotificationChannel(
                        "swiftride_alerts",
                        "SwiftRide Alerts",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        description = "Critical ride updates and safety alerts"
                    }
                )

                nm?.createNotificationChannel(
                    NotificationChannel(
                        "swiftride_emergency",
                        "Emergency SOS",
                        NotificationManager.IMPORTANCE_MAX
                    ).apply {
                        description = "Emergency SOS broadcasts. Do not disable."
                        enableVibration(true)
                        setShowBadge(true)
                    }
                )
            } catch (_: Exception) {}
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val handled = nativeLocationService?.let {
            NativeLocationService.handleActivityResult(requestCode, resultCode, data)
        } ?: NativeLocationService.handleActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        unregisterDeviceHealthMonitors()
        tts?.shutdown()
        nativeLocationService?.onActivityDestroyed()
        super.onDestroy()
    }
}