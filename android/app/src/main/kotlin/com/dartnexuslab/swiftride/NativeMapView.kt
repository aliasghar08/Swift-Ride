package com.dartnexuslab.swiftride

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Color
import android.location.Location
import android.view.View
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import com.google.android.gms.maps.CameraUpdateFactory
import com.google.android.gms.maps.GoogleMap
import com.google.android.gms.maps.MapView
import com.google.android.gms.maps.MapsInitializer
import com.google.android.gms.maps.OnMapReadyCallback
import com.google.android.gms.maps.model.*
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.common.StandardMessageCodec

class NativeMapViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    @Suppress("UNCHECKED_CAST")
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<String, Any?>
        return NativeMapView(context, messenger, viewId, params)
    }
}

class NativeMapView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    args: Map<String, Any?>?
) : PlatformView, MethodChannel.MethodCallHandler, OnMapReadyCallback {

    private val containerView: FrameLayout = FrameLayout(context)
    private var mapViewInstance: MapView? = null
    private var isDisposed = false
    private val channel: MethodChannel =
        MethodChannel(messenger, "com.swiftride.app/native_map_view_$viewId")
    private val poiService = AndroidMapPoiService(context, channel)

    private var googleMap: GoogleMap? = null
    private var currentPadTopPx: Int = 0
    private var currentPadBottomPx: Int = 0
    private val markers = mutableMapOf<String, Marker>()
    private val markerHues = mutableMapOf<String, Float>()
    private val markerIconCache = mutableMapOf<Float, BitmapDescriptor>()
    private val markerAnimators = mutableMapOf<String, ValueAnimator>()
    private val polylines = mutableMapOf<String, Polyline>()

    private val initialLat = (args?.get("initialLat") as? Number)?.toDouble() ?: 31.2785
    private val initialLng = (args?.get("initialLng") as? Number)?.toDouble() ?: 72.3317
    private val initialZoom = (args?.get("initialZoom") as? Number)?.toFloat() ?: 15.0f
    private val isDark = args?.get("darkMode") as? Boolean ?: false
    private val showTraffic = args?.get("showTraffic") as? Boolean ?: true
    private val enable3dBuildings = args?.get("enable3dBuildings") as? Boolean ?: true
    private val isSurvivalTier = args?.get("isSurvivalTier") as? Boolean ?: false
    private val mapStyleJson = args?.get("mapStyle") as? String

    companion object {
        private val activeViews = mutableListOf<java.lang.ref.WeakReference<NativeMapView>>()

        fun notifyAllLowMemory() {
            val iter = activeViews.iterator()
            while (iter.hasNext()) {
                val view = iter.next().get()
                if (view == null) {
                    iter.remove()
                } else {
                    view.handleLowMemory()
                }
            }
        }
    }

    init {
        activeViews.add(java.lang.ref.WeakReference(this))
        channel.setMethodCallHandler(this)
        containerView.setBackgroundColor(if (isDark) Color.parseColor("#0D1321") else Color.parseColor("#E5E9F0"))
        // Defer heavy Google Play Services Chimera Dynamite MapView creation until after
        // Flutter renders Frame 1, avoiding main-thread startup ANRs on budget OEM devices.
        containerView.postDelayed({
            if (!isDisposed) {
                initMapViewAsync(context)
            }
        }, 120L)
    }

    private fun initMapViewAsync(context: Context) {
        if (isDisposed || mapViewInstance != null) return
        try {
            MapsInitializer.initialize(context, MapsInitializer.Renderer.LEGACY) { }
        } catch (_: Exception) {
            try {
                MapsInitializer.initialize(context)
            } catch (_: Exception) {}
        }

        try {
            val mv = MapView(context)
            mv.onCreate(null)
            mv.onStart()
            mv.onResume()
            containerView.addView(
                mv,
                FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT
                )
            )
            mv.getMapAsync(this)
            mapViewInstance = mv
        } catch (e: Exception) {
            android.util.Log.e("NativeMapView", "Failed to initialize MapView: ${e.message}", e)
        }
    }

    override fun getView(): View = containerView

    override fun onMapReady(map: GoogleMap) {
        googleMap = map
        map.uiSettings.isCompassEnabled = false
        map.uiSettings.isMyLocationButtonEnabled = false
        map.uiSettings.isMapToolbarEnabled = false
        map.uiSettings.isZoomControlsEnabled = false
        if (isSurvivalTier) {
            map.uiSettings.isTiltGesturesEnabled = false
            map.uiSettings.isRotateGesturesEnabled = false
        }
        try {
            map.isMyLocationEnabled = false
        } catch (_: SecurityException) {}
        map.isTrafficEnabled = showTraffic
        map.isBuildingsEnabled = enable3dBuildings
        map.isIndoorEnabled = enable3dBuildings

        if (!mapStyleJson.isNullOrBlank()) {
            try {
                map.setMapStyle(MapStyleOptions(mapStyleJson))
            } catch (_: Exception) {}
        }

        val initialPos = LatLng(initialLat, initialLng)
        map.moveCamera(CameraUpdateFactory.newLatLngZoom(initialPos, initialZoom))

        map.setOnMapClickListener { latLng ->
            channel.invokeMethod(
                "onMapTap",
                mapOf("latitude" to latLng.latitude, "longitude" to latLng.longitude)
            )
        }

        poiService.attachToMap(map)

        map.setOnCameraIdleListener {
            val center = map.cameraPosition.target
            val zoom = map.cameraPosition.zoom
            channel.invokeMethod(
                "onCameraIdle",
                mapOf(
                    "latitude" to center.latitude,
                    "longitude" to center.longitude,
                    "zoom" to zoom
                )
            )
        }

        map.setOnCameraMoveListener {
            val center = map.cameraPosition.target
            channel.invokeMethod(
                "onCameraMove",
                mapOf(
                    "latitude" to center.latitude,
                    "longitude" to center.longitude
                )
            )
        }

        map.setOnCameraMoveStartedListener { reason ->
            channel.invokeMethod(
                "onCameraMoveStarted",
                mapOf("isGesture" to (reason == GoogleMap.OnCameraMoveStartedListener.REASON_GESTURE))
            )
        }

        channel.invokeMethod("onMapReady", null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val map = googleMap
        when (call.method) {
            "animateCamera" -> {
                val lat = call.argument<Double>("latitude") ?: initialLat
                val lng = call.argument<Double>("longitude") ?: initialLng
                val zoom = (call.argument<Number>("zoom"))?.toFloat()
                val bearing = (call.argument<Number>("bearing"))?.toFloat()
                val tilt = (call.argument<Number>("tilt"))?.toFloat()
                val paddingTop = (call.argument<Number>("paddingTop"))?.toInt()
                val paddingBottom = (call.argument<Number>("paddingBottom"))?.toInt()
                val durationMs = (call.argument<Number>("durationMs"))?.toInt()
                val target = LatLng(lat, lng)

                if (map != null) {
                    if (paddingTop != null || paddingBottom != null) {
                        val density = containerView.resources.displayMetrics.density
                        val topPx = paddingTop?.let { (it * density).toInt().coerceAtLeast(0) } ?: currentPadTopPx
                        val bottomPx = paddingBottom?.let { (it * density).toInt().coerceAtLeast(0) } ?: currentPadBottomPx
                        currentPadTopPx = topPx
                        currentPadBottomPx = bottomPx
                        map.setPadding(0, topPx, 0, bottomPx)
                    }
                    val cameraBuilder = com.google.android.gms.maps.model.CameraPosition.builder()
                        .target(target)
                    if (zoom != null) cameraBuilder.zoom(zoom) else cameraBuilder.zoom(map.cameraPosition.zoom)
                    if (bearing != null) cameraBuilder.bearing(bearing)
                    if (tilt != null) cameraBuilder.tilt(tilt)

                    val update = CameraUpdateFactory.newCameraPosition(cameraBuilder.build())
                    if (durationMs != null && durationMs > 0) {
                        map.animateCamera(update, durationMs, null)
                    } else {
                        map.animateCamera(update)
                    }
                    result.success(true)
                } else {
                    result.success(false)
                }
            }

            "setPadding" -> {
                val top = (call.argument<Number>("top"))?.toFloat() ?: 0f
                val bottom = (call.argument<Number>("bottom"))?.toFloat() ?: 0f
                if (map != null) {
                    val density = containerView.resources.displayMetrics.density
                    currentPadTopPx = (top * density).toInt().coerceAtLeast(0)
                    currentPadBottomPx = (bottom * density).toInt().coerceAtLeast(0)
                    map.setPadding(0, currentPadTopPx, 0, currentPadBottomPx)
                    result.success(true)
                } else {
                    result.success(false)
                }
            }

            "setMapConfig" -> {
                val buildings = call.argument<Boolean>("buildingsEnabled")
                val indoor = call.argument<Boolean>("indoorEnabled")
                val tiltGestures = call.argument<Boolean>("tiltGesturesEnabled")
                val rotateGestures = call.argument<Boolean>("rotateGesturesEnabled")
                if (map != null) {
                    if (buildings != null) map.isBuildingsEnabled = buildings
                    if (indoor != null) map.isIndoorEnabled = indoor
                    if (tiltGestures != null) map.uiSettings.isTiltGesturesEnabled = tiltGestures
                    if (rotateGestures != null) map.uiSettings.isRotateGesturesEnabled = rotateGestures
                    result.success(true)
                } else {
                    result.success(false)
                }
            }

            "setMarkers" -> {
                val markerList = call.argument<List<Map<String, Any>>>("markers") ?: emptyList()
                if (map != null) {
                    val incomingIds = mutableSetOf<String>()

                    for (item in markerList) {
                        val id = item["id"] as? String ?: continue
                        val lat = (item["latitude"] as? Number)?.toDouble() ?: continue
                        val lng = (item["longitude"] as? Number)?.toDouble() ?: continue
                        val title = item["title"] as? String
                        val colorHue = (item["hue"] as? Number)?.toFloat() ?: BitmapDescriptorFactory.HUE_RED
                        val rotation = (item["rotation"] as? Number)?.toFloat() ?: 0.0f
                        val zIndex = (item["zIndex"] as? Number)?.toFloat() ?: 0.0f
                        val newPosition = LatLng(lat, lng)

                        if (id == "user_location" || id == "driver_self" || id == "location_puck") {
                            try {
                                map.isMyLocationEnabled = false
                            } catch (_: SecurityException) {}
                        }

                        incomingIds.add(id)

                        val existing = markers[id]
                        if (existing != null) {
                            // In-place update to prevent flicker/texture re-allocation
                            val startPos = existing.position
                            val startRot = existing.rotation
                            val isVehicleMarker = id == "driver_self" ||
                                id.startsWith("driver_") ||
                                id == "location_puck" ||
                                id == "user_location"
                            val distResult = FloatArray(1)
                            Location.distanceBetween(
                                startPos.latitude,
                                startPos.longitude,
                                newPosition.latitude,
                                newPosition.longitude,
                                distResult
                            )
                            val distM = distResult[0]

                            if (isVehicleMarker && distM in 1.0f..150.0f) {
                                markerAnimators.remove(id)?.cancel()
                                val deltaRot = ((rotation - startRot + 540.0f) % 360.0f) - 180.0f
                                val animator = ValueAnimator.ofFloat(0.0f, 1.0f).apply {
                                    duration = 250L
                                    interpolator = LinearInterpolator()
                                    addUpdateListener { anim ->
                                        val f = anim.animatedValue as Float
                                        val curLat = startPos.latitude + (newPosition.latitude - startPos.latitude) * f
                                        val curLng = startPos.longitude + (newPosition.longitude - startPos.longitude) * f
                                        existing.position = LatLng(curLat, curLng)
                                        existing.rotation = (startRot + deltaRot * f + 360.0f) % 360.0f
                                    }
                                }
                                markerAnimators[id] = animator
                                animator.start()
                            } else {
                                markerAnimators.remove(id)?.cancel()
                                if (startPos != newPosition) {
                                    existing.position = newPosition
                                }
                                if (startRot != rotation) {
                                    existing.rotation = rotation
                                }
                            }
                            if (existing.title != title) {
                                existing.title = title
                            }
                            if (existing.zIndex != zIndex) {
                                existing.zIndex = zIndex
                            }
                            val prevHue = markerHues[id]
                            if (prevHue != null && prevHue != colorHue) {
                                val cachedIcon = markerIconCache.getOrPut(colorHue) {
                                    BitmapDescriptorFactory.defaultMarker(colorHue)
                                }
                                existing.setIcon(cachedIcon)
                                markerHues[id] = colorHue
                            }
                        } else {
                            val cachedIcon = markerIconCache.getOrPut(colorHue) {
                                BitmapDescriptorFactory.defaultMarker(colorHue)
                            }
                            val markerOptions = MarkerOptions()
                                .position(newPosition)
                                .title(title)
                                .icon(cachedIcon)
                                .rotation(rotation)
                                .flat(rotation != 0f || id.contains("driver"))
                                .zIndex(zIndex)
                                .anchor(0.5f, 0.5f)

                            val marker = map.addMarker(markerOptions)
                            if (marker != null) {
                                markers[id] = marker
                                markerHues[id] = colorHue
                            }
                        }
                    }

                    // Remove stale markers not in the new list
                    val staleIds = markers.keys.filter { it !in incomingIds }
                    for (staleId in staleIds) {
                        markerAnimators.remove(staleId)?.cancel()
                        markers.remove(staleId)?.remove()
                        markerHues.remove(staleId)
                    }

                    result.success(true)
                } else {
                    result.success(false)
                }
            }

            "clearMarkers" -> {
                markers.values.forEach { it.remove() }
                markers.clear()
                markerHues.clear()
                result.success(true)
            }

            "setPolylines" -> {
                val polyList = call.argument<List<Map<String, Any>>>("polylines") ?: emptyList()
                if (map != null) {
                    polylines.values.forEach { it.remove() }
                    polylines.clear()

                    for (item in polyList) {
                        val id = item["id"] as? String ?: continue
                        val pointsRaw = item["points"] as? List<Map<String, Any>> ?: continue
                        val colorInt = (item["color"] as? Number)?.toInt() ?: Color.BLUE
                        val widthFloat = (item["width"] as? Number)?.toFloat() ?: 12f

                        val latLngList = pointsRaw.mapNotNull { pt ->
                            val lat = (pt["latitude"] as? Number)?.toDouble()
                            val lng = (pt["longitude"] as? Number)?.toDouble()
                            if (lat != null && lng != null) LatLng(lat, lng) else null
                        }

                        if (latLngList.isNotEmpty()) {
                            val polyOptions = PolylineOptions()
                                .addAll(latLngList)
                                .color(colorInt)
                                .width(widthFloat)
                                .geodesic(true)

                            val polyline = map.addPolyline(polyOptions)
                            polylines[id] = polyline
                        }
                    }
                    result.success(true)
                } else {
                    result.success(false)
                }
            }

            "setMyLocationEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                try {
                    map?.isMyLocationEnabled = enabled
                    result.success(true)
                } catch (_: SecurityException) {
                    result.success(false)
                }
            }

            "setTrafficEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                map?.isTrafficEnabled = enabled
                result.success(true)
            }

            "setBuildingsEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                map?.isBuildingsEnabled = enabled
                map?.isIndoorEnabled = enabled
                result.success(true)
            }

            "setPadding" -> {
                val left = (call.argument<Number>("left"))?.toDouble() ?: 0.0
                val top = (call.argument<Number>("top"))?.toDouble() ?: 0.0
                val right = (call.argument<Number>("right"))?.toDouble() ?: 0.0
                val bottom = (call.argument<Number>("bottom"))?.toDouble() ?: 0.0
                if (map != null) {
                    poiService.applyBottomAndViewportPadding(map, left, top, right, bottom)
                }
                result.success(true)
            }

            "setMapStyle" -> {
                val style = call.argument<String>("style")
                if (map != null && !style.isNullOrBlank()) {
                    try {
                        map.setMapStyle(MapStyleOptions(style))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("STYLE_ERROR", e.message, null)
                    }
                } else {
                    result.success(false)
                }
            }

            "onPause" -> {
                try { mapViewInstance?.onPause() } catch (_: Exception) {}
                result.success(true)
            }

            "onResume" -> {
                try { mapViewInstance?.onResume() } catch (_: Exception) {}
                result.success(true)
            }

            "onLowMemory" -> {
                handleLowMemory()
                result.success(true)
            }

            else -> result.notImplemented()
        }
    }

    private fun handleLowMemory() {
        try {
            mapViewInstance?.onLowMemory()
            markerIconCache.clear()
        } catch (_: Exception) {}
    }

    override fun dispose() {
        isDisposed = true
        activeViews.removeAll { it.get() == null || it.get() === this }
        markerIconCache.clear()
        channel.setMethodCallHandler(null)
        try {
            markers.values.forEach { it.remove() }
            markers.clear()
            markerHues.clear()
            polylines.values.forEach { it.remove() }
            polylines.clear()
            containerView.removeAllViews()
            mapViewInstance?.onPause()
            mapViewInstance?.onStop()
            mapViewInstance?.onDestroy()
            mapViewInstance = null
            googleMap = null
        } catch (_: Exception) {}
    }
}
