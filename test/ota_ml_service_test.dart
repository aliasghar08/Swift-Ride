import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';

void main() {
  tearDown(() {
    PricingMLService().clearCacheForTesting();
  });

  group('Cloud Neural Pricing + Deterministic Fallback Tests', () {
    test('PricingMLService default version and deterministic physics', () {
      final service = PricingMLService();
      expect(service.activeModelVersion, 'cloud_v1');

      final econ = service.calculateDeterministicEconomics(
        distanceKm: 10.0,
        durationMin: 20,
        vehicleType: VehicleType.car,
        bookedSeats: 1,
        fuelPrice: 285.0,
        carModel: 'Suzuki Alto',
        roadCondition: 1,
        acEnabled: true,
      );

      expect(econ.isAiPredicted, isFalse);
      expect(econ.totalFare, greaterThanOrEqualTo((econ.fuelCost + econ.maintenanceCost) * 1.18));
    });

    test('Parses Gen 2 Cloud callable response, enforces 1.18x floor, and caches for 2 minutes',
        () async {
      final service = PricingMLService();
      int callCount = 0;
      service.cloudCallerForTesting = (payload) async {
        callCount++;
        return {
          'predictedFuelLiters': 0.65,
          'predictedMaintenancePkr': 35.0,
          'fuelPrice': 285.0,
          'predictedFarePkr': 485.0,
          'modelVersion': 'ota_v20261205',
          'isAiPredicted': true,
        };
      };

      final first = await service.predictTripEconomics(
        distanceKm: 10.0,
        durationMin: 20,
        vehicleType: VehicleType.car,
        bookedSeats: 1,
        fuelPrice: 285.0,
      );

      final second = await service.predictTripEconomics(
        distanceKm: 10.0,
        durationMin: 20,
        vehicleType: VehicleType.car,
        bookedSeats: 1,
        fuelPrice: 285.0,
      );

      expect(callCount, 1);
      expect(first.isAiPredicted, isTrue);
      expect(first.totalFare, 485.0);
      expect(second.totalFare, 485.0);
      expect(service.activeModelVersion, 'ota_v20261205');
      expect(
        first.totalFare,
        greaterThanOrEqualTo((first.fuelCost + first.maintenanceCost) * 1.18),
      );
    });

    test('Falls back automatically to deterministic Dart economics on timeout or error',
        () async {
      final service = PricingMLService();
      service.cloudCallerForTesting = (_) async {
        throw TimeoutException('3s timeout');
      };

      final economics = await service.predictTripEconomics(
        distanceKm: 10.0,
        durationMin: 20,
        vehicleType: VehicleType.car,
        bookedSeats: 1,
        fuelPrice: 285.0,
        carModel: 'Suzuki Alto',
        roadCondition: 1,
        acEnabled: true,
      );

      expect(economics.isAiPredicted, isFalse);
      expect(economics.fuelConsumedLiters, greaterThan(0.2));
      expect(economics.totalFare, greaterThan(150.0));
      expect(
        economics.totalFare,
        greaterThanOrEqualTo((economics.fuelCost + economics.maintenanceCost) * 1.18),
      );
    });
  });
}
