package com.dartnexuslab.swiftride

import android.content.Context
import com.google.android.gms.maps.GoogleMap
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/**
 * Dedicated Android Google Maps POI tap and density-scaled viewport padding service.
 */
class AndroidMapPoiService(
    private val context: Context,
    private val channel: MethodChannel
) {
    /**
     * Attaches [GoogleMap.OnPoiClickListener] and forwards tapped POIs over [channel].
     */
    fun attachToMap(map: GoogleMap) {
        map.setOnPoiClickListener { poi ->
            channel.invokeMethod(
                "onPoiTap",
                mapOf(
                    "placeId" to poi.placeId,
                    "name" to poi.name,
                    "latitude" to poi.latLng.latitude,
                    "longitude" to poi.latLng.longitude
                )
            )
        }
    }

    /**
     * Converts Flutter logical pixels (dp) to physical pixels (px) using
     * `displayMetrics.density` before applying [GoogleMap.setPadding].
     */
    fun applyBottomAndViewportPadding(
        map: GoogleMap,
        leftDp: Double,
        topDp: Double,
        rightDp: Double,
        bottomDp: Double
    ) {
        val density = context.resources.displayMetrics.density
        val leftPx = (leftDp * density).roundToInt().coerceAtLeast(0)
        val topPx = (topDp * density).roundToInt().coerceAtLeast(0)
        val rightPx = (rightDp * density).roundToInt().coerceAtLeast(0)
        val bottomPx = (bottomDp * density).roundToInt().coerceAtLeast(0)
        map.setPadding(leftPx, topPx, rightPx, bottomPx)
    }
}
