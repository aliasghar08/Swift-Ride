import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/utils/navigation_math.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  group('Live Propagation Telemetry & Navigation Math', () {
    test('RideProvider.propagationMessage reflects Tier 1, Tier 2, and offer states', () {
      final provider = RideProvider();

      provider.setCurrentRideForTesting(
        RideModel(
          id: 'r_prop_1',
          riderId: 'p1',
          pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'Pickup'),
          dropoff: const LocationPoint(latitude: 31.48, longitude: 74.30, address: 'Dropoff'),
          vehicleType: 'car',
          offeredFare: 300,
          suggestedFare: 300,
          distanceKm: 5.0,
          durationMin: 12.0,
          pin: '1234',
          notifiedDriverCount: 7,
          dispatchTier: 1,
          dispatchRadiusKm: 5.0,
          status: RideStatus.requested,
          createdAt: DateTime.now(),
        ),
      );
      expect(
        provider.propagationMessage,
        contains('Notified 7 online captains within 5.0 km'),
      );

      provider.setCurrentRideForTesting(
        provider.currentRide!.copyWith(dispatchTier: 2, dispatchRadiusKm: 8.5),
      );
      expect(
        provider.propagationMessage,
        contains('Expanding search radius to 8.5 km'),
      );
      provider.dispose();
    });

    test('distanceToPolylineMeters and OffRouteTracker trigger reroute after 2 consecutive >45m fixes with 12s cooldown', () {
      const polyline = [
        LatLng(31.5000, 74.3000),
        LatLng(31.5100, 74.3000),
      ];

      // On-route point (~0m off)
      expect(distanceToPolylineMeters(const LatLng(31.5050, 74.3000), polyline), lessThan(5.0));

      // ~100m east of route
      const offRoutePos = LatLng(31.5050, 74.3011);
      expect(distanceToPolylineMeters(offRoutePos, polyline), greaterThan(45.0));

      final tracker = OffRouteTracker();
      final t0 = DateTime(2026, 12, 16, 12, 0, 0);

      // 1st off-route fix -> wait for confirmation
      expect(tracker.shouldReroute(offRoutePos, polyline, now: t0), isFalse);
      // 2nd consecutive off-route fix -> triggers reroute
      expect(
        tracker.shouldReroute(offRoutePos, polyline, now: t0.add(const Duration(seconds: 2))),
        isTrue,
      );
      // Within 12s cooldown -> suppressed even after 2 fixes
      expect(
        tracker.shouldReroute(offRoutePos, polyline, now: t0.add(const Duration(seconds: 5))),
        isFalse,
      );
      expect(
        tracker.shouldReroute(offRoutePos, polyline, now: t0.add(const Duration(seconds: 7))),
        isFalse,
      );
      // After 12s cooldown -> triggers immediately on the first off-route fix
      expect(
        tracker.shouldReroute(offRoutePos, polyline, now: t0.add(const Duration(seconds: 15))),
        isTrue,
      );
      expect(
        tracker.shouldReroute(offRoutePos, polyline, now: t0.add(const Duration(seconds: 17))),
        isFalse,
      );
    });

    test('isWithinArrivalRadius detects <= 60m proximity to pickup', () {
      const pickup = LatLng(31.5000, 74.3000);
      expect(isWithinArrivalRadius(const LatLng(31.5002, 74.3002), pickup), isTrue);
      expect(isWithinArrivalRadius(const LatLng(31.5020, 74.3020), pickup), isFalse);
    });

    test('snapToRoutePolyline snaps within 22m and smoothBearing freezes below 4 km/h', () {
      const poly = [LatLng(31.5000, 74.3000), LatLng(31.5100, 74.3000)];
      final snapped = snapToRoutePolyline(
        const LatLng(31.5050, 74.3001),
        poly,
        maxSnapMeters: 22.0,
      );
      expect(snapped.longitude, closeTo(74.3000, 1e-4));
      expect(
        smoothBearing(120.0, 245.0, 2.0, 10.0),
        equals(120.0),
      );
    });
  });
}
