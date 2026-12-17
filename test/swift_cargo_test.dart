import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/ai/presentation/providers/ai_chat_provider.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/cargo_batch_model.dart';
import 'package:swiftride/domain/models/cargo_details_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/driver/driver_dashboard_screen.dart';
import 'package:swiftride/presentation/rider/widgets/cargo_details_sheet.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';

void main() {
  group('Swift Cargo Pakistan Tiers & Matching Tests', () {
    test('CargoDetails validates 0.1–25.0 kg bounds, size presets, and batch eligibility', () {
      expect(CargoDetails.isValidWeight(0.0), isFalse);
      expect(CargoDetails.isValidWeight(0.1), isTrue);
      expect(CargoDetails.isValidWeight(25.0), isTrue);
      expect(CargoDetails.isValidWeight(25.1), isFalse);

      expect(CargoWeightTier.fromWeight(3.0), CargoWeightTier.light0to5);
      expect(CargoWeightTier.fromWeight(8.5), CargoWeightTier.medium5to12);
      expect(CargoWeightTier.fromWeight(22.0), CargoWeightTier.heavy12to25);

      const batchOk = CargoDetails(
        title: 'Flyer',
        weightKg: 4.5,
        sizePreset: ParcelSizePreset.flyer,
        speedMode: DeliverySpeedMode.routeSaverBatch,
        isFragile: false,
        recipientName: 'Ali',
        recipientPhone: '+923001112233',
      );
      expect(batchOk.isBatchEligible, isTrue);

      const batchTooHeavy = CargoDetails(
        title: 'Box',
        weightKg: 6.0,
        sizePreset: ParcelSizePreset.shoebox,
        isFragile: false,
        recipientName: 'Ali',
        recipientPhone: '+923001112233',
      );
      expect(batchTooHeavy.isBatchEligible, isFalse);

      const batchFragile = CargoDetails(
        title: 'Glass',
        weightKg: 2.0,
        sizePreset: ParcelSizePreset.shoebox,
        isFragile: true,
        recipientName: 'Ali',
        recipientPhone: '+923001112233',
      );
      expect(batchFragile.isBatchEligible, isFalse);
    });

    test('Pakistan driver caps: 10 kg bike, 15 kg bike+rack, 25 kg rickshaw/car & TRUNK_BOX gate', () {
      final bikeDriver = DriverProfile.empty(userId: 'd_bike').copyWith(
        vehicle: const VehicleInfo(
          make: 'Honda',
          model: 'CD 70',
          year: 2022,
          plate: 'FD-111',
          color: 'Red',
          type: 'bike',
        ),
      );
      final rackBikeDriver = bikeDriver.copyWith(hasDeliveryRack: true);
      final rickshawDriver = DriverProfile.empty(userId: 'd_rik').copyWith(
        vehicle: const VehicleInfo(
          make: 'Sazgar',
          model: 'Auto',
          year: 2022,
          plate: 'FD-333',
          color: 'Green',
          type: 'rikshaw',
        ),
      );

      expect(bikeDriver.effectiveMaxCargoWeightKg, 10.0);
      expect(rackBikeDriver.effectiveMaxCargoWeightKg, 15.0);
      expect(rickshawDriver.effectiveMaxCargoWeightKg, 25.0);

      final trunkBoxOrder = RideModel(
        id: 'cargo_trunk',
        riderId: 'sender_1',
        pickup: const LocationPoint(latitude: 31.4, longitude: 73.0, address: 'A'),
        dropoff: const LocationPoint(latitude: 31.5, longitude: 73.1, address: 'B'),
        offeredFare: 450,
        suggestedFare: 450,
        distanceKm: 8,
        durationMin: 20,
        pin: '1234',
        createdAt: DateTime.now(),
        bookingType: 'cargo',
        cargoDetails: const CargoDetails(
          title: 'Pedestal Fan',
          weightKg: 3.5,
          sizePreset: ParcelSizePreset.trunkBox,
          recipientName: 'Ali',
          recipientPhone: '+923001112233',
        ),
      );

      expect(RideProvider.isDriverEligibleForCargo(trunkBoxOrder, bikeDriver), isFalse);
      expect(RideProvider.isDriverEligibleForCargo(trunkBoxOrder, rackBikeDriver), isFalse);
      expect(RideProvider.isDriverEligibleForCargo(trunkBoxOrder, rickshawDriver), isTrue);
    });

    test('DriverActiveCargoBatch enforces 2-parcel cap, 1.8 km corridor, waypoint PIN/OTP order, and batch economics', () {
      final bikeDriver = DriverProfile.empty(userId: 'd_bike').copyWith(
        vehicle: const VehicleInfo(
          make: 'Honda',
          model: 'CD 70',
          year: 2022,
          plate: 'FD-111',
          color: 'Red',
          type: 'bike',
        ),
      );

      final orderA = RideModel(
        id: 'ord_a',
        riderId: 's_a',
        pickup: const LocationPoint(latitude: 31.4187, longitude: 73.0791, address: 'Clock Tower'),
        dropoff: const LocationPoint(latitude: 31.4504, longitude: 73.1350, address: 'Superior College'),
        offeredFare: 240,
        suggestedFare: 240,
        distanceKm: 6.5,
        durationMin: 15,
        pin: '1111',
        createdAt: DateTime.now(),
        bookingType: 'cargo',
        cargoDetails: const CargoDetails(
          title: 'Docs A',
          weightKg: 3.5,
          sizePreset: ParcelSizePreset.flyer,
          speedMode: DeliverySpeedMode.routeSaverBatch,
          recipientName: 'Rec A',
          recipientPhone: '+923001111111',
          pickupPin: '1111',
          deliveryOtp: '2222',
        ),
      );

      final nearbyOrderB = RideModel(
        id: 'ord_b',
        riderId: 's_b',
        pickup: const LocationPoint(latitude: 31.4220, longitude: 73.0820, address: 'Jinnah Colony'),
        dropoff: const LocationPoint(latitude: 31.4480, longitude: 73.1300, address: 'People Colony'),
        offeredFare: 220,
        suggestedFare: 220,
        distanceKm: 5.0,
        durationMin: 12,
        pin: '3333',
        createdAt: DateTime.now(),
        bookingType: 'cargo',
        cargoDetails: const CargoDetails(
          title: 'Shoebox B',
          weightKg: 4.0,
          sizePreset: ParcelSizePreset.shoebox,
          speedMode: DeliverySpeedMode.routeSaverBatch,
          recipientName: 'Rec B',
          recipientPhone: '+923002222222',
          pickupPin: '3333',
          deliveryOtp: '4444',
        ),
      );

      final farOrderC = nearbyOrderB.copyWith(
        id: 'ord_c',
        pickup: const LocationPoint(latitude: 31.5500, longitude: 73.2500, address: 'Far Town'),
      );

      expect(
        RideProvider.isOrderBatchMatchEligible(
          nearbyOrderB,
          activeOrder: orderA,
          driver: bikeDriver,
        ),
        isTrue,
      );
      expect(
        RideProvider.isOrderBatchMatchEligible(
          farOrderC,
          activeOrder: orderA,
          driver: bikeDriver,
        ),
        isFalse,
      );

      final waypoints = DriverActiveCargoBatch.buildOrderedWaypoints(
        [orderA, nearbyOrderB],
        startLat: 31.4180,
        startLng: 73.0785,
      );
      expect(waypoints.length, 4);
      final batch = DriverActiveCargoBatch(orders: [orderA, nearbyOrderB], waypoints: waypoints);
      expect(batch.totalWeightKg, 7.5);
      expect(batch.completeCurrentWaypoint('9999'), isNull);
      final afterFirst = batch.completeCurrentWaypoint(waypoints.first.pinOrOtp);
      expect(afterFirst, isNotNull);
      expect(afterFirst!.waypoints.first.completed, isTrue);

      final econ = PricingMLService.calculateBatchIncrementalEconomics(
        firstOrderFarePkr: 240,
        secondOrderFarePkr: 220,
        baseRouteDistanceKm: 6.5,
        detourDistanceKm: 1.2,
        vehicleType: VehicleType.bike,
      );
      expect(econ.combinedGrossPkr, 460);
      expect(econ.combinedNetProfitPkr, greaterThan(400));
    });

    test('PricingMLService.calculateCargoSuggestedFare applies -20% for Route Saver Batch', () {
      final express = PricingMLService.calculateCargoSuggestedFare(
        distanceKm: 7.4,
        durationMin: 18,
        weightKg: 3.0,
        speedMode: DeliverySpeedMode.directExpress,
      );
      final batch = PricingMLService.calculateCargoSuggestedFare(
        distanceKm: 7.4,
        durationMin: 18,
        weightKg: 3.0,
        speedMode: DeliverySpeedMode.routeSaverBatch,
      );
      expect(batch, lessThan(express));
    });

    test('AiChatProvider.parseCargoIntent extracts weight (capped at 25 kg), size preset, and batch mode', () {
      final batchIntent = AiChatProvider.parseCargoIntent(
        'Send a 4 kg flyer parcel batch to Superior College',
      );
      expect(batchIntent, isNotNull);
      expect(batchIntent!.weightKg, 4.0);
      expect(batchIntent.sizePreset, ParcelSizePreset.flyer);
      expect(batchIntent.speedMode, DeliverySpeedMode.routeSaverBatch);
      expect(batchIntent.destination, 'Superior College');

      final overLimit = AiChatProvider.parseCargoIntent(
        'Send 35 kg luggage to Clock Tower',
      );
      expect(overLimit, isNotNull);
      expect(overLimit!.weightKg, 25.0);
    });
  });

  group('CargoDetailsSheet Widget Tests', () {
    testWidgets('CargoDetailsSheet renders 25 kg cap, size presets, batch toggle, and submits CargoBookingResult', (tester) async {
      CargoBookingResult? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await CargoDetailsSheet.show(
                    ctx,
                    distanceKm: 7.4,
                    durationMin: 18,
                  );
                },
                child: const Text('Open Cargo Sheet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Cargo Sheet'));
      await tester.pumpAndSettle();

      expect(find.text('Swift Cargo (Up to 25 kg)'), findsOneWidget);
      expect(find.text('25 kg'), findsOneWidget);
      expect(find.text('Trunk / Rickshaw Box'), findsOneWidget);
      expect(find.text('Route Saver (-20%)'), findsOneWidget);

      await tester.tap(find.text('Route Saver (-20%)'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('15 kg'));
      await tester.pumpAndSettle();
      expect(find.text('Parcel Weight: 15.0 kg'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Recipient Name *'),
        'Usman Tariq',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Recipient Phone * (+92 3XX XXXXXXX)'),
        '+923007654321',
      );

      await tester.ensureVisible(find.text('Request Cargo Delivery'));
      await tester.tap(find.text('Request Cargo Delivery'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.cargoDetails.weightKg, 15.0);
      expect(result!.cargoDetails.speedMode, DeliverySpeedMode.directExpress);
      expect(result!.cargoDetails.acceptedContentDeclaration, isTrue);
      expect(result!.recommendedVehicleType, 'rikshaw');
    });

    test('2-parcel DriverActiveCargoBatch completes Pickup A -> Pickup B -> Drop-off A -> Drop-off B with separate PIN/OTPs', () {
      final orderA = RideModel(
        id: 'batch_a',
        riderId: 's_a',
        pickup: const LocationPoint(latitude: 31.4187, longitude: 73.0791, address: 'Pickup A'),
        dropoff: const LocationPoint(latitude: 31.4504, longitude: 73.1350, address: 'Dropoff A'),
        offeredFare: 240,
        suggestedFare: 240,
        distanceKm: 6.5,
        durationMin: 15,
        pin: '1111',
        createdAt: DateTime.now(),
        bookingType: 'cargo',
        cargoDetails: const CargoDetails(
          title: 'Parcel A',
          weightKg: 3.0,
          sizePreset: ParcelSizePreset.flyer,
          speedMode: DeliverySpeedMode.routeSaverBatch,
          recipientName: 'Rec A',
          recipientPhone: '+923001111111',
          pickupPin: '1111',
          deliveryOtp: '2222',
        ),
      );
      final orderB = RideModel(
        id: 'batch_b',
        riderId: 's_b',
        pickup: const LocationPoint(latitude: 31.4220, longitude: 73.0820, address: 'Pickup B'),
        dropoff: const LocationPoint(latitude: 31.4550, longitude: 73.1390, address: 'Dropoff B'),
        offeredFare: 220,
        suggestedFare: 220,
        distanceKm: 5.5,
        durationMin: 12,
        pin: '3333',
        createdAt: DateTime.now(),
        bookingType: 'cargo',
        cargoDetails: const CargoDetails(
          title: 'Parcel B',
          weightKg: 4.0,
          sizePreset: ParcelSizePreset.shoebox,
          speedMode: DeliverySpeedMode.routeSaverBatch,
          recipientName: 'Rec B',
          recipientPhone: '+923002222222',
          pickupPin: '3333',
          deliveryOtp: '4444',
        ),
      );

      final ordered = DriverActiveCargoBatch.buildOrderedWaypoints(
        [orderA, orderB],
        startLat: 31.4180,
        startLng: 73.0785,
      );
      expect(
        ordered.map((w) => w.address).toList(),
        equals(['Pickup A', 'Pickup B', 'Dropoff A', 'Dropoff B']),
      );

      var batch = DriverActiveCargoBatch(orders: [orderA, orderB], waypoints: ordered);
      for (final code in ['1111', '3333', '2222', '4444']) {
        expect(batch.completeCurrentWaypoint('0000'), isNull);
        final next = batch.completeCurrentWaypoint(code);
        expect(next, isNotNull);
        batch = next!;
      }
      expect(batch.nextPendingWaypoint, isNull);
      expect(batch.waypoints.every((w) => w.completed), isTrue);
    });

    testWidgets('DriverDashboardScreen renders Swift Cargo Settings and toggles 10kg/15kg rack cap', (tester) async {
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'cap_dash_1',
          phone: '+923001234567',
          fullName: 'Bike Captain',
          role: UserRole.driver,
          createdAt: DateTime.now(),
        ),
        initialRole: UserRole.driver,
      );
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'cap_dash_1').copyWith(
          vehicle: const VehicleInfo(
            make: 'Honda',
            model: 'CG 125',
            year: 2023,
            plate: 'FD-125',
            color: 'Black',
            type: 'bike',
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomChangeNotifierProvider<AuthProvider>(
              notifier: authProv,
              child: CustomChangeNotifierProvider<DriverProvider>(
                notifier: driverProv,
                child: const DriverDashboardScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();

      expect(find.text('Swift Cargo Settings'), findsOneWidget);
      expect(find.textContaining('Max 10 kg'), findsOneWidget);
      expect(find.text('Rear Delivery Rack Installed'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('delivery_rack_switch')));
      await tester.tap(find.byKey(const Key('delivery_rack_switch')));
      await tester.pumpAndSettle();

      expect(driverProv.driverProfile.hasDeliveryRack, isTrue);
      expect(driverProv.driverProfile.effectiveMaxCargoWeightKg, 15.0);
      expect(find.textContaining('Max 15 kg'), findsOneWidget);
    });
  });
}
