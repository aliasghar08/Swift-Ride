import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/core/utils/lru_memoizer.dart';
import 'package:swiftride/core/utils/route_dp_optimizer.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_offer_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/providers/ride_provider.dart';

void main() {
  group('LruMemoizer & Pricing Memoization', () {
    test('evicts LRU entries at maxEntries and expires entries after TTL', () async {
      int computeCount = 0;
      final memo = LruMemoizer<String, int>(
        maxEntries: 2,
        ttl: const Duration(milliseconds: 30),
      );

      expect(memo.getOrCompute('a', () => ++computeCount), 1);
      expect(memo.getOrCompute('a', () => ++computeCount), 1);
      expect(memo.hits, 1);
      expect(memo.misses, 1);

      expect(memo.getOrCompute('b', () => ++computeCount), 2);
      // Touch 'a' so 'b' becomes LRU
      expect(memo.getOrCompute('a', () => ++computeCount), 1);
      // Inserting 'c' evicts 'b'
      expect(memo.getOrCompute('c', () => ++computeCount), 3);
      expect(memo.length, 2);

      // 'b' was evicted -> recomputes
      expect(memo.getOrCompute('b', () => ++computeCount), 4);

      // Wait for TTL expiry
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(memo.getOrCompute('b', () => ++computeCount), 5);
    });

    test('PricingMLService.calculateDeterministicEconomics hits cache on repeated quantized calls', () {
      final svc = PricingMLService.instance;
      svc.deterministicCacheForTesting.invalidate();
      svc.deterministicCacheForTesting.resetStats();

      final first = svc.calculateDeterministicEconomics(
        distanceKm: 12.04,
        durationMin: 24,
        vehicleType: VehicleType.car,
        bookedSeats: 1,
        fuelPrice: 285.0,
      );
      final second = svc.calculateDeterministicEconomics(
        distanceKm: 12.01, // same 0.1 km bucket
        durationMin: 24,
        vehicleType: VehicleType.car,
        bookedSeats: 1,
        fuelPrice: 285.0,
      );

      expect(second.totalFare, first.totalFare);
      expect(svc.deterministicCacheForTesting.misses, 1);
      expect(svc.deterministicCacheForTesting.hits, 1);
    });
  });

  group('RouteDpOptimizer (Bitmask DP)', () {
    test('optimizeTransitStops finds true global minimum order for out-of-order stops', () {
      const pickup = LocationPoint(latitude: 31.5000, longitude: 74.3000, address: 'Pickup');
      const dropoff = LocationPoint(latitude: 31.6000, longitude: 74.4000, address: 'Dropoff');
      const stopNearPickup = LocationPoint(latitude: 31.5200, longitude: 74.3200, address: 'Stop A');
      const stopMiddle = LocationPoint(latitude: 31.5500, longitude: 74.3500, address: 'Stop B');
      const stopNearDropoff = LocationPoint(latitude: 31.5800, longitude: 74.3800, address: 'Stop C');

      // Intentionally scrambled order: C -> A -> B
      final res = RouteDpOptimizer.optimizeTransitStops(
        pickup: pickup,
        dropoff: dropoff,
        stops: const [stopNearDropoff, stopNearPickup, stopMiddle],
      );

      expect(res.isAlreadyOptimal, isFalse);
      expect(res.savedDistanceKm, greaterThan(1.0));
      expect(res.optimizedStops.map((s) => s.address).toList(), [
        'Stop A',
        'Stop B',
        'Stop C',
      ]);
    });

    test('optimizePoolWaypoints strictly enforces pickup before dropoff precedence', () {
      final res = RouteDpOptimizer.optimizePoolWaypoints(
        driverLat: 31.5000,
        driverLng: 74.3000,
        pairs: const [
          PoolLegWaypointPair(
            rideId: 'r1',
            pickup: LocationPoint(latitude: 31.5100, longitude: 74.3100, address: 'P1'),
            dropoff: LocationPoint(latitude: 31.5600, longitude: 74.3600, address: 'D1'),
          ),
          PoolLegWaypointPair(
            rideId: 'r2',
            pickup: LocationPoint(latitude: 31.5200, longitude: 74.3200, address: 'P2'),
            dropoff: LocationPoint(latitude: 31.5800, longitude: 74.3800, address: 'D2'),
          ),
        ],
      );

      expect(res.orderedWaypoints.length, 4);
      final seq = res.orderedWaypoints.map((w) => '${w.rideId}:${w.type}').toList();
      expect(seq.indexOf('r1:pickup'), lessThan(seq.indexOf('r1:dropoff')));
      expect(seq.indexOf('r2:pickup'), lessThan(seq.indexOf('r2:dropoff')));
      expect(seq, ['r1:pickup', 'r2:pickup', 'r1:dropoff', 'r2:dropoff']);
    });
  });

  group('Greedy Offer Auto-Accept', () {
    test('rejects offer at ride.fare + 1 and accepts lowest offer <= ride.fare', () async {
      final provider = RideProvider();
      provider.setCurrentRideForTesting(
        RideModel(
          id: 'ride_greedy',
          riderId: 'p1',
          pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'A'),
          dropoff: const LocationPoint(latitude: 31.48, longitude: 74.30, address: 'B'),
          vehicleType: 'car',
          offeredFare: 300,
          suggestedFare: 300,
          distanceKm: 5.0,
          durationMin: 12.0,
          pin: '4321',
          isAutoNegotiateEnabled: true,
          maxAutoAcceptFare: 300,
          status: RideStatus.requested,
          createdAt: DateTime.now(),
        ),
      );

      provider.handleIncomingOffers([
        RideOffer(
          id: 'offer_over',
          rideId: 'ride_greedy',
          driverId: 'd1',
          driverName: 'D1',
          counterFare: 301,
          etaMinutes: 3,
          vehicleSummary: 'Alto',
          status: 'PENDING',
          createdAt: DateTime.now(),
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(provider.currentRide?.status, RideStatus.requested);

      provider.handleIncomingOffers([
        RideOffer(
          id: 'offer_over',
          rideId: 'ride_greedy',
          driverId: 'd1',
          driverName: 'D1',
          counterFare: 301,
          etaMinutes: 3,
          vehicleSummary: 'Alto',
          status: 'PENDING',
          createdAt: DateTime.now(),
        ),
        RideOffer(
          id: 'offer_ok',
          rideId: 'ride_greedy',
          driverId: 'd2',
          driverName: 'D2',
          counterFare: 290,
          etaMinutes: 4,
          vehicleSummary: 'WagonR',
          status: 'PENDING',
          createdAt: DateTime.now(),
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(provider.currentRide?.status, RideStatus.accepted);
      expect(provider.currentRide?.driverId, 'd2');
      provider.dispose();
    });
  });
}
