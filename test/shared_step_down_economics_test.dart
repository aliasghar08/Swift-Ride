import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/widgets/shared_trip_economics_sheet.dart';

void main() {
  group('Shared Solo-Ceiling & Step-Down Economics', () {
    final pricing = PricingMLService();

    test('Solo shared passenger (1/4 seats) pays 100% soloMaxFare if no co-passenger boards', () {
      final soloRide = RideModel(
        id: 'ride_solo_1',
        riderId: 'pass_a',
        pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'Pickup A'),
        dropoff: const LocationPoint(latitude: 31.47, longitude: 74.27, address: 'Dropoff A'),
        offeredFare: 520,
        acceptedFare: 520,
        suggestedFare: 520,
        distanceKm: 10.0,
        durationMin: 22.0,
        pin: '5228',
        createdAt: DateTime.now(),
        vehicleType: 'car',
        bookedSeats: 1,
        isShared: true,
        soloMaxFare: 520,
        currentEffectiveFare: 520,
      );

      expect(soloRide.soloMaxFare, 520.0);
      expect(soloRide.currentEffectiveFare, 520.0);
      expect(soloRide.fare, 520.0);
      expect(soloRide.totalSavedPkr, 0.0);

      final res = pricing.recalculateSharedLegFares(
        legs: const [
          SharedPassengerLeg(
            passengerUid: 'pass_a',
            rideId: 'ride_solo_1',
            bookedSeats: 1,
            soloDistanceKm: 10.0,
            sharedDistanceKm: 0.0,
            soloMaxFare: 520.0,
            currentFare: 520.0,
            pinVerified: true,
          ),
        ],
        vehicleType: VehicleType.car,
        fuelPricePerL: 285.0,
      );

      expect(res.legs.single.currentFare, 520.0);
      expect(res.totalDriverGross, 520.0);
    });

    test('Fare stays locked at soloMaxFare if co-passenger has not verified 4-digit PIN', () {
      final res = pricing.recalculateSharedLegFares(
        legs: const [
          SharedPassengerLeg(
            passengerUid: 'pass_a',
            rideId: 'ride_a',
            bookedSeats: 1,
            soloDistanceKm: 4.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 520.0,
            currentFare: 520.0,
            pinVerified: true,
          ),
          SharedPassengerLeg(
            passengerUid: 'pass_b',
            rideId: 'ride_b',
            bookedSeats: 1,
            soloDistanceKm: 0.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 320.0,
            currentFare: 320.0,
            pinVerified: false, // Cancelled or not yet boarded with PIN
          ),
        ],
        vehicleType: VehicleType.car,
        fuelPricePerL: 285.0,
        detourKm: 0.6,
      );

      expect(res.legs[0].currentFare, 520.0);
    });

    test('PIN verification of 2nd and 3rd passengers steps down fares while increasing driver profit above 1.18x floor', () {
      final soloRes = pricing.recalculateSharedLegFares(
        legs: const [
          SharedPassengerLeg(
            passengerUid: 'pass_a',
            rideId: 'ride_a',
            bookedSeats: 1,
            soloDistanceKm: 10.0,
            sharedDistanceKm: 0.0,
            soloMaxFare: 520.0,
            currentFare: 520.0,
            pinVerified: true,
          ),
        ],
        vehicleType: VehicleType.car,
        fuelPricePerL: 285.0,
      );

      final twoPaxRes = pricing.recalculateSharedLegFares(
        legs: const [
          SharedPassengerLeg(
            passengerUid: 'pass_a',
            rideId: 'ride_a',
            bookedSeats: 1,
            soloDistanceKm: 4.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 520.0,
            currentFare: 520.0,
            pinVerified: true,
          ),
          SharedPassengerLeg(
            passengerUid: 'pass_b',
            rideId: 'ride_b',
            bookedSeats: 1,
            soloDistanceKm: 0.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 320.0,
            currentFare: 320.0,
            pinVerified: true,
          ),
        ],
        vehicleType: VehicleType.car,
        fuelPricePerL: 285.0,
        detourKm: 0.6,
      );

      expect(twoPaxRes.legs[0].currentFare, lessThan(520.0));
      expect(twoPaxRes.legs[1].currentFare, lessThanOrEqualTo(320.0));
      expect(twoPaxRes.totalDriverGross, greaterThanOrEqualTo(twoPaxRes.directCostFloor));
      expect(twoPaxRes.driverNetProfit, greaterThan(soloRes.driverNetProfit));

      final threePaxRes = pricing.recalculateSharedLegFares(
        legs: const [
          SharedPassengerLeg(
            passengerUid: 'pass_a',
            rideId: 'ride_a',
            bookedSeats: 1,
            soloDistanceKm: 4.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 520.0,
            currentFare: 520.0,
            pinVerified: true,
          ),
          SharedPassengerLeg(
            passengerUid: 'pass_b',
            rideId: 'ride_b',
            bookedSeats: 1,
            soloDistanceKm: 0.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 320.0,
            currentFare: 320.0,
            pinVerified: true,
          ),
          SharedPassengerLeg(
            passengerUid: 'pass_c',
            rideId: 'ride_c',
            bookedSeats: 1,
            soloDistanceKm: 0.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 320.0,
            currentFare: 320.0,
            pinVerified: true,
          ),
        ],
        vehicleType: VehicleType.car,
        fuelPricePerL: 285.0,
        detourKm: 1.2,
      );

      expect(threePaxRes.legs[0].currentFare, lessThanOrEqualTo(twoPaxRes.legs[0].currentFare));
      expect(threePaxRes.totalDriverGross, greaterThanOrEqualTo(threePaxRes.directCostFloor));
      expect(threePaxRes.driverNetProfit, greaterThan(twoPaxRes.driverNetProfit));
    });

    test('VehiclePoolingProfile defines vehicle-specific corridor limits and uplifts', () {
      final rikshaw = VehiclePoolingProfile.forVehicle(VehicleType.rikshaw);
      final car = VehiclePoolingProfile.forVehicle(VehicleType.car);
      final sevenSeater = VehiclePoolingProfile.forVehicle(VehicleType.sevenSeater);
      final bike = VehiclePoolingProfile.forVehicle(VehicleType.bike);

      expect(rikshaw.maxPassengerSeats, 2);
      expect(rikshaw.maxDetourKm, 0.8);
      expect(rikshaw.minOverlapKm, 1.5);
      expect(rikshaw.multiStopUplift, 1.08);

      expect(car.maxPassengerSeats, 4);
      expect(car.maxDetourKm, 1.5);
      expect(car.minOverlapKm, 2.0);
      expect(car.multiStopUplift, 1.12);

      expect(sevenSeater.maxPassengerSeats, 6);
      expect(sevenSeater.maxDetourKm, 2.2);
      expect(sevenSeater.minOverlapKm, 2.5);
      expect(sevenSeater.multiStopUplift, 1.16);

      expect(bike.maxPassengerSeats, 1);
    });

    test('Heavy traffic & poor road quality increase per-leg fuel share and cost floor vs free-flow', () {
      final freeFlow = pricing.recalculateSharedLegFares(
        legs: const [
          SharedPassengerLeg(
            passengerUid: 'p1',
            rideId: 'r1',
            bookedSeats: 1,
            soloDistanceKm: 4.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 520.0,
            currentFare: 520.0,
            pinVerified: true,
            congestionRatio: 1.0,
            roadQuality: 1,
            acEnabled: false,
          ),
          SharedPassengerLeg(
            passengerUid: 'p2',
            rideId: 'r2',
            bookedSeats: 1,
            soloDistanceKm: 0.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 320.0,
            currentFare: 320.0,
            pinVerified: true,
            congestionRatio: 1.0,
            roadQuality: 1,
            acEnabled: false,
          ),
        ],
        vehicleType: VehicleType.car,
        fuelPricePerL: 285.0,
        detourKm: 0.6,
      );

      final heavyTraffic = pricing.recalculateSharedLegFares(
        legs: const [
          SharedPassengerLeg(
            passengerUid: 'p1',
            rideId: 'r1',
            bookedSeats: 1,
            soloDistanceKm: 4.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 520.0,
            currentFare: 520.0,
            pinVerified: true,
            congestionRatio: 1.8,
            roadQuality: 2,
            acEnabled: true,
          ),
          SharedPassengerLeg(
            passengerUid: 'p2',
            rideId: 'r2',
            bookedSeats: 1,
            soloDistanceKm: 0.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 320.0,
            currentFare: 320.0,
            pinVerified: true,
            congestionRatio: 1.8,
            roadQuality: 2,
            acEnabled: true,
          ),
        ],
        vehicleType: VehicleType.car,
        fuelPricePerL: 285.0,
        detourKm: 0.6,
      );

      expect(heavyTraffic.directCostFloor, greaterThan(freeFlow.directCostFloor));
      expect(
        heavyTraffic.legs[0].estimatedFuelSharePkr,
        greaterThan(freeFlow.legs[0].estimatedFuelSharePkr),
      );
      expect(
        heavyTraffic.legs[0].platformFeePkr + heavyTraffic.legs[0].driverPayoutSharePkr,
        closeTo(heavyTraffic.legs[0].currentFare, 0.5),
      );
    });

    testWidgets('SharedTripEconomicsSheet hides driver net profit in Passenger view and shows it in Driver view', (tester) async {
      final ride = RideModel(
        id: 'ride_shared_widget',
        riderId: 'pass_a',
        pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'Pickup A'),
        dropoff: const LocationPoint(latitude: 31.47, longitude: 74.27, address: 'Dropoff A'),
        offeredFare: 520,
        acceptedFare: 520,
        suggestedFare: 520,
        distanceKm: 10.0,
        durationMin: 20.0,
        pin: '1234',
        createdAt: DateTime(2026, 1, 1),
        vehicleType: 'car',
        bookedSeats: 1,
        isShared: true,
        soloMaxFare: 520,
        currentEffectiveFare: 360,
        activeLegs: const [
          SharedPassengerLeg(
            passengerUid: 'pass_a',
            rideId: 'ride_shared_widget',
            bookedSeats: 1,
            soloDistanceKm: 4.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 520.0,
            currentFare: 360.0,
            pinVerified: true,
            congestionRatio: 1.6,
            estimatedFuelSharePkr: 95.0,
            platformFeePkr: 7.2,
            driverPayoutSharePkr: 352.8,
          ),
          SharedPassengerLeg(
            passengerUid: 'pass_b',
            rideId: 'ride_b',
            bookedSeats: 1,
            soloDistanceKm: 0.0,
            sharedDistanceKm: 6.0,
            soloMaxFare: 320.0,
            currentFare: 230.0,
            pinVerified: true,
            congestionRatio: 1.6,
            estimatedFuelSharePkr: 65.0,
            platformFeePkr: 4.6,
            driverPayoutSharePkr: 225.4,
          ),
        ],
      );

      // Passenger View
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SharedTripEconomicsSheet(
              ride: ride,
              isDriverView: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Shared Passenger Fare Breakdown'), findsOneWidget);
      expect(find.text('Solo Max Fare'), findsOneWidget);
      expect(find.text('Current Live Fare'), findsOneWidget);
      expect(find.text('Heavy Traffic'), findsOneWidget);
      expect(find.text('2% Swift Ride Platform Fee • 98% Captain Payout'), findsOneWidget);
      expect(find.text('Driver Pure Net Profit'), findsNothing);
      expect(find.textContaining('/min'), findsNothing);

      // Driver View
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SharedTripEconomicsSheet(
              ride: ride,
              isDriverView: true,
              platformFeeRate: 0.02,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Shared Trip Captain Economics'), findsOneWidget);
      expect(find.text('Driver Pure Net Profit'), findsOneWidget);
      expect(find.textContaining('/min'), findsOneWidget);
      expect(find.text('Per-Passenger Live Fares (2)'), findsOneWidget);
    });
  });
}
