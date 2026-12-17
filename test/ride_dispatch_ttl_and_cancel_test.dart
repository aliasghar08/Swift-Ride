import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/presentation/common/live_navigation_hud.dart';
import 'package:swiftride/presentation/driver/widgets/ride_offer_countdown_badge.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/services/firestore/firestore_ride_service.dart';
import 'package:swiftride/services/native_map_service.dart';
import 'package:swiftride/services/ride_dispatch_service.dart';

RideModel _makeRide({
  required String id,
  RideStatus status = RideStatus.requested,
  String? driverId,
  DateTime? expiresAt,
  int ttlSeconds = 60,
  List<String> declinedByDrivers = const [],
}) {
  return RideModel(
    id: id,
    riderId: 'rider_1',
    driverId: driverId,
    status: status,
    pickup: const LocationPoint(latitude: 31.5204, longitude: 74.3587, address: 'Pickup'),
    dropoff: const LocationPoint(latitude: 31.5497, longitude: 74.3436, address: 'Dropoff'),
    offeredFare: 350,
    suggestedFare: 350,
    distanceKm: 5.0,
    durationMin: 12.0,
    pin: '1234',
    createdAt: DateTime.now(),
    expiresAt: expiresAt ?? DateTime.now().add(Duration(seconds: ttlSeconds)),
    ttlSeconds: ttlSeconds,
    declinedByDrivers: declinedByDrivers,
  );
}

DriverProfile _makeDriver({String userId = 'driver_1'}) {
  return DriverProfile(
    userId: userId,
    licenseNumber: 'LHR-9988',
    subscriptionExpiresAt: DateTime.now().add(const Duration(days: 30)),
    createdAt: DateTime.now(),
    vehicle: const VehicleInfo(
      make: 'Suzuki',
      model: 'Alto',
      year: 2022,
      plate: 'LEA-1234',
      color: 'White',
    ),
    cnicStatus: 'verified',
  );
}

