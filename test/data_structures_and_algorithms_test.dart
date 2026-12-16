import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/core/utils/async_queues.dart';
import 'package:swiftride/core/utils/binary_heap.dart';
import 'package:swiftride/core/utils/navigation_math.dart';
import 'package:swiftride/core/utils/route_dp_optimizer.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  group('BinaryHeap', () {
    test('topK selects smallest K elements in ascending order', () {
      final items = [42, 7, 19, 3, 88, 12, 5, 31, 1, 27];
      final top3 = BinaryHeap.topK<int>(items, 3, (a, b) => a.compareTo(b));
      expect(top3, [1, 3, 5]);
    });

    test('min-heap peek and pop maintain sorted invariant', () {
      final heap = BinaryHeap<int>((a, b) => a.compareTo(b));
      for (final v in [50, 10, 30, 20, 40]) {
        heap.push(v);
      }
      expect(heap.peek, 10);
      expect([
        heap.pop(),
        heap.pop(),
        heap.pop(),
        heap.pop(),
        heap.pop(),
      ], [10, 20, 30, 40, 50]);
    });
  });

  group('RideStatus & OfferStatus DAG', () {
    test('enforces valid forward transitions and blocks backward regressions', () {
      expect(RideStatus.requested.canTransitionTo(RideStatus.accepted), isTrue);
      expect(RideStatus.accepted.canTransitionTo(RideStatus.inProgress), isTrue);
      expect(RideStatus.inProgress.canTransitionTo(RideStatus.completed), isTrue);

      expect(RideStatus.completed.canTransitionTo(RideStatus.requested), isFalse);
      expect(RideStatus.cancelled.canTransitionTo(RideStatus.accepted), isFalse);
      expect(RideStatus.inProgress.canTransitionTo(RideStatus.requested), isFalse);

      expect(OfferStatusDag.canTransition('PENDING', 'ACCEPTED'), isTrue);
      expect(OfferStatusDag.canTransition('ACCEPTED', 'PENDING'), isFalse);
    });
  });

  group('SpatialPolylineIndex', () {
    test('indexes >80-vertex polyline and matches distance accurately', () {
      final polyline = List<LatLng>.generate(
        150,
        (i) => LatLng(31.5000 + i * 0.001, 74.3000 + (i.isEven ? 0.0 : 0.0002)),
      );
      final index = SpatialPolylineIndex(polyline);
      final nearPoint = const LatLng(31.5500, 74.3001);
      final hits = index.queryNeighborhood(nearPoint);
      expect(hits, isNotEmpty);

      final dist = distanceToPolylineMeters(nearPoint, polyline, spatialIndex: index);
      expect(dist, lessThan(30.0));
    });
  });

  group('Async Queues (BoundedRingQueue, SerialAsyncQueue, ConflatedTaskSlot)', () {
    test('BoundedRingQueue drops oldest on overflow and drains FIFO', () {
      final q = BoundedRingQueue<int>(capacity: 3);
      q.enqueue(1);
      q.enqueue(2);
      q.enqueue(3);
      q.enqueue(4);
      expect(q.length, 3);
      expect(q.drain(), [2, 3, 4]);
      expect(q.isEmpty, isTrue);
    });

    test('SerialAsyncQueue executes same-key tasks sequentially in FIFO order', () async {
      final q = SerialAsyncQueue();
      final events = <String>[];

      final f1 = q.enqueue('ride_1', () async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        events.add('first');
        return 1;
      });
      final f2 = q.enqueue('ride_1', () async {
        events.add('second');
        return 2;
      });

      expect(await Future.wait([f1, f2]), [1, 2]);
      expect(events, ['first', 'second']);
    });

    test('ConflatedTaskSlot supersedes intermediate unstarted task', () async {
      final slot = ConflatedTaskSlot<int, int>();
      final firstGate = Completer<void>();

      final f1 = slot.submit(1, (v) async {
        await firstGate.future;
        return v * 10;
      });
      final f2 = slot.submit(2, (v) async => v * 10);
      final f2Expect =
          expectLater(f2, throwsA(isA<ConflatedSupersededException>()));
      final f3 = slot.submit(3, (v) async => v * 10);

      firstGate.complete();

      expect(await f1, 10);
      await f2Expect;
      expect(await f3, 30);
    });
  });

  group('Iterative LIFO Douglas-Peucker & Pool Greedy Fallback', () {
    test('decimatePolyline simplifies 5000 points without recursion overflow', () {
      final pts = List<LatLng>.generate(
        5000,
        (i) => LatLng(31.5000 + i * 0.0001, 74.3000 + (i % 7) * 0.00005),
      );
      final simplified = PolylineSimplifier.decimate(pts, 120);
      expect(simplified.length, lessThanOrEqualTo(120));
      expect(simplified.first.latitude, pts.first.latitude);
      expect(simplified.last.latitude, pts.last.latitude);
    });

    test('optimizePoolWaypoints uses Greedy fallback for >5 pairs while preserving precedence', () {
      final pairs = List<PoolLegWaypointPair>.generate(
        6,
        (i) => PoolLegWaypointPair(
          rideId: 'r${i + 1}',
          pickup: LocationPoint(
            latitude: 31.50 + i * 0.005,
            longitude: 74.30 + i * 0.005,
            address: 'P${i + 1}',
          ),
          dropoff: LocationPoint(
            latitude: 31.55 + i * 0.005,
            longitude: 74.35 + i * 0.005,
            address: 'D${i + 1}',
          ),
        ),
      );

      final res = RouteDpOptimizer.optimizePoolWaypoints(
        driverLat: 31.49,
        driverLng: 74.29,
        pairs: pairs,
      );
      expect(res.orderedWaypoints.length, 12);
      final seq = res.orderedWaypoints.map((w) => '${w.rideId}:${w.type}').toList();
      for (var i = 1; i <= 6; i++) {
        expect(seq.indexOf('r$i:pickup'), lessThan(seq.indexOf('r$i:dropoff')));
      }
    });
  });

  group('1D Segment DP Shared Economics', () {
    test('enforces 1.18x cost floor without exceeding soloMaxFare', () {
      final ml = PricingMLService.instance;
      final res = ml.recalculateSharedLegFares(
        vehicleType: VehicleType.car,
        fuelPricePerL: 265.0,
        detourKm: 1.5,
        legs: [
          SharedPassengerLeg(
            rideId: 'r1',
            passengerUid: 'u1',
            soloMaxFare: 450,
            currentFare: 450,
            bookedSeats: 1,
            soloDistanceKm: 1.0,
            sharedDistanceKm: 9.0,
            pinVerified: true,
          ),
          SharedPassengerLeg(
            rideId: 'r2',
            passengerUid: 'u2',
            soloMaxFare: 420,
            currentFare: 420,
            bookedSeats: 1,
            soloDistanceKm: 1.0,
            sharedDistanceKm: 9.0,
            pinVerified: true,
          ),
        ],
      );

      expect(res.totalDriverGross, greaterThanOrEqualTo(res.directCostFloor));
      for (final leg in res.legs) {
        expect(leg.currentFare, lessThanOrEqualTo(leg.soloMaxFare));
      }
    });
  });
}
