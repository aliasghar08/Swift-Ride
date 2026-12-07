import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/trip_economics_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/common/collapsible_route_sheet.dart';
import 'package:swiftride/presentation/view_models/driver_view_model.dart';
import 'package:swiftride/presentation/widgets/trip_economics_sheet.dart';
import 'package:swiftride/providers/ride_provider.dart';

class _ThrowingRideProvider extends RideProvider {
  @override
  Future<String?> submitDriverCounterOffer({
    required String rideId,
    required DriverProfile driver,
    required String driverName,
    required double counterFare,
  }) async {
    throw Exception('Simulated network failure');
  }
}

void main() {
  group('TripEconomicsSheet safe fallback & modal opening', () {
    testWidgets('opens cleanly even when distanceKm and durationMin are 0 or NaN',
        (tester) async {
      final zeroEcon = TripEconomics.calculate(
        distanceKm: 0.0,
        durationMin: 0.0,
        fare: 85.0,
        vehicleType: VehicleType.bike,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => TripEconomicsSheet.show(
                  ctx,
                  economics: zeroEcon,
                  isDriverView: true,
                ),
                child: const Text('Economics >'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Economics >'));
      await tester.pumpAndSettle();

      expect(find.byType(TripEconomicsSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('CollapsibleRouteSheet deferToChild hit-testing', () {
    testWidgets('child action button fires tap without being swallowed by drag detector',
        (tester) async {
      var tapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: CollapsibleRouteSheet(
                    compactTitle: 'Fare: PKR 85 • 2.5 km',
                    compactAction: ElevatedButton(
                      onPressed: () => tapped = true,
                      child: const Text('Accept'),
                    ),
                    expandedChild: const Text('Details'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Accept'));
      await tester.pump();
      expect(tapped, isTrue);
    });
  });

  group('DriverViewModel bidding state & self-ride guard', () {
    test('resets isBiddingBusy in finally even if submitDriverCounterOffer throws',
        () async {
      final vm = DriverViewModel();
      final throwingProv = _ThrowingRideProvider();
      final driver = DriverProfile.empty(userId: 'driver_1');

      final err = await vm.submitCounterOffer(
        rideProv: throwingProv,
        driver: driver,
        driverName: 'Captain Test',
        rideId: 'ride_1',
        fare: 120.0,
      );

      expect(err, contains('Simulated network failure'));
      expect(vm.isBiddingBusy, isFalse);

      vm.dispose();
      throwingProv.dispose();
    });

    test('blocks self-ride counter offer when riderId equals driver userId',
        () async {
      final ride = RideModel(
        id: 'ride_self_1',
        riderId: 'same_uid_123',
        status: RideStatus.requested,
        pickup: const LocationPoint(
          latitude: 33.7,
          longitude: 73.0,
          address: 'Pickup',
        ),
        dropoff: const LocationPoint(
          latitude: 33.6,
          longitude: 73.1,
          address: 'Dropoff',
        ),
        offeredFare: 100,
        suggestedFare: 120,
        distanceKm: 2.5,
        durationMin: 8,
        pin: '1234',
        createdAt: DateTime.now(),
      );
      final rideProv = RideProvider(initialRide: ride);
      final driver = DriverProfile.empty(userId: 'same_uid_123');

      final err = await rideProv.submitDriverCounterOffer(
        rideId: 'ride_self_1',
        driver: driver,
        driverName: 'Self Driver',
        counterFare: 100,
      );

      expect(err, contains('Cannot accept your own passenger request'));
      rideProv.dispose();
    });
  });
}
