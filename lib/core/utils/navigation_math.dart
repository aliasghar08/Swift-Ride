import 'dart:math' as math;
import '../../services/native_map_service.dart';
import 'geohash_util.dart';

/// Uniform spatial hash grid (~250 m cells) indexing polyline segment indices
/// so off-route distance queries check only the local 3x3 cell neighborhood
/// in O(1) average time on long routes (> 80 vertices).
class SpatialPolylineIndex {
  static const double _cellsPerDegree = 400.0; // ~278m at equator, ~240m in Pakistan
  final List<LatLng> polyline;
  final Map<int, List<int>> _grid = <int, List<int>>{};

  SpatialPolylineIndex(this.polyline) {
    for (int i = 0; i < polyline.length - 1; i++) {
      final a = polyline[i];
      final b = polyline[i + 1];
      final minCx = (math.min(a.latitude, b.latitude) * _cellsPerDegree).floor();
      final maxCx = (math.max(a.latitude, b.latitude) * _cellsPerDegree).floor();
      final minCy = (math.min(a.longitude, b.longitude) * _cellsPerDegree).floor();
      final maxCy = (math.max(a.longitude, b.longitude) * _cellsPerDegree).floor();

      for (int cx = minCx; cx <= maxCx; cx++) {
        for (int cy = minCy; cy <= maxCy; cy++) {
          final key = _cellKey(cx, cy);
          _grid.putIfAbsent(key, () => <int>[]).add(i);
        }
      }
    }
  }

  static int _cellKey(int cx, int cy) => ((cx & 0xFFFFFFFF) << 32) ^ (cy & 0xFFFFFFFF);

  Set<int> queryNeighborhood(LatLng point) {
    final cx = (point.latitude * _cellsPerDegree).floor();
    final cy = (point.longitude * _cellsPerDegree).floor();
    final hits = <int>{};
    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        final list = _grid[_cellKey(cx + dx, cy + dy)];
        if (list != null) hits.addAll(list);
      }
    }
    return hits;
  }
}

/// Computes the minimum perpendicular distance in meters from [point] to any
/// segment of [polyline]. Uses [spatialIndex] (O(1) local neighborhood) when
/// provided and non-empty, falling back to full scan if needed.
double distanceToPolylineMeters(
  LatLng point,
  List<LatLng> polyline, {
  SpatialPolylineIndex? spatialIndex,
}) {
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

  double scanSegments(Iterable<int> segIndices) {
    double minDistSq = double.infinity;
    for (final i in segIndices) {
      final ax = toX(polyline[i].longitude);
      final ay = toY(polyline[i].latitude);
      final bx = toX(polyline[i + 1].longitude);
      final by = toY(polyline[i + 1].latitude);

      final dx = bx - ax;
      final dy = by - ay;
      final lenSq = dx * dx + dy * dy;
      double t = 0.0;
      if (lenSq > 1e-6) {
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

  if (spatialIndex != null) {
    final local = spatialIndex.queryNeighborhood(point);
    if (local.isNotEmpty) {
      return scanSegments(local);
    }
  }

  return scanSegments(Iterable<int>.generate(polyline.length - 1));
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
  List<LatLng>? _indexedPolyline;
  SpatialPolylineIndex? _spatialIndex;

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
    if (polyline.length > 80 && !identical(_indexedPolyline, polyline)) {
      _indexedPolyline = polyline;
      _spatialIndex = SpatialPolylineIndex(polyline);
    } else if (polyline.length <= 80) {
      _spatialIndex = null;
      _indexedPolyline = null;
    }
    final distM = distanceToPolylineMeters(
      pos,
      polyline,
      spatialIndex: _spatialIndex,
    );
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
