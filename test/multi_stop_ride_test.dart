import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/view_models/rider_view_model.dart';
import 'package:swiftride/services/map_service.dart';
import 'package:swiftride/services/native/native_audio_service.dart';
import 'package:swiftride/services/native/native_device_service.dart';
import 'package:swiftride/services/native/native_launcher_service.dart';
import 'package:swiftride/services/native/native_notification_service.dart';
import 'package:swiftride/services/native/native_safety_service.dart';
import 'package:swiftride/services/native_map_service.dart';
import 'package:swiftride/services/safety_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RideStop & RideModel multi-stop serialization', () {
    test('round-trips stops and currentStopIndex via toMap/fromMap', () {
      const pickup = LocationPoint(latitude: 31.2785, longitude: 72.3317, address: 'Jhang Sadar');
      const stop1 = LocationPoint(latitude: 31.2810, longitude: 72.3340, address: 'DHQ Hospital');
      const stop2 = LocationPoint(latitude: 31.2850, longitude: 72.3380, address: 'City Chowk');
      const dropoff = LocationPoint(latitude: 31.2900, longitude: 72.3420, address: 'Gojra Road');

      final ride = RideModel(
        id: 'ride_ms_1',
        riderId: 'rider_1',
        pickup: pickup,
        dropoff: dropoff,
        offeredFare: 450,
        suggestedFare: 450,
        distanceKm: 6.2,
        durationMin: 18,
        pin: '4321',
        createdAt: DateTime(2026, 12, 8, 12, 0),
        stops: const [
          RideStop(stopIndex: 0, location: stop1, status: 'completed', waitDurationSec: 95),
          RideStop(stopIndex: 1, location: stop2, status: 'pending'),
        ],
        currentStopIndex: 1,
      );

      final parsed = RideModel.fromMap(ride.toMap(), docId: ride.id);
      expect(parsed.hasStops, isTrue);
      expect(parsed.stops.length, 2);
      expect(parsed.currentStopIndex, 1);
      expect(parsed.hasPendingStops, isTrue);
      expect(parsed.activeStop?.location.address, 'City Chowk');
      expect(parsed.stops.first.isCompleted, isTrue);
      expect(parsed.stops.first.waitDurationSec, 95);
      expect(parsed.upcomingStops.length, 1);
    });
  });

  group('PricingMLService multi-stop economics', () {
    test('adds stop handling + wait allowance while preserving 2% platform fee', () {
      final ml = PricingMLService();
      final direct = ml.calculateDeterministicEconomics(
        distanceKm: 6.0,
        durationMin: 15,
        vehicleType: VehicleType.car,
        bookedSeats: 4,
        fuelPrice: 285.0,
      );
      final multiStop = ml.calculateDeterministicEconomics(
        distanceKm: 6.0,
        durationMin: 15,
        vehicleType: VehicleType.car,
        bookedSeats: 4,
        fuelPrice: 285.0,
        stopCount: 2,
        extraWaitMin: 4,
      );

      expect(multiStop.totalFare, greaterThan(direct.totalFare));
      expect(multiStop.platformFeeRate, closeTo(0.02, 0.0001));
      expect(
        multiStop.serviceCharges,
        closeTo(((multiStop.totalFare * 0.02) * 10).round() / 10.0, 0.01),
      );
    });
  });

  group('RiderViewModel multi-stop builder', () {
    RiderViewModel makeVm() {
      return RiderViewModel(
        deviceService: NativeDeviceService(),
        safetyService: NativeSafetyService(),
        notificationService: NativeNotificationService(),
        audioService: NativeAudioService(),
        launcherService: NativeLauncherService(),
      );
    }

    test('caps transit stops at 3 and auto-switches Shared Car to Private (4 seats)', () async {
      final vm = makeVm();
      vm.selectVehicleType(VehicleType.car);
      vm.setBookedSeats(1);
      expect(vm.bookedSeats, 1);

      const s1 = LocationPoint(latitude: 31.280, longitude: 72.332, address: 'Stop 1');
      const s2 = LocationPoint(latitude: 31.282, longitude: 72.334, address: 'Stop 2');
      const s3 = LocationPoint(latitude: 31.284, longitude: 72.336, address: 'Stop 3');
      const s4 = LocationPoint(latitude: 31.286, longitude: 72.338, address: 'Stop 4');

      expect(await vm.addTransitStop(s1), isTrue);
      expect(vm.bookedSeats, 4); // Auto-switched Shared -> Private Car
      expect(vm.autoPrivateNotice, isNotNull);

      expect(await vm.addTransitStop(s2), isTrue);
      expect(await vm.addTransitStop(s3), isTrue);
      expect(vm.canAddTransitStop, isFalse);
      expect(await vm.addTransitStop(s4), isFalse);
      expect(vm.transitStops.length, 3);

      await vm.reorderTransitStops(2, 0);
      expect(vm.transitStops.first.address, 'Stop 3');

      await vm.removeTransitStop(0);
      expect(vm.transitStops.length, 2);

      await vm.clearTransitStops();
      expect(vm.transitStops, isEmpty);
      vm.dispose();
    });
  });

  group('MapService & SafetyService multi-stop helpers', () {
    test('fetchRoute builds multi-leg fallback route when offline', () async {
      final mapService = MapService();
      final plan = await mapService.fetchRoute(
        const LatLng(31.2785, 72.3317),
        const LatLng(31.2900, 72.3420),
        waypoints: const [
          LatLng(31.2810, 72.3340),
          LatLng(31.2850, 72.3380),
        ],
      );
      expect(plan, isNotNull);
      expect(plan!.routes, isNotEmpty);
      expect(plan.routes.first.polylinePoints.length, greaterThanOrEqualTo(4));
    });

    test('SafetyService exempts planned pending stops within 150m', () {
      final safety = SafetyService();
      const stops = [
        RideStop(
          stopIndex: 0,
          location: LocationPoint(latitude: 31.2810, longitude: 72.3340, address: 'Stop 1'),
          status: 'pending',
        ),
        RideStop(
          stopIndex: 1,
          location: LocationPoint(latitude: 31.2850, longitude: 72.3380, address: 'Stop 2'),
          status: 'completed',
        ),
      ];

      expect(
        safety.isAtPlannedStop(latitude: 31.2811, longitude: 72.3341, stops: stops),
        isTrue,
      );
      // Completed stop should not exempt
      expect(
        safety.isAtPlannedStop(latitude: 31.2850, longitude: 72.3380, stops: stops),
        isFalse,
      );
    });
  });
}