void main() {
  group('TTL & Clock-Skew Auto-Discard', () {
    test('RideModel.remainingMs and isExpired respect clockOffsetMs', () {
      final expiresAt = DateTime.now().add(const Duration(seconds: 30));
      final ride = _makeRide(id: 'r_ttl', expiresAt: expiresAt, ttlSeconds: 30);

      expect(ride.isExpired(), isFalse);
      expect(ride.remainingMs(), greaterThan(20000));

      // Simulate server clock 35s ahead of local clock -> ride should be expired
      expect(ride.isExpired(clockOffsetMs: 35000), isTrue);
      expect(ride.remainingMs(clockOffsetMs: 35000), equals(0));
    });

    test('RideDispatchService.isRideDiscardedOrExpired handles status, declines, and expiry', () {
      final service = RideDispatchService();
      final futureMs = DateTime.now().add(const Duration(seconds: 40)).millisecondsSinceEpoch;
      final pastMs = DateTime.now().subtract(const Duration(seconds: 5)).millisecondsSinceEpoch;

      expect(
        service.isRideDiscardedOrExpired({
          'status': 'REQUESTED',
          'expiresAt': futureMs,
          'declinedByDrivers': <String>[],
        }, driverId: 'd1'),
        isFalse,
      );

      expect(
        service.isRideDiscardedOrExpired({
          'status': 'REQUESTED',
          'expiresAt': futureMs,
          'declinedByDrivers': ['d1'],
        }, driverId: 'd1'),
        isTrue,
      );

      expect(
        service.isRideDiscardedOrExpired({
          'status': 'REQUESTED',
          'expiresAt': pastMs,
        }, driverId: 'd1'),
        isTrue,
      );

      expect(
        service.isRideDiscardedOrExpired({
          'status': 'CANCELLED',
          'expiresAt': futureMs,
        }, driverId: 'd1'),
        isTrue,
      );
    });
  });

  group('Atomic Ride Acceptance & Demo Driver Fallback', () {
    test('resolveDriverId falls back to demo_driver_01 when FirebaseAuth is unavailable', () {
      final service = RideDispatchService();
      expect(service.resolveDriverId(), equals('demo_driver_01'));
      expect(service.resolveDriverId(fallbackDemoId: 'demo_99'), equals('demo_99'));
    });

    test('acceptRideAtomically accepts an open unexpired ride', () async {
      final firestore = FirestoreRideService();
      final dispatch = RideDispatchService(rideService: firestore);
      final ride = _makeRide(id: 'r_accept_1');
      firestore.putMemoryRide(ride);

      final provider = RideProvider(
        firestore: firestore,
        dispatchService: dispatch,
        initialRide: ride,
      );

      final outcome = await provider.acceptRideAtomically(
        rideId: ride.id,
        driver: _makeDriver(userId: ''),
        driverName: 'Demo Captain',
        acceptedFare: 350,
      );

      expect(outcome, equals(RideAcceptOutcome.accepted));
      final updated = await firestore.getRide(ride.id);
      expect(updated?.status, equals(RideStatus.accepted));
      expect(updated?.driverId, equals('demo_driver_01'));
    });

    test('acceptRideAtomically rejects expired, cancelled, and already-taken rides', () async {
      final firestore = FirestoreRideService();
      final dispatch = RideDispatchService(rideService: firestore);
      final provider = RideProvider(firestore: firestore, dispatchService: dispatch);
      final driver = _makeDriver(userId: 'd_test');

      final expiredRide = _makeRide(
        id: 'r_exp',
        expiresAt: DateTime.now().subtract(const Duration(seconds: 2)),
      );
      firestore.putMemoryRide(expiredRide);
      expect(
        await provider.acceptRideAtomically(
          rideId: expiredRide.id,
          driver: driver,
          driverName: 'Test',
        ),
        equals(RideAcceptOutcome.expired),
      );
      expect((await firestore.getRide(expiredRide.id))?.status, equals(RideStatus.expired));

      final cancelledRide = _makeRide(id: 'r_can', status: RideStatus.cancelled);
      firestore.putMemoryRide(cancelledRide);
      expect(
        await provider.acceptRideAtomically(
          rideId: cancelledRide.id,
          driver: driver,
          driverName: 'Test',
        ),
        equals(RideAcceptOutcome.alreadyCancelled),
      );

      final takenRide = _makeRide(
        id: 'r_taken',
        status: RideStatus.accepted,
        driverId: 'other_driver',
      );
      firestore.putMemoryRide(takenRide);
      expect(
        await provider.acceptRideAtomically(
          rideId: takenRide.id,
          driver: driver,
          driverName: 'Test',
        ),
        equals(RideAcceptOutcome.alreadyTaken),
      );
    });
  });

  group('Dual-Mode Cancel / Decline', () {
    test('declineIncomingRide records driverId in declinedByDrivers while keeping ride open', () async {
      final firestore = FirestoreRideService();
      final dispatch = RideDispatchService(rideService: firestore);
      final ride = _makeRide(id: 'r_dec_1');
      firestore.putMemoryRide(ride);

      final provider = RideProvider(firestore: firestore, dispatchService: dispatch);
      await provider.declineIncomingRide(ride.id, fallbackDemoDriverId: 'driver_1');

      final updated = await firestore.getRide(ride.id);
      expect(updated?.status, equals(RideStatus.requested));
      expect(updated?.declinedByDrivers, contains('driver_1'));
      expect(updated?.isDiscardedForDriver('driver_1'), isTrue);
      expect(updated?.isDiscardedForDriver('driver_2'), isFalse);
    });

    test('cancelActiveDriverRide cancels accepted trip and clears currentRide', () async {
      final firestore = FirestoreRideService();
      final dispatch = RideDispatchService(rideService: firestore);
      final ride = _makeRide(
        id: 'r_act_cancel',
        status: RideStatus.accepted,
        driverId: 'driver_1',
      );
      firestore.putMemoryRide(ride);

      final provider = RideProvider(
        firestore: firestore,
        dispatchService: dispatch,
        initialRide: ride,
      );

      await provider.cancelActiveDriverRide(
        ride.id,
        fallbackDemoDriverId: 'driver_1',
        reason: 'Traffic blocked',
      );

      expect(provider.currentRide, isNull);
      final updated = await firestore.getRide(ride.id);
      expect(updated?.status, equals(RideStatus.cancelled));
      expect(updated?.cancelledBy, equals('driver'));
      expect(updated?.cancelReason, equals('Traffic blocked'));
    });
  });

  group('RideOfferCountdownBadge', () {
    testWidgets('ticks down and triggers onExpired when TTL reaches 0', (tester) async {
      var expiredCount = 0;
      final ride = _makeRide(
        id: 'r_badge',
        expiresAt: DateTime.now().add(const Duration(milliseconds: 1100)),
        ttlSeconds: 10,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RideOfferCountdownBadge(
              ride: ride,
              onExpired: () => expiredCount++,
            ),
          ),
        ),
      );

      expect(find.textContaining('s'), findsOneWidget);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1300)));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(expiredCount, equals(1));
      expect(find.text('Expired'), findsOneWidget);
    });

    test('default RideModel.defaultTtlSeconds is 180s and per-driver timeout does not poison global ride', () async {
      expect(RideModel.defaultTtlSeconds, equals(180));
      final firestore = FirestoreRideService();
      final dispatch = RideDispatchService(rideService: firestore);
      final ride = _makeRide(id: 'r_per_driver_ttl', ttlSeconds: 180);
      firestore.putMemoryRide(ride);

      final provider = RideProvider(firestore: firestore, dispatchService: dispatch);
      await provider.declineIncomingRide(
        ride.id,
        fallbackDemoDriverId: 'driver_1',
        reason: 'offer_timeout',
      );

      final updated = await firestore.getRide(ride.id);
      expect(updated?.status, equals(RideStatus.requested));
      expect(updated?.isDiscardedForDriver('driver_1'), isTrue);
      expect(updated?.isDiscardedForDriver('driver_2'), isFalse);
    });

    testWidgets('accepted ride engages LiveNavigationHud immediately for pickup stage', (tester) async {
      final firestore = FirestoreRideService();
      final dispatch = RideDispatchService(rideService: firestore);
      final ride = _makeRide(id: 'r_nav_handoff');
      firestore.putMemoryRide(ride);

      final provider = RideProvider(
        firestore: firestore,
        dispatchService: dispatch,
        initialRide: ride,
      );

      final outcome = await provider.acceptRideAtomically(
        rideId: ride.id,
        driver: _makeDriver(userId: 'driver_1'),
        driverName: 'Captain Ali',
        acceptedFare: 350,
      );
      expect(outcome, equals(RideAcceptOutcome.accepted));
      expect(provider.currentRide?.status, equals(RideStatus.accepted));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveNavigationHud(
              isDriver: true,
              activeRoute: null,
              currentVehicleLocation: LatLng(ride.pickup.latitude, ride.pickup.longitude),
              currentSpeedKmh: 25,
              heading: 0,
              destinationAddress: ride.pickup.address,
              remainingDistanceKm: 2.0,
              remainingDurationMin: 5.0,
              isMapPanned: false,
              is3DMode: true,
              isTrafficLayerActive: false,
              onRecenter: () {},
              onToggle3D: (_) {},
              onToggleTraffic: (_) {},
            ),
          ),
        ),
      );

      expect(find.textContaining('Pickup'), findsWidgets);
    });
  });
}
