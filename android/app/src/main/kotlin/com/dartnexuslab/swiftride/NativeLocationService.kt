package com.dartnexuslab.swiftride

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Address
import android.location.Geocoder
import android.location.Location
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.telephony.TelephonyManager
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.ResolvableApiException
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.LocationSettingsRequest
import com.google.android.gms.location.Priority
import com.google.android.gms.tasks.CancellationTokenSource
import com.google.firebase.FirebaseApp
import com.google.firebase.database.FirebaseDatabase
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.FirebaseFirestore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Android Location Service and Foreground Service for live driver telemetry.
 *
 * Provides:
 * 1. Background/swipe-kill survival with minimal battery drain via START_STICKY
 *    and onTaskRemoved lifecycle handling.
 * 2. Three-tier adaptive movement-based GPS polling via FusedLocationProviderClient.
 * 3. Direct Firebase Realtime Database & Cloud Firestore telemetry sync when Flutter
 *    isolate is detached or swiped away.
 * 4. Manual-only offline policy (adaptive low-power polling when stationary; never auto-sleeps).
 * 5. MethodChannel API for permissions, fast-fix geolocation, and native geocoding.
 */
class NativeLocationService() : Service(), MethodChannel.MethodCallHandler, SensorEventListener {

    private var fusedClientInternal: FusedLocationProviderClient? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private var locationCallback: LocationCallback? = null
    private var continuousLocationManagerListener: android.location.LocationListener? = null
    private var networkLocationListener: android.location.LocationListener? = null
    private var sensorManager: SensorManager? = null
    private var linearAccelSensor: Sensor? = null
    @Volatile
    private var lastMotionSensorTimestamp: Long = 0L
    @Volatile
    private var isDeviceVibratingOrMoving: Boolean = false
    private var lastValidGnssTimestamp: Long = 0L
    private var hasValidGnssFix: Boolean = false
    private var isNetworkFusionActive: Boolean = false
    private var lastNetworkAnchor: Location? = null
    private var lastSignificantMoveTimestamp: Long = System.currentTimeMillis()
    private var lastSignificantLocation: Location? = null
    private var lastFirestoreSyncLocation: Location? = null
    private var currentTier: Int = TIER_IDLE
    private var isAppTaskRemoved: Boolean = false

    constructor(activity: Activity) : this() {
        currentActivity = WeakReference(activity)
    }

    companion object {
        const val PERMISSION_REQUEST_CODE = 1001
        const val BACKGROUND_PERMISSION_REQUEST_CODE = 1003
        const val REQUEST_CHECK_SETTINGS = 1004
        const val PRIMARY_CHANNEL = "com.swiftride.app/location"
        const val ALT_CHANNEL = "com.dartnexuslab.swiftride/location"

        const val PREFS_NAME = "swift_ride_driver_state"
        const val KEY_IS_DRIVER_ONLINE = "is_driver_online"
        const val KEY_STATE_UPDATED_AT_MS = "driver_state_updated_at_ms"
        const val ACTION_REPOST_NOTIFICATION = "com.dartnexuslab.swiftride.ACTION_REPOST_NOTIFICATION"
        const val KEY_DRIVER_UID = "driver_uid"
        const val KEY_HAS_ACTIVE_RIDE = "has_active_ride"
        const val KEY_HAS_REQUESTED_PERMISSION = "has_requested_location_permission"

        const val NOTIFICATION_CHANNEL_ID = "swift_ride_driver_location"
        const val NOTIFICATION_ID = 8801

        const val ACTION_GO_OFFLINE = "com.dartnexuslab.swiftride.ACTION_GO_OFFLINE"
        const val ACTION_START_TRACKING = "com.dartnexuslab.swiftride.ACTION_START_TRACKING"
        const val ACTION_STOP_TRACKING = "com.dartnexuslab.swiftride.ACTION_STOP_TRACKING"

        const val TIER_IDLE = 0
        const val TIER_ACTIVE_TRIP = 1
        const val TIER_ONLINE_MOVING = 2
        const val TIER_STATIONARY = 3

        @Volatile
        var serviceInstance: NativeLocationService? = null

        @Volatile
        var currentActivity: WeakReference<Activity>? = null

        @Volatile
        var primaryChannel: MethodChannel? = null

        @Volatile
        var altChannel: MethodChannel? = null

        private var pendingPermissionResult: MethodChannel.Result? = null
        private var pendingSettingsResult: MethodChannel.Result? = null

        fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
            if (requestCode == REQUEST_CHECK_SETTINGS) {
                val success = resultCode == Activity.RESULT_OK
                pendingSettingsResult?.success(success)
                pendingSettingsResult = null
                return true
            }
            return false
        }

        fun handleRequestPermissionsResult(
            requestCode: Int,
            grantResults: IntArray
        ): Boolean {
            if (requestCode == PERMISSION_REQUEST_CODE || requestCode == BACKGROUND_PERMISSION_REQUEST_CODE) {
                val granted = grantResults.isNotEmpty() &&
                    grantResults.any { it == PackageManager.PERMISSION_GRANTED }
                pendingPermissionResult?.success(granted)
                pendingPermissionResult = null
                return true
            }
            return false
        }

