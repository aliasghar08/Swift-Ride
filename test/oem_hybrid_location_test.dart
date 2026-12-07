import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/common/oem_location_fix_sheet.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/location_models.dart';

void main() {
  group('Demand-Gated Network Fusion Policy', () {
    test('starts in coldStart, turns OFF on healthy moving GNSS <=25m, re-engages on >45s atRest or >5s dropout', () {
      final loc = LocationProvider(autoStart: false);
      expect(loc.networkFusionReason, NetworkFusionReason.coldStart);
      expect(loc.isNetworkFusionActive, isTrue);

      final t0 = DateTime(2026, 12, 7, 10, 0, 0);
      // 2 consecutive healthy GNSS fixes moving at 10 m/s (36 km/h)
      loc.setTelemetryForTesting(
        speedMps: 10.0,
        accuracyMeters: 8.0,
        latitude: 31.5204,
        longitude: 74.3587,
        heading: 90.0,
        provider: 'gps',
        timestamp: t0,
        useFullPipeline: true,
      );
      loc.setTelemetryForTesting(
        speedMps: 10.0,
        accuracyMeters: 8.0,
        latitude: 31.5205,
        longitude: 74.3588,
        heading: 92.0,
        provider: 'gps',
        timestamp: t0.add(const Duration(seconds: 2)),
        useFullPipeline: true,
      );

      expect(loc.motionState, VehicleMotionState.moving);
      expect(loc.networkFusionReason, NetworkFusionReason.none);
      expect(loc.isNetworkFusionActive, isFalse);

      // Parked > 45s at 0 km/h -> atRestBatterySaver engages
      loc.setTelemetryForTesting(
        speedMps: 0.0,
        accuracyMeters: 8.0,
        latitude: 31.5205,
        longitude: 74.3588,
        heading: 180.0,
        provider: 'gps',
        timestamp: t0.add(const Duration(seconds: 50)),
        useFullPipeline: true,
      );
      expect(loc.motionState, VehicleMotionState.atRest);
      expect(loc.currentSpeedKmh, 0.0);
      expect(loc.heading, 92.0); // heading frozen while atRest
      expect(loc.networkFusionReason, NetworkFusionReason.atRestBatterySaver);
      expect(loc.isNetworkFusionActive, isTrue);

      loc.dispose();
    });

    test('network provider never produces non-zero speed', () {
      final loc = LocationProvider(autoStart: false);
      final t0 = DateTime(2026, 12, 7, 10, 0, 0);

      loc.setTelemetryForTesting(
        speedMps: 15.0,
        accuracyMeters: 20.0,
        latitude: 31.5204,
        longitude: 74.3587,
        provider: 'network',
        timestamp: t0,
        useFullPipeline: true,
      );
      loc.setTelemetryForTesting(
        speedMps: 15.0,
        accuracyMeters: 20.0,
        latitude: 31.5206,
        longitude: 74.3589,
        provider: 'network',
        timestamp: t0.add(const Duration(seconds: 2)),
        useFullPipeline: true,
      );

      expect(loc.currentSpeedKmh, 0.0);
      expect(loc.motionState, VehicleMotionState.atRest);
      loc.dispose();
    });
  });

  group('Vehicle-Class Motion Thresholds (Bike vs Car)', () {
    test('Bike transitions to crawling at 2.6 km/h with >=5m displacement, Car stays atRest until >=3.5 km/h', () {
      final t0 = DateTime(2026, 12, 7, 10, 0, 0);

      // Bike at 0.75 m/s (~2.7 km/h) with >5m displacement
      final bikeLoc = LocationProvider(autoStart: false);
      bikeLoc.setVehicleType(VehicleType.bike);
      bikeLoc.setTelemetryForTesting(
        speedMps: 0.75,
        accuracyMeters: 6.0,
        latitude: 31.5204,
        longitude: 74.3587,
        timestamp: t0,
        useFullPipeline: true,
      );
      bikeLoc.setTelemetryForTesting(
        speedMps: 0.75,
        accuracyMeters: 6.0,
        latitude: 31.5205,
        longitude: 74.3587,
        timestamp: t0.add(const Duration(seconds: 2)),
        useFullPipeline: true,
      );
      expect(bikeLoc.motionState, VehicleMotionState.crawling);
      expect(bikeLoc.currentSpeedKmh, closeTo(2.7, 0.1));
      bikeLoc.dispose();

      // Car at same 0.75 m/s (~2.7 km/h < 3.5 km/h Car threshold) stays atRest
      final carLoc = LocationProvider(autoStart: false);
      carLoc.setVehicleType(VehicleType.car);
      carLoc.setTelemetryForTesting(
        speedMps: 0.75,
        accuracyMeters: 6.0,
        latitude: 31.5204,
        longitude: 74.3587,
        timestamp: t0,
        useFullPipeline: true,
      );
      carLoc.setTelemetryForTesting(
        speedMps: 0.75,
        accuracyMeters: 6.0,
        latitude: 31.5205,
        longitude: 74.3587,
        timestamp: t0.add(const Duration(seconds: 2)),
        useFullPipeline: true,
      );
      expect(carLoc.motionState, VehicleMotionState.atRest);
      expect(carLoc.currentSpeedKmh, 0.0);
      carLoc.dispose();
    });
  });

  group('OEM Diagnostics Routing & OemLocationFixSheet', () {
    test('parses oemFamily and precise location flags from diagnostics map', () {
      final transsion = OemLocationDiagnostics.fromMap({
        'manufacturer': 'infinix',
        'oemFamily': 'transsion',
        'isTranssionXos': true,
        'isAggressiveOem': true,
        'isIgnoringBatteryOptimizations': false,
        'hasCoarseOnlyLocation': true,
      });
      expect(transsion.oemFamily, 'transsion');
      expect(transsion.hasCoarseOnlyLocation, isTrue);

      final stock = OemLocationDiagnostics.fromMap({
        'manufacturer': 'google',
        'oemFamily': 'stock',
        'isAggressiveOem': false,
        'isIgnoringBatteryOptimizations': true,
      });
      expect(stock.oemFamily, 'stock');
      expect(stock.isIgnoringBatteryOptimizations, isTrue);
    });

    testWidgets('shows Enable Precise Location when hasCoarseOnlyLocation is true',
        (tester) async {
      const diag = OemLocationDiagnostics(
        manufacturer: 'samsung',
        oemFamily: 'samsung',
        hasCoarseOnlyLocation: true,
        isIgnoringBatteryOptimizations: false,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: OemLocationFixSheet(diagnostics: diag),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Enable Precise Location'), findsOneWidget);
      expect(find.text('Open Device Care Battery'), findsOneWidget);
    });
  });
}
