import 'dart:math' as math;
import '../../services/native_map_service.dart';
import 'geohash_util.dart';

/// Computes the minimum perpendicular distance in meters from [point] to any
/// segment of [polyline]. Returns `0.0` if [polyline] has fewer than 2 points.
double distanceToPolylineMeters(LatLng point, List<LatLng> polyline) {
  if (polyline.isEmpty) return 0.0;
  if (polyline.length == 1) {
    return GeohashUtil.distanceKm(
          point.latitude,
          point.longitude,
          polyline.first.latitude,
          polyline.first.longitude,
        ) *
        1000.0;
  }

  final refLatRad = point.latitude * (math.pi / 180.0);
  const metersPerDegLat = 111132.92;
  final metersPerDegLng = 111412.84 * math.cos(refLatRad).abs().clamp(0.1, 1.0);

  double toX(double lng) => (lng - point.longitude) * metersPerDegLng;
  double toY(double lat) => (lat - point.latitude) * metersPerDegLat;

  double minDistSq = double.infinity;
  for (int i = 0; i < polyline.length - 1; i++) {
    final ax = toX(polyline[i].longitude);
    final ay = toY(polyline[i].latitude);
    final bx = toX(polyline[i + 1].longitude);
    final by = toY(polyline[i + 1].latitude);

    final dx = bx - ax;
    final dy = by - ay;
    final lenSq = dx * dx + dy * dy;
    double t = 0.0;
    if (lenSq > 1e-6) {
      // Closest point projection of origin (0, 0) onto segment AB
      t = (-(ax * dx + ay * dy) / lenSq).clamp(0.0, 1.0);
    }
    final projX = ax + t * dx;
    final projY = ay + t * dy;
    final distSq = projX * projX + projY * projY;
    if (distSq < minDistSq) {
      minDistSq = distSq;
    }
  }
  return math.sqrt(minDistSq);
}

/// Returns `true` when [driverPos] is within [radiusMeters] (default `60 m`)
/// of [pickupPos].
bool isWithinArrivalRadius(
  LatLng driverPos,
  LatLng pickupPos, {
  double radiusMeters = 60.0,
}) {
  final distM = GeohashUtil.distanceKm(
        driverPos.latitude,
        driverPos.longitude,
        pickupPos.latitude,
        pickupPos.longitude,
      ) *
      1000.0;
  return distM <= radiusMeters;
}

/// Debounced off-route detector requiring [consecutiveRequired] consecutive
/// GPS fixes beyond [thresholdMeters] and honoring a [cooldown] between reroutes.
class OffRouteTracker {
  final double thresholdMeters;
  final int consecutiveRequired;
  final Duration cooldown;

  int _consecutiveOffRoute = 0;
  DateTime? _lastRerouteAt;

  OffRouteTracker({
    this.thresholdMeters = 45.0,
    this.consecutiveRequired = 2,
    this.cooldown = const Duration(seconds: 12),
  });

  bool shouldReroute(
    LatLng pos,
    List<LatLng> polyline, {
    DateTime? now,
  }) {
    if (polyline.length < 2) return false;
    final distM = distanceToPolylineMeters(pos, polyline);
    if (distM <= thresholdMeters) {
      _consecutiveOffRoute = 0;
      return false;
    }

    _consecutiveOffRoute++;
    if (_consecutiveOffRoute < consecutiveRequired) {
      return false;
    }

    final ts = now ?? DateTime.now();
    if (_lastRerouteAt != null && ts.difference(_lastRerouteAt!) < cooldown) {
      return false;
    }

    _lastRerouteAt = ts;
    _consecutiveOffRoute = 0;
    return true;
  }

  void reset() {
    _consecutiveOffRoute = 0;
  }
}