        fun registerWith(messenger: BinaryMessenger, activity: Activity): NativeLocationService {
            AndroidGeocodingService.initialize(activity.applicationContext)
            currentActivity = WeakReference(activity)
            val pChan = MethodChannel(messenger, PRIMARY_CHANNEL)
            val aChan = MethodChannel(messenger, ALT_CHANNEL)
            primaryChannel = pChan
            altChannel = aChan

            val instance = serviceInstance ?: NativeLocationService(activity)
            pChan.setMethodCallHandler(instance)
            aChan.setMethodCallHandler(instance)
            return instance
        }
    }

    private fun getActiveContext(): Context {
        return currentActivity?.get()?.applicationContext ?: applicationContext ?: this
    }

    private fun getFusedClient(): FusedLocationProviderClient {
        fusedClientInternal?.let { return it }
        val client = LocationServices.getFusedLocationProviderClient(getActiveContext())
        fusedClientInternal = client
        return client
    }

    override fun onCreate() {
        super.onCreate()
        serviceInstance = this
        fusedClientInternal = LocationServices.getFusedLocationProviderClient(this)
        ensureNotificationChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        serviceInstance = this
        val action = intent?.action

        if (action == ACTION_GO_OFFLINE) {
            setDriverOfflineDirectly()
            stopForegroundCompat()
            stopSelf()
            return START_NOT_STICKY
        }

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val isOnline = prefs.getBoolean(KEY_IS_DRIVER_ONLINE, false)

        if (isOnline) {
            startInForeground()
            applyAdaptiveLocationRequest()
        }

        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        isAppTaskRemoved = true
        currentActivity = null
        primaryChannel = null
        altChannel = null

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val isOnline = prefs.getBoolean(KEY_IS_DRIVER_ONLINE, false)

        if (isOnline) {
            // Keep alive in native foreground service when swiped from Recent Apps
            startInForeground()
            applyAdaptiveLocationRequest()
        } else {
            // Offline: shut down immediately to free all resources
            stopForegroundCompat()
            stopSelf()
        }
    }

    fun onActivityDestroyed() {
        currentActivity = null
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val isOnline = prefs.getBoolean(KEY_IS_DRIVER_ONLINE, false)
        if (!isOnline) {
            stopContinuousUpdates()
        }
    }

    override fun onDestroy() {
        stopContinuousUpdates()
        serviceInstance = null
        super.onDestroy()
    }

    // --------------------------------------------------------------------------
    // Foreground Notification & Shade Controls
    // --------------------------------------------------------------------------

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ctx = getActiveContext()
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            val channel = NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "Swift Ride Driver Telemetry",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps driver online and reachable for ride requests in the background"
                setShowBadge(false)
            }
            nm?.createNotificationChannel(channel)
        }
    }

    private fun buildForegroundNotification(): Notification {
        ensureNotificationChannel()
        val ctx = getActiveContext()

        val openAppIntent = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
            ?: Intent(ctx, MainActivity::class.java)
        val openAppPendingIntent = PendingIntent.getActivity(
            ctx,
            0,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val goOfflineIntent = Intent(ctx, NativeLocationService::class.java).apply {
            action = ACTION_GO_OFFLINE
        }
        val goOfflinePendingIntent = PendingIntent.getService(
            ctx,
            1,
            goOfflineIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val repostIntent = Intent(ctx, NativeLocationService::class.java).apply {
            action = ACTION_REPOST_NOTIFICATION
        }
        val repostPendingIntent = PendingIntent.getService(
            ctx,
            2,
            repostIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(ctx, NOTIFICATION_CHANNEL_ID)
            .setContentTitle("Swift Ride: Online for rides")
            .setContentText("Broadcasting live location for ride dispatch")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(openAppPendingIntent)
            .setDeleteIntent(repostPendingIntent)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .addAction(
                0,
                "Go Offline",
                goOfflinePendingIntent
            )
            .build()
    }

    private fun startInForeground() {
        try {
            val notification = buildForegroundNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {}
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {}
    }

    // --------------------------------------------------------------------------
    // Adaptive Movement-Based GPS Polling
    // --------------------------------------------------------------------------

    fun applyAdaptiveLocationRequest() {
        if (!hasLocationPermission()) return

        val ctx = getActiveContext()
        val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val hasActiveRide = prefs.getBoolean(KEY_HAS_ACTIVE_RIDE, false)
        val isOnline = prefs.getBoolean(KEY_IS_DRIVER_ONLINE, false)

        if (!isOnline && !hasActiveRide) {
            stopContinuousUpdates()
            return
        }

        val targetTier = when {
            hasActiveRide -> TIER_ACTIVE_TRIP
            isStationary() -> TIER_STATIONARY
            else -> TIER_ONLINE_MOVING
        }

        if (targetTier == currentTier && locationCallback != null) {
            return
        }

        currentTier = targetTier

        val (priority, interval, minDistance) = when (targetTier) {
            TIER_ACTIVE_TRIP -> Triple(
                Priority.PRIORITY_HIGH_ACCURACY,
                2500L,
                5f
            )
            TIER_ONLINE_MOVING -> Triple(
                Priority.PRIORITY_HIGH_ACCURACY,
                3000L,
                10f
            )
            TIER_STATIONARY -> Triple(
                Priority.PRIORITY_BALANCED_POWER_ACCURACY,
                30000L,
                25f
            )
            else -> Triple(
                Priority.PRIORITY_BALANCED_POWER_ACCURACY,
                10000L,
                20f
            )
        }

        stopLocationUpdatesInternal()

        val request = LocationRequest.Builder(priority, interval)
            .setMinUpdateIntervalMillis(interval / 2)
            .setMinUpdateDistanceMeters(minDistance)
            .build()

        val callback = object : LocationCallback() {
            override fun onLocationResult(locationResult: LocationResult) {
                val loc = locationResult.lastLocation ?: return
                if (isValidFix(loc)) {
                    handleNewLocation(loc)
                }
            }
        }
        locationCallback = callback

        try {
            getFusedClient().requestLocationUpdates(request, callback, Looper.getMainLooper())
        } catch (_: SecurityException) {
        } catch (_: ApiException) {
        } catch (_: IllegalStateException) {
        } catch (_: Exception) {}

        // Parallel fallback via LocationManager for aggressive OEMs (Infinix, Xiaomi, etc.)
        // Demand-gated Network policy: GPS_PROVIDER runs when not stationary;
        // NETWORK_PROVIDER is enabled ONLY for cold start, >45s atRest battery saver,
        // or >5s GNSS dropout.
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (lm != null) {
            val lmListener = object : android.location.LocationListener {
                override fun onLocationChanged(loc: Location) {
                    if (isValidFix(loc)) {
                        handleNewLocation(loc)
                    }
                }
                override fun onProviderEnabled(p: String) {}
                override fun onProviderDisabled(p: String) {}
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
            }
            continuousLocationManagerListener = lmListener
            try {
                @Suppress("MissingPermission")
                if (targetTier != TIER_STATIONARY && lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                    lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, interval, minDistance, lmListener, Looper.getMainLooper())
                }
            } catch (_: Exception) {}

            // Cold start or stationary battery saver -> enable demand-gated network fusion
            if (!hasValidGnssFix || targetTier == TIER_STATIONARY) {
                enableNetworkFusion(
                    lm,
                    intervalMs = if (targetTier == TIER_STATIONARY) 30000L else 3000L,
                    minDistanceM = if (targetTier == TIER_STATIONARY) 25f else 0f
                )
            }
        }
        registerLinearAccelerationSensor(ctx)
    }

    private fun enableNetworkFusion(lm: LocationManager, intervalMs: Long, minDistanceM: Float) {
        if (isNetworkFusionActive) return
        try {
            if (!lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) return
            val netListener = object : android.location.LocationListener {
                override fun onLocationChanged(loc: Location) {
                    lastNetworkAnchor = loc
                    if (isValidFix(loc, maxAccuracyMeters = 150f)) {
                        handleNewLocation(loc)
                    }
                }
                override fun onProviderEnabled(p: String) {}
                override fun onProviderDisabled(p: String) {}
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
            }
            networkLocationListener = netListener
            @Suppress("MissingPermission")
            lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, intervalMs, minDistanceM, netListener, Looper.getMainLooper())
            isNetworkFusionActive = true
        } catch (_: Exception) {}
    }

    private fun disableNetworkFusion(lm: LocationManager?) {
        if (!isNetworkFusionActive) return
        try {
            networkLocationListener?.let { lm?.removeUpdates(it) }
        } catch (_: Exception) {}
        networkLocationListener = null
        isNetworkFusionActive = false
    }

    private fun registerLinearAccelerationSensor(ctx: Context) {
        try {
            if (sensorManager == null) {
                sensorManager = ctx.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
                linearAccelSensor = sensorManager?.getDefaultSensor(Sensor.TYPE_LINEAR_ACCELERATION)
            }
            linearAccelSensor?.let { sensor ->
                sensorManager?.registerListener(this, sensor, SensorManager.SENSOR_DELAY_NORMAL)
            }
        } catch (_: Exception) {}
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event?.sensor?.type != Sensor.TYPE_LINEAR_ACCELERATION) return
        val ax = event.values[0]
        val ay = event.values[1]
        val az = event.values[2]
        val magnitude = kotlin.math.sqrt((ax * ax + ay * ay + az * az).toDouble())
        val now = System.currentTimeMillis()
        if (magnitude > 0.45) {
            lastMotionSensorTimestamp = now
            isDeviceVibratingOrMoving = true
            if (currentTier == TIER_STATIONARY) {
                lastSignificantMoveTimestamp = now
                mainHandler.post { applyAdaptiveLocationRequest() }
            }
        } else if (now - lastMotionSensorTimestamp > 3000L) {
            isDeviceVibratingOrMoving = false
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun isStationary(): Boolean {
        val elapsed = System.currentTimeMillis() - lastSignificantMoveTimestamp
        return elapsed > 45_000L
    }

    private fun handleNewLocation(loc: Location) {
        val now = System.currentTimeMillis()
        val ctx = getActiveContext()
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        val isGnssHealthy = loc.provider != LocationManager.NETWORK_PROVIDER && loc.accuracy <= 25f

        if (isGnssHealthy) {
            hasValidGnssFix = true
            lastValidGnssTimestamp = now
            // Turn OFF Network fusion the moment healthy GNSS <= 25m locks while moving/crawling
            if (currentTier != TIER_STATIONARY && isNetworkFusionActive) {
                disableNetworkFusion(lm)
            }
        } else if (currentTier != TIER_STATIONARY && lastValidGnssTimestamp > 0L && (now - lastValidGnssTimestamp) > 5000L) {
            // Urban canyon / satellite dropout (>5s stale GNSS) -> temporary Network bridge
            if (lm != null && !isNetworkFusionActive) {
                enableNetworkFusion(lm, intervalMs = 3000L, minDistanceM = 5f)
            }
        }

        // Indoor multipath anchor: suppress 30-60m reflection spikes while atRest
        val netAnchor = lastNetworkAnchor
        if (currentTier == TIER_STATIONARY && loc.provider == LocationManager.GPS_PROVIDER && loc.accuracy > 25f && netAnchor != null) {
            if (loc.distanceTo(netAnchor) < 20f) {
                loc.speed = 0f
            }
        }

        val lastSignificant = lastSignificantLocation

        // Suppress redundant rapid callbacks from dual-engine race
        if (lastSignificant != null && loc.latitude == lastSignificant.latitude &&
            loc.longitude == lastSignificant.longitude && (now - lastSignificantMoveTimestamp) < 1000L) {
            return
        }

        if (lastSignificant == null) {
            lastSignificantLocation = loc
            lastSignificantMoveTimestamp = now
        } else {
            val dist = loc.distanceTo(lastSignificant)
            if (dist >= 25f) {
                lastSignificantLocation = loc
                lastSignificantMoveTimestamp = now
                if (currentTier == TIER_STATIONARY) {
                    // Resumed movement: transition out of stationary tier
                    applyAdaptiveLocationRequest()
                }
            } else {
                val elapsed = now - lastSignificantMoveTimestamp
                val prefs = getActiveContext().getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val hasActiveRide = prefs.getBoolean(KEY_HAS_ACTIVE_RIDE, false)

                // Confirmed atRest (>45s with <25m displacement): drop to low-power Network/Balanced watch
                // Manual-only offline policy: never auto-sleep or stopSelf() when stationary.
                if (!hasActiveRide && elapsed > 45_000L && currentTier != TIER_STATIONARY) {
                    applyAdaptiveLocationRequest()
                }
            }
        }

        val payload = serializeLocation(loc)

        // If Flutter isolate is attached, invoke method on Flutter channel
        val hasChannel = primaryChannel != null || altChannel != null
        if (hasChannel && !isAppTaskRemoved) {
            mainHandler.post {
                primaryChannel?.invokeMethod("onLocationUpdate", payload)
                altChannel?.invokeMethod("onLocationUpdate", payload)
            }
        } else {
            // App swiped away / detached isolate: write direct native telemetry to Firebase
            syncLocationDirectlyToFirebase(loc)
        }
    }

    // --------------------------------------------------------------------------
    // Direct Native Telemetry Sync (Realtime Database & Cloud Firestore)
    // --------------------------------------------------------------------------

    private fun syncLocationDirectlyToFirebase(location: Location) {
        val ctx = getActiveContext()
        val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val driverUid = prefs.getString(KEY_DRIVER_UID, "") ?: ""
        if (driverUid.isBlank()) return

        try {
            if (FirebaseApp.getApps(ctx).isEmpty()) {
                FirebaseApp.initializeApp(ctx)
            }

            val timestamp = System.currentTimeMillis()
            val lat = location.latitude
            val lng = location.longitude
            val heading = location.bearing.toDouble()
            val speed = location.speed.toDouble()

            // 1. Direct Realtime Database write: driver_locations/{driver_uid}
            val rtdb = FirebaseDatabase.getInstance()
            val locMap = mapOf(
                "lat" to lat,
                "lng" to lng,
                "heading" to heading,
                "speed" to speed,
                "timestamp" to timestamp,
                "updatedAt" to timestamp,
                "isOnline" to true
            )
            rtdb.reference.child("driver_locations").child(driverUid).setValue(locMap)

            // 2. Direct Firestore update: drivers/{driver_uid}.currentLocation when moved >= 25m
            val lastSync = lastFirestoreSyncLocation
            if (lastSync == null || location.distanceTo(lastSync) >= 25f) {
                lastFirestoreSyncLocation = location
                val geohash = Geohash.encode(lat, lng, 7)
                val firestore = FirebaseFirestore.getInstance()
                val currentLocMap = mapOf(
                    "lat" to lat,
                    "lng" to lng,
                    "geohash" to geohash,
                    "lastSeenAt" to FieldValue.serverTimestamp()
                )
                firestore.collection("drivers").document(driverUid)
                    .update("currentLocation", currentLocMap)
            }
        } catch (_: Exception) {}
    }

    private fun setDriverOfflineDirectly() {
        val ctx = getActiveContext()
        val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val driverUid = prefs.getString(KEY_DRIVER_UID, "") ?: ""
        val nowMs = System.currentTimeMillis()
        prefs.edit()
            .putBoolean(KEY_IS_DRIVER_ONLINE, false)
            .putLong(KEY_STATE_UPDATED_AT_MS, nowMs)
            .apply()

        if (driverUid.isNotBlank()) {
            ctx.getSharedPreferences("swiftride_native_prefs", Context.MODE_PRIVATE)
                .edit()
                .putBoolean("driver_explicitly_offline_$driverUid", true)
                .apply()
        }

        if (driverUid.isNotBlank()) {
            try {
                if (FirebaseApp.getApps(ctx).isEmpty()) {
                    FirebaseApp.initializeApp(ctx)
                }
                FirebaseFirestore.getInstance().collection("drivers").document(driverUid)
                    .update("isOnline", false)
                FirebaseDatabase.getInstance().reference
                    .child("driver_locations").child(driverUid).child("isOnline").setValue(false)
            } catch (_: Exception) {}
        }

        mainHandler.post {
            primaryChannel?.invokeMethod("onDriverWentOffline", null)
            altChannel?.invokeMethod("onDriverWentOffline", null)
        }
    }

    private fun stopLocationUpdatesInternal() {
        locationCallback?.let {
            try {
                getFusedClient().removeLocationUpdates(it)
            } catch (_: SecurityException) {
            } catch (_: ApiException) {
            } catch (_: IllegalStateException) {
            } catch (_: Exception) {}
        }
        locationCallback = null

        continuousLocationManagerListener?.let {
            try {
                val lm = getActiveContext().getSystemService(Context.LOCATION_SERVICE) as? LocationManager
                lm?.removeUpdates(it)
            } catch (_: Exception) {}
        }
        continuousLocationManagerListener = null

        val lm = getActiveContext().getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        disableNetworkFusion(lm)
        try {
            sensorManager?.unregisterListener(this)
        } catch (_: Exception) {}
        isDeviceVibratingOrMoving = false
    }

    fun stopContinuousUpdates() {
        stopLocationUpdatesInternal()
        currentTier = TIER_IDLE
    }

    // --------------------------------------------------------------------------
    // Permissions & Geocoding Methods
    // --------------------------------------------------------------------------

    fun hasLocationPermission(): Boolean {
        val ctx = getActiveContext()
        val fine = ContextCompat.checkSelfPermission(
            ctx, Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        val coarse = ContextCompat.checkSelfPermission(
            ctx, Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        return fine || coarse
    }

    fun hasBackgroundLocationPermission(): Boolean {
        return hasLocationPermission()
    }

    fun isPermissionPermanentlyDenied(): Boolean {
        if (hasLocationPermission()) return false
        val ctx = getActiveContext()
        val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val hasRequestedBefore = prefs.getBoolean(KEY_HAS_REQUESTED_PERMISSION, false)
        if (!hasRequestedBefore) return false
        val act = currentActivity?.get() ?: return false
        val showFine = ActivityCompat.shouldShowRequestPermissionRationale(
            act, Manifest.permission.ACCESS_FINE_LOCATION
        )
        val showCoarse = ActivityCompat.shouldShowRequestPermissionRationale(
            act, Manifest.permission.ACCESS_COARSE_LOCATION
        )
        return !showFine && !showCoarse
    }

    @Suppress("DEPRECATION")
    private fun isLocationServicesEnabled(ctx: Context): Boolean {
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return lm?.isLocationEnabled ?: false
        }
        val mode = try {
            Settings.Secure.getInt(
                ctx.contentResolver,
                Settings.Secure.LOCATION_MODE,
                Settings.Secure.LOCATION_MODE_OFF
            )
        } catch (_: Exception) {
            Settings.Secure.LOCATION_MODE_OFF
        }
        val gpsEnabled = lm?.isProviderEnabled(LocationManager.GPS_PROVIDER) ?: false
        val networkEnabled = lm?.isProviderEnabled(LocationManager.NETWORK_PROVIDER) ?: false
        return mode != Settings.Secure.LOCATION_MODE_OFF || gpsEnabled || networkEnabled
    }

    @Suppress("DEPRECATION")
    private fun isDeviceOnlyLocationMode(ctx: Context): Boolean {
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        val gpsEnabled = lm?.isProviderEnabled(LocationManager.GPS_PROVIDER) ?: false
        val networkEnabled = lm?.isProviderEnabled(LocationManager.NETWORK_PROVIDER) ?: false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            val mode = try {
                Settings.Secure.getInt(
                    ctx.contentResolver,
                    Settings.Secure.LOCATION_MODE,
                    Settings.Secure.LOCATION_MODE_OFF
                )
            } catch (_: Exception) {
                Settings.Secure.LOCATION_MODE_OFF
            }
            if (mode == Settings.Secure.LOCATION_MODE_SENSORS_ONLY) {
                return true
            }
        }
        return gpsEnabled && !networkEnabled
    }

    private fun isPlayServicesAvailable(ctx: Context): Boolean {
        return try {
            GoogleApiAvailability.getInstance()
                .isGooglePlayServicesAvailable(ctx) == ConnectionResult.SUCCESS
        } catch (_: Exception) {
            false
        }
    }

    fun handleRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray
    ): Boolean {
        if (requestCode == PERMISSION_REQUEST_CODE || requestCode == BACKGROUND_PERMISSION_REQUEST_CODE) {
            val granted = grantResults.isNotEmpty() &&
                grantResults.any { it == PackageManager.PERMISSION_GRANTED }
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
            return true
        }
        return false
    }

    // --------------------------------------------------------------------------
    // MethodCallHandler Implementation
    // --------------------------------------------------------------------------

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = getActiveContext()
        when (call.method) {
            "checkLocationPermissions" -> {
                result.success(hasLocationPermission())
            }

            "checkBackgroundLocationPermission" -> {
                result.success(hasBackgroundLocationPermission())
            }

            "requestLocationPermissions" -> {
                if (hasLocationPermission()) {
                    result.success(true)
                } else {
                    val act = currentActivity?.get()
                    if (act != null) {
                        ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                            .edit()
                            .putBoolean(KEY_HAS_REQUESTED_PERMISSION, true)
                            .apply()
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            act,
                            arrayOf(
                                Manifest.permission.ACCESS_FINE_LOCATION,
                                Manifest.permission.ACCESS_COARSE_LOCATION
                            ),
                            PERMISSION_REQUEST_CODE
                        )
                    } else {
                        result.success(false)
                    }
                }
            }

            "requestBackgroundLocationPermission" -> {
                result.success(hasLocationPermission())
            }

            "getCurrentLocation" -> {
                if (!hasLocationPermission()) {
                    val code = if (isPermissionPermanentlyDenied()) {
                        "PERMISSION_PERMANENTLY_DENIED"
                    } else {
                        "PERMISSION_DENIED"
                    }
                    result.error(
                        code,
                        "Location permission not granted.",
                        null
                    )
                    return
                }
                fetchCurrentLocation(result)
            }

            "getDeviceRegionSignals" -> {
                result.success(getDeviceRegionSignals())
            }

            "startLocationUpdates" -> {
                val mode = call.argument<String>("mode") ?: "balanced"
                val isOnline = call.argument<Boolean>("isOnline")
                val driverUid = call.argument<String>("driverUid")
                val hasActive = call.argument<Boolean>("hasActiveRide")

                val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val editor = prefs.edit()
                if (isOnline != null) editor.putBoolean(KEY_IS_DRIVER_ONLINE, isOnline)
                if (driverUid != null) editor.putString(KEY_DRIVER_UID, driverUid)
                if (hasActive != null) editor.putBoolean(KEY_HAS_ACTIVE_RIDE, hasActive)
                editor.apply()

                if (isOnline == true) {
                    ensureServiceStarted(ctx)
                }
                applyAdaptiveLocationRequest()
                result.success(true)
            }

            "stopLocationUpdates" -> {
                stopContinuousUpdates()
                result.success(true)
            }

            "setDriverOnlineState" -> {
                val isOnline = call.argument<Boolean>("isOnline") ?: false
                val driverUid = call.argument<String>("driverUid") ?: ""

                val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.edit()
                    .putBoolean(KEY_IS_DRIVER_ONLINE, isOnline)
                    .putString(KEY_DRIVER_UID, driverUid)
                    .putLong(KEY_STATE_UPDATED_AT_MS, System.currentTimeMillis())
                    .apply()

                if (isOnline) {
                    ensureServiceStarted(ctx)
                    applyAdaptiveLocationRequest()
                } else {
                    stopContinuousUpdates()
                    stopForegroundCompat()
                    serviceInstance?.stopSelf()
                }
                result.success(true)
            }

            "getDriverOnlineState" -> {
                val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                result.success(
                    mapOf(
                        "isOnline" to prefs.getBoolean(KEY_IS_DRIVER_ONLINE, false),
                        "driverUid" to (prefs.getString(KEY_DRIVER_UID, "") ?: ""),
                        "updatedAtMs" to prefs.getLong(KEY_STATE_UPDATED_AT_MS, 0L)
                    )
                )
            }

            "setHasActiveRide" -> {
                val hasActiveRide = call.argument<Boolean>("hasActiveRide") ?: false
                val prefs = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.edit().putBoolean(KEY_HAS_ACTIVE_RIDE, hasActiveRide).apply()
                applyAdaptiveLocationRequest()
                result.success(true)
            }

            "reverseGeocode" -> {
                val lat = call.argument<Number>("latitude")?.toDouble()
                val lng = call.argument<Number>("longitude")?.toDouble()
                if (lat == null || lng == null) {
                    result.error("INVALID_ARGS", "latitude and longitude required", null)
                    return
                }
                AndroidGeocodingService.shared.reverseGeocode(lat, lng) { address ->
                    result.success(address)
                }
            }

            "reverseGeocodeDetailed" -> {
                val lat = call.argument<Number>("latitude")?.toDouble()
                val lng = call.argument<Number>("longitude")?.toDouble()
                if (lat == null || lng == null) {
                    result.error("INVALID_ARGS", "latitude and longitude required", null)
                    return
                }
                AndroidGeocodingService.shared.reverseGeocodeDetailed(lat, lng) { map ->
                    result.success(map)
                }
            }

            "panReverseGeocode" -> {
                val lat = call.argument<Number>("latitude")?.toDouble()
                val lng = call.argument<Number>("longitude")?.toDouble()
                if (lat == null || lng == null) {
                    result.error("INVALID_ARGS", "latitude and longitude required", null)
                    return
                }
                AndroidGeocodingService.shared.panReverseGeocode(lat, lng) { map ->
                    result.success(map)
                }
            }

            "cancelPendingGeocode" -> {
                AndroidGeocodingService.shared.cancelPendingGeocode()
                result.success(true)
            }

            "promptLocationAccuracy" -> {
                promptLocationAccuracy(result)
            }

            "getLocationDiagnostics" -> {
                result.success(getLocationDiagnostics())
            }

            "requestIgnoreBatteryOptimizations" -> {
                requestIgnoreBatteryOptimizations(result)
            }

            "openOemAutoStartSettings" -> {
                openOemAutoStartSettings(result)
            }

            "openAppSettings" -> {
                openAppSettings(result)
            }

            "openLocationSettings" -> {
                openLocationSettings(result)
            }

            else -> result.notImplemented()
        }
    }

    private fun ensureServiceStarted(ctx: Context) {
        try {
            val serviceIntent = Intent(ctx, NativeLocationService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ContextCompat.startForegroundService(ctx, serviceIntent)
            } else {
                ctx.startService(serviceIntent)
            }
        } catch (_: Exception) {}
    }

    private fun isValidFix(loc: Location?, maxAccuracyMeters: Float = 200f): Boolean {
        if (loc == null) return false
        if (loc.latitude == 0.0 && loc.longitude == 0.0) return false
        if (loc.accuracy <= 0f || loc.accuracy > maxAccuracyMeters) return false
        return true
    }

    private fun fetchCurrentLocation(result: MethodChannel.Result) {
        if (!hasLocationPermission()) {
            val code = if (isPermissionPermanentlyDenied()) {
                "PERMISSION_PERMANENTLY_DENIED"
            } else {
                "PERMISSION_DENIED"
            }
            result.error(code, "Location permission missing", null)
            return
        }

        val ctx = getActiveContext()
        if (!isLocationServicesEnabled(ctx)) {
            result.error(
                "LOCATION_SERVICES_DISABLED",
                "Location services are turned off on this device.",
                null
            )
            return
        }

        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        val isLegacyOrDeviceOnly = Build.VERSION.SDK_INT <= Build.VERSION_CODES.Q ||
            isDeviceOnlyLocationMode(ctx)
        val maxCacheAgeMs = 900_000L // 15 minutes
        val maxCacheAccuracy = if (isLegacyOrDeviceOnly) 350f else 200f

        // 1. Instant Cache Seed Check: Inspect GPS_PROVIDER + NETWORK_PROVIDER + PASSIVE_PROVIDER
        val cachedCandidates = mutableListOf<Location>()
        try {
            lm?.let {
                @Suppress("MissingPermission")
                it.getLastKnownLocation(LocationManager.GPS_PROVIDER)?.let { l -> cachedCandidates.add(l) }
                @Suppress("MissingPermission")
                it.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)?.let { l -> cachedCandidates.add(l) }
                @Suppress("MissingPermission")
                it.getLastKnownLocation(LocationManager.PASSIVE_PROVIDER)?.let { l -> cachedCandidates.add(l) }
            }
        } catch (_: Exception) {}

        val now = System.currentTimeMillis()
        val freshCache = cachedCandidates
            .filter { isValidFix(it, maxCacheAccuracy) && (now - it.time) <= maxCacheAgeMs }
            .minByOrNull { it.accuracy }

        if (freshCache != null) {
            result.success(serializeLocation(freshCache))
            // Trigger background live refresh if cached fix is older than 30 seconds
            if ((now - freshCache.time) > 30_000L) {
                try {
                    if (isPlayServicesAvailable(ctx)) {
                        getFusedClient().getCurrentLocation(Priority.PRIORITY_HIGH_ACCURACY, null)
                    }
                } catch (_: SecurityException) {
                } catch (_: ApiException) {
                } catch (_: IllegalStateException) {
                } catch (_: Exception) {}
            }
            return
        }

        // 2. Parallel Triple-Source Race: FusedLocationProviderClient + LocationManager (GPS + Network)
        val completed = AtomicBoolean(false)
        val handler = Handler(Looper.getMainLooper())
        val cancellationTokenSource = CancellationTokenSource()
        var lmListenerRef: android.location.LocationListener? = null

        val cleanupAndFinish: (Location?, String?, String?) -> Unit = { loc, errCode, errMsg ->
            if (completed.compareAndSet(false, true)) {
                try {
                    cancellationTokenSource.cancel()
                } catch (_: Exception) {}

                lmListenerRef?.let { listener ->
                    try {
                        lm?.removeUpdates(listener)
                    } catch (_: Exception) {}
                }
                lmListenerRef = null

                if (loc != null) {
                    result.success(serializeLocation(loc))
                } else if (errCode != null) {
                    // Safe fallback to any valid cached coordinate before erroring
                    val fallback = cachedCandidates
                        .filter { isValidFix(it, 350f) && (System.currentTimeMillis() - it.time) <= 600_000L }
                        .minByOrNull { it.accuracy }
                    if (fallback != null) {
                        result.success(serializeLocation(fallback))
                    } else {
                        result.error(errCode, errMsg ?: "Location unavailable", null)
                    }
                }
            }
        }

        val lmListener = object : android.location.LocationListener {
            override fun onLocationChanged(loc: Location) {
                if (isValidFix(loc, maxCacheAccuracy)) {
                    cleanupAndFinish(loc, null, null)
                }
            }
            override fun onProviderEnabled(p: String) {}
            override fun onProviderDisabled(p: String) {}
            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(p: String?, s: Int, e: android.os.Bundle?) {}
        }
        lmListenerRef = lmListener

        // Start LocationManager race (GPS_PROVIDER + NETWORK_PROVIDER)
        try {
            lm?.let {
                @Suppress("MissingPermission")
                if (it.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                    it.requestLocationUpdates(LocationManager.GPS_PROVIDER, 500L, 0f, lmListener, Looper.getMainLooper())
                }
                @Suppress("MissingPermission")
                if (it.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                    it.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 500L, 0f, lmListener, Looper.getMainLooper())
                }
            }
        } catch (_: SecurityException) {
        } catch (_: Exception) {}

        // Simultaneously query FusedLocationProviderClient (guarded against Play Services gaps)
        if (isPlayServicesAvailable(ctx)) {
            try {
                getFusedClient().lastLocation.addOnSuccessListener { lastLoc ->
                    if (lastLoc != null && isValidFix(lastLoc, maxCacheAccuracy) &&
                        (System.currentTimeMillis() - lastLoc.time) <= maxCacheAgeMs) {
                        cleanupAndFinish(lastLoc, null, null)
                    }
                }.addOnFailureListener {
                    // LocationManager continues racing
                }
            } catch (_: SecurityException) {
            } catch (_: ApiException) {
            } catch (_: IllegalStateException) {
            } catch (_: Exception) {}

            try {
                getFusedClient().getCurrentLocation(
                    Priority.PRIORITY_HIGH_ACCURACY,
                    cancellationTokenSource.token
                ).addOnSuccessListener { loc ->
                    if (loc != null && isValidFix(loc, maxCacheAccuracy)) {
                        cleanupAndFinish(loc, null, null)
                    }
                }.addOnFailureListener {
                    // Fallback to balanced power accuracy while LocationManager continues racing
                    try {
                        getFusedClient().getCurrentLocation(
                            Priority.PRIORITY_BALANCED_POWER_ACCURACY,
                            cancellationTokenSource.token
                        ).addOnSuccessListener { balancedLoc ->
                            if (balancedLoc != null && isValidFix(balancedLoc, maxCacheAccuracy)) {
                                cleanupAndFinish(balancedLoc, null, null)
                            }
                        }
                    } catch (_: Exception) {}
                }
            } catch (_: SecurityException) {
            } catch (_: ApiException) {
            } catch (_: IllegalStateException) {
            } catch (_: Exception) {}
        }

        // 15-second cold-start window across all parallel providers
        val timeoutMs = 15_000L
        handler.postDelayed({
            cleanupAndFinish(
                null,
                "GPS_HARDWARE_TIMEOUT",
                "No valid GPS fix received within ${timeoutMs / 1000} seconds"
            )
        }, timeoutMs)
    }

    private fun getDeviceRegionSignals(): Map<String, String> {
        val ctx = getActiveContext()
        var simIso = ""
        var networkIso = ""
        try {
            val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
            simIso = tm?.simCountryIso?.trim()?.uppercase() ?: ""
            networkIso = tm?.networkCountryIso?.trim()?.uppercase() ?: ""
        } catch (_: Exception) {}
        val localeIso = java.util.Locale.getDefault().country?.trim()?.uppercase() ?: ""
        val timeZoneId = java.util.TimeZone.getDefault().id ?: ""
        return mapOf(
            "simCountryIso" to simIso,
            "networkCountryIso" to networkIso,
            "localeCountryIso" to localeIso,
            "timeZoneId" to timeZoneId
        )
    }

    private fun promptLocationAccuracy(result: MethodChannel.Result) {
        val act = currentActivity?.get()
        if (act == null) {
            result.success(false)
            return
        }

        if (!isPlayServicesAvailable(act)) {
            openDeviceLocationSettings(act)
            result.success(false)
            return
        }

        val highAccuracyReq = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 3000L)
            .setMinUpdateIntervalMillis(1500L)
            .build()

        val settingsBuilder = LocationSettingsRequest.Builder()
            .addLocationRequest(highAccuracyReq)
            .setAlwaysShow(true)

        try {
            val client = LocationServices.getSettingsClient(act)
            val task = client.checkLocationSettings(settingsBuilder.build())

            task.addOnSuccessListener {
                result.success(true)
            }

            task.addOnFailureListener { exception ->
                if (exception is ResolvableApiException) {
                    try {
                        pendingSettingsResult = result
                        exception.startResolutionForResult(act, REQUEST_CHECK_SETTINGS)
                    } catch (_: Exception) {
                        pendingSettingsResult = null
                        openDeviceLocationSettings(act)
                        result.success(false)
                    }
                } else {
                    openDeviceLocationSettings(act)
                    result.success(false)
                }
            }
        } catch (_: ApiException) {
            openDeviceLocationSettings(act)
            result.success(false)
        } catch (_: IllegalStateException) {
            openDeviceLocationSettings(act)
            result.success(false)
        } catch (_: Exception) {
            openDeviceLocationSettings(act)
            result.success(false)
        }
    }

    private fun openDeviceLocationSettings(ctx: Context) {
        try {
            val intent = Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            val act = currentActivity?.get()
            if (act != null) act.startActivity(intent) else ctx.startActivity(intent)
        } catch (_: Exception) {}
    }

    private fun openLocationSettings(result: MethodChannel.Result) {
        val ctx = getActiveContext()
        try {
            val intent = Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            val act = currentActivity?.get()
            if (act != null) act.startActivity(intent) else ctx.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun openAppSettings(result: MethodChannel.Result) {
        val ctx = getActiveContext()
        try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:${ctx.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            val act = currentActivity?.get()
            if (act != null) act.startActivity(intent) else ctx.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    fun getLocationDiagnostics(): Map<String, Any> {
        val ctx = getActiveContext()
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager

        val manufacturer = Build.MANUFACTURER.lowercase(Locale.ROOT)
        val isTranssion = listOf("infinix", "tecno", "itel").contains(manufacturer)
        val isAggressive = listOf(
            "infinix", "tecno", "itel", "xiaomi", "redmi", "poco",
            "realme", "oppo", "vivo", "iqoo", "huawei", "honor"
        ).contains(manufacturer)

        val hasFine = ContextCompat.checkSelfPermission(
            ctx, Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED

        val hasCoarse = ContextCompat.checkSelfPermission(
            ctx, Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED

        val isApprox = hasCoarse && !hasFine
        val gpsEnabled = lm?.isProviderEnabled(LocationManager.GPS_PROVIDER) ?: false
        val networkEnabled = lm?.isProviderEnabled(LocationManager.NETWORK_PROVIDER) ?: false
        val locationEnabled = isLocationServicesEnabled(ctx)
        val deviceOnlyMode = isDeviceOnlyLocationMode(ctx)
        val playServicesAvailable = isPlayServicesAvailable(ctx)
        val permanentlyDenied = isPermissionPermanentlyDenied()

        val isIgnoringBattery = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            pm?.isIgnoringBatteryOptimizations(ctx.packageName) ?: false
        } else {
            true
        }

        val oemFamily = when {
            isTranssion -> "transsion"
            listOf("xiaomi", "redmi", "poco").contains(manufacturer) -> "xiaomi"
            listOf("oppo", "realme", "oneplus").contains(manufacturer) -> "oppo_realme"
            listOf("vivo", "iqoo").contains(manufacturer) -> "vivo"
            manufacturer == "samsung" -> "samsung"
            else -> "stock"
        }

        return mapOf(
            "manufacturer" to manufacturer,
            "manufacturerDisplayName" to Build.MANUFACTURER,
            "oemFamily" to oemFamily,
            "model" to Build.MODEL,
            "sdkInt" to Build.VERSION.SDK_INT,
            "isTranssionXos" to isTranssion,
            "isAggressiveOem" to isAggressive,
            "isLocationEnabled" to locationEnabled,
            "isGoogleLocationAccuracyEnabled" to (networkEnabled || !deviceOnlyMode),
            "isDeviceOnlyMode" to deviceOnlyMode,
            "isGooglePlayServicesAvailable" to playServicesAvailable,
            "isPermissionPermanentlyDenied" to permanentlyDenied,
            "gpsProviderEnabled" to gpsEnabled,
            "networkProviderEnabled" to networkEnabled,
            "hasFineLocation" to hasFine,
            "hasCoarseLocation" to hasCoarse,
            "hasCoarseOnlyLocation" to isApprox,
            "isApproximateOnly" to isApprox,
            "isIgnoringBatteryOptimizations" to isIgnoringBattery,
            "iosReducedAccuracy" to false
        )
    }

    private fun requestIgnoreBatteryOptimizations(result: MethodChannel.Result) {
        val ctx = getActiveContext()
        val act = currentActivity?.get()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm != null && pm.isIgnoringBatteryOptimizations(ctx.packageName)) {
                result.success(true)
                return
            }
            try {
                val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:${ctx.packageName}")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                if (act != null) act.startActivity(intent) else ctx.startActivity(intent)
                result.success(true)
            } catch (_: Exception) {
                try {
                    val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    if (act != null) act.startActivity(fallback) else ctx.startActivity(fallback)
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
        } else {
            result.success(true)
        }
    }

    private fun openOemAutoStartSettings(result: MethodChannel.Result) {
        val ctx = getActiveContext()
        val act = currentActivity?.get()
        val pkg = ctx.packageName

        val candidateIntents = mutableListOf<Intent>()

        // 1. Transsion XOS / HiOS (Infinix, Tecno, itel)
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.transsion.phonemaster",
            "com.cyin.himgr.autostart.AutoStartActivity"
        )))
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.transsion.phonemaster",
            "com.cyin.himgr.applicationmanager.view.activities.SelfStartActivity"
        )))
        candidateIntents.add(Intent().setPackage("com.transsion.powercenter"))

        // 2. Xiaomi / Redmi / Poco (MIUI / HyperOS)
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.miui.securitycenter",
            "com.miui.permcenter.autostart.AutoStartManagementActivity"
        )))

        // 3. Oppo / Realme (ColorOS / Realme UI)
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.coloros.safecenter",
            "com.coloros.safecenter.permission.startup.StartupAppListActivity"
        )))
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.oplus.battery",
            "com.oplus.battery.AppListActivity"
        )))

        // 4. Vivo / iQOO (FuntouchOS / OriginOS)
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.iqoo.secure",
            "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"
        )))
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.vivo.permissionmanager",
            "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"
        )))

        // 5. Samsung (OneUI Device Care)
        candidateIntents.add(Intent().setComponent(android.content.ComponentName(
            "com.samsung.android.lool",
            "com.samsung.android.sm.ui.battery.BatteryActivity"
        )))

        // 6. Universal Fallback: App Details Settings
        val appDetailsIntent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:$pkg")
        }

        var launched = false
        for (intent in candidateIntents) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (intent.resolveActivity(ctx.packageManager) != null) {
                    if (act != null) act.startActivity(intent) else ctx.startActivity(intent)
                    launched = true
                    break
                }
            } catch (_: Exception) {}
        }

        if (!launched) {
            try {
                appDetailsIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (act != null) act.startActivity(appDetailsIntent) else ctx.startActivity(appDetailsIntent)
                launched = true
            } catch (_: Exception) {}
        }

        result.success(launched)
    }

    private fun bestLastKnownLocation(lm: LocationManager): Location? {
        var best: Location? = null
        try {
            @Suppress("MissingPermission")
            for (provider in lm.getProviders(true)) {
                @Suppress("MissingPermission")
                val l = lm.getLastKnownLocation(provider) ?: continue
                if (best == null || l.accuracy < best.accuracy) best = l
            }
        } catch (_: Exception) {}
        return best
    }

    private fun serializeLocation(loc: Location): Map<String, Any> {
        return mapOf(
            "latitude" to loc.latitude,
            "longitude" to loc.longitude,
            "heading" to loc.bearing.toDouble(),
            "speed" to loc.speed.toDouble(),
            "altitude" to loc.altitude,
            "accuracy" to loc.accuracy.toDouble(),
            "provider" to (loc.provider ?: "fused"),
            "isDeviceVibratingOrMoving" to isDeviceVibratingOrMoving,
            "timestamp" to loc.time.toDouble(),
            "isMock" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) loc.isMock else false
        )
    }
}

/**
 * Standard Base32 Geohash Encoder for native Android location syncing.
 */
object Geohash {
    private const val BASE32 = "0123456789bcdefghjkmnpqrstuvwxyz"

    fun encode(latitude: Double, longitude: Double, precision: Int = 7): String {
        var minLat = -90.0
        var maxLat = 90.0
        var minLng = -180.0
        var maxLng = 180.0
        val sb = StringBuilder()
        var isEven = true
        var bit = 0
        var ch = 0

        while (sb.length < precision) {
            if (isEven) {
                val mid = (minLng + maxLng) / 2.0
                if (longitude >= mid) {
                    ch = ch or (1 shl (4 - bit))
                    minLng = mid
                } else {
                    maxLng = mid
                }
            } else {
                val mid = (minLat + maxLat) / 2.0
                if (latitude >= mid) {
                    ch = ch or (1 shl (4 - bit))
                    minLat = mid
                } else {
                    maxLat = mid
                }
            }

            isEven = !isEven
            if (bit < 4) {
                bit++
            } else {
                sb.append(BASE32[ch])
                bit = 0
                ch = 0
            }
        }
        return sb.toString()
    }
}
