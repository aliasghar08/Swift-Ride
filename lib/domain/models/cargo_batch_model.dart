import 'dart:math' as math;
import 'cargo_details_model.dart';
import 'driver_profile_model.dart';
import 'location_point_model.dart';
import 'ride_model.dart';

enum CargoWaypointType { pickup, dropoff }

/// A single pickup or drop-off stop in a 2-parcel batched cargo route.
class CargoRouteWaypoint {
  final String orderId;
  final CargoWaypointType type;
  final String address;
  final double latitude;
  final double longitude;
  final String pinOrOtp;
  final bool completed;

  const CargoRouteWaypoint({
    required this.orderId,
    required this.type,
    required this.address,
    required this.latitude,
    required this.longitude,
    required this.pinOrOtp,
    this.completed = false,
  });

  CargoRouteWaypoint copyWith({bool? completed}) {
    return CargoRouteWaypoint(
      orderId: orderId,
      type: type,
      address: address,
      latitude: latitude,
      longitude: longitude,
      pinOrOtp: pinOrOtp,
      completed: completed ?? this.completed,
    );
  }
}

/// Manages up to 2 concurrent `ROUTE_SAVER_BATCH` cargo orders for one driver.
class DriverActiveCargoBatch {
  static const int maxConcurrentOrders = 2;
  static const double maxCorridorDistanceKm = 1.8;
  static const double maxDetourMinutes = 12.0;

  final List<RideModel> orders;
  final List<CargoRouteWaypoint> waypoints;

  const DriverActiveCargoBatch({
    this.orders = const [],
    this.waypoints = const [],
  });

  double get totalWeightKg => orders.fold<double>(
        0.0,
        (sum, o) => sum + (o.cargoDetails?.weightKg ?? 0.0),
      );

  CargoRouteWaypoint? get nextPendingWaypoint {
    for (final w in waypoints) {
      if (!w.completed) return w;
    }
    return null;
  }

  bool canAddOrder(RideModel candidate, DriverProfile driver) {
    if (orders.length >= maxConcurrentOrders) return false;
    if (!candidate.isCargo || candidate.cargoDetails == null) return false;
    final details = candidate.cargoDetails!;
    if (details.speedMode != DeliverySpeedMode.routeSaverBatch) return false;
    if (!details.isBatchEligible) return false;
    if (orders.any((o) => o.id == candidate.id)) return false;
    return (totalWeightKg + details.weightKg) <= driver.effectiveMaxCargoWeightKg;
  }

  /// Dynamically orders remaining PICKUP / DROPOFF waypoints by nearest-next distance
  /// while guaranteeing each order's PICKUP always precedes its DROPOFF.
  static List<CargoRouteWaypoint> buildOrderedWaypoints(
    List<RideModel> orders, {
    required double startLat,
    required double startLng,
  }) {
    final pendingPickups = <String, CargoRouteWaypoint>{};
    final pendingDropoffs = <String, CargoRouteWaypoint>{};

    for (final order in orders) {
      final cargo = order.cargoDetails;
      pendingPickups[order.id] = CargoRouteWaypoint(
        orderId: order.id,
        type: CargoWaypointType.pickup,
        address: order.pickup.address,
        latitude: order.pickup.latitude,
        longitude: order.pickup.longitude,
        pinOrOtp: cargo?.pickupPin ?? order.pin,
      );
      pendingDropoffs[order.id] = CargoRouteWaypoint(
        orderId: order.id,
        type: CargoWaypointType.dropoff,
        address: order.dropoff.address,
        latitude: order.dropoff.latitude,
        longitude: order.dropoff.longitude,
        pinOrOtp: cargo?.deliveryOtp ?? order.pin,
      );
    }

    final result = <CargoRouteWaypoint>[];
    final pickedUpOrderIds = <String>{};
    var curLat = startLat;
    var curLng = startLng;

    while (pendingPickups.isNotEmpty || pendingDropoffs.isNotEmpty) {
      final candidates = <CargoRouteWaypoint>[
        ...pendingPickups.values,
        for (final id in pickedUpOrderIds)
          if (pendingDropoffs.containsKey(id)) pendingDropoffs[id]!,
      ];
      if (candidates.isEmpty) break;

      candidates.sort((a, b) {
        final dA = haversineKm(curLat, curLng, a.latitude, a.longitude);
        final dB = haversineKm(curLat, curLng, b.latitude, b.longitude);
        return dA.compareTo(dB);
      });

      final chosen = candidates.first;
      result.add(chosen);
      curLat = chosen.latitude;
      curLng = chosen.longitude;

      if (chosen.type == CargoWaypointType.pickup) {
        pendingPickups.remove(chosen.orderId);
        pickedUpOrderIds.add(chosen.orderId);
      } else {
        pendingDropoffs.remove(chosen.orderId);
      }
    }

    return result;
  }

  /// Verifies individual 4-digit Pickup PIN or Delivery OTP before advancing.
  DriverActiveCargoBatch? completeCurrentWaypoint(String enteredCode) {
    final idx = waypoints.indexWhere((w) => !w.completed);
    if (idx < 0) return this;
    final target = waypoints[idx];
    if (enteredCode.trim() != target.pinOrOtp.trim()) {
      return null;
    }
    final updated = [...waypoints];
    updated[idx] = target.copyWith(completed: true);
    return DriverActiveCargoBatch(orders: orders, waypoints: updated);
  }

  static double haversineKm(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLng = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  /// Minimum distance from [point] to any vertex along [polyline] (fallback: active pickup->dropoff).
  static double minDistanceToRouteKm(
    LocationPoint point,
    List<LocationPoint> polyline,
  ) {
    if (polyline.isEmpty) return 0.0;
    var minDist = double.infinity;
    for (final v in polyline) {
      final d = haversineKm(point.latitude, point.longitude, v.latitude, v.longitude);
      if (d < minDist) minDist = d;
    }
    return minDist;
  }
}
