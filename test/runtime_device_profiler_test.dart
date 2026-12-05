import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/core/services/runtime_device_profiler.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/common/glass_container.dart';
import 'package:swiftride/presentation/common/staggered_animation.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    RuntimeDeviceProfiler.instance.resetForTesting();
  });

  group('RuntimeDeviceProfiler Tier & Feature Flag Tests', () {
    test('Selects ultra tier on >4.5 GB RAM, 8 cores, cool, normal power', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final profiler = RuntimeDeviceProfiler.instance;
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3500000000,
          isLowRamDevice: false,
          cpuCores: 8,
          isPowerSaveMode: false,
          thermalStatus: 0,
        ),
      );

      expect(profiler.tier, DevicePerformanceTier.ultra);
      expect(profiler.enableBackdropBlur, isTrue);
      expect(profiler.blurSigma, 14.0);
      expect(profiler.enableContinuousAnimations, isTrue);
      expect(profiler.enable3dMapBuildings, isTrue);
      expect(profiler.maxPolylinePoints, 400);
      expect(profiler.tfliteThreads, 2);
      expect(profiler.imageCacheMaxBytes, 60 << 20);
      expect(profiler.firestoreCacheMaxBytes, 40 << 20);
      debugDefaultTargetPlatformOverride = null;
    });

    test('Selects balanced tier on 4 GB RAM or <=4 CPU cores or moderate thermal',
        () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final profiler = RuntimeDeviceProfiler.instance;
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 4000000000,
          availRamBytes: 1500000000,
          cpuCores: 8,
        ),
      );

      expect(profiler.tier, DevicePerformanceTier.balanced);
      expect(profiler.enableBackdropBlur, isTrue);
      expect(profiler.blurSigma, 6.0);
      expect(profiler.enableContinuousAnimations, isTrue);
      expect(profiler.enable3dMapBuildings, isFalse);
      expect(profiler.maxPolylinePoints, 200);
      expect(profiler.tfliteThreads, 1);
      expect(profiler.imageCacheMaxBytes, 35 << 20);

      // Moderate thermal (2) on flagship also selects balanced
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3000000000,
          cpuCores: 8,
          thermalStatus: 2,
        ),
      );
      expect(profiler.tier, DevicePerformanceTier.balanced);
      debugDefaultTargetPlatformOverride = null;
    });

    test('Forces survival tier on <= 3 GB RAM, Battery Saver, or severe thermal',
        () {
      final profiler = RuntimeDeviceProfiler.instance;

      // <= 3 GB RAM
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 3000000000,
          availRamBytes: 1000000000,
          cpuCores: 8,
        ),
      );
      expect(profiler.tier, DevicePerformanceTier.survival);
      expect(profiler.enableBackdropBlur, isFalse);
      expect(profiler.enableContinuousAnimations, isFalse);
      expect(profiler.enable3dMapBuildings, isFalse);
      expect(profiler.maxPolylinePoints, 100);
      expect(profiler.tfliteThreads, 1);
      expect(profiler.imageCacheMaxBytes, 15 << 20);
      expect(profiler.firestoreCacheSizeBytes, 15 << 20);

      // Battery Saver on flagship
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3000000000,
          isPowerSaveMode: true,
        ),
      );
      expect(profiler.tier, DevicePerformanceTier.survival);

      // Severe thermal (3+) on flagship
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3000000000,
          thermalStatus: 3,
        ),
      );
      expect(profiler.tier, DevicePerformanceTier.survival);
    });

    test('Downgrades to survival when rolling frame time exceeds 32ms', () {
      final profiler = RuntimeDeviceProfiler.instance;
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3000000000,
          cpuCores: 8,
        ),
      );
      expect(profiler.tier, DevicePerformanceTier.ultra);

      profiler.recordFrameTimingsForTesting(List.filled(30, 40.0));
      expect(profiler.isFrameJankDetected, isTrue);
      expect(profiler.tier, DevicePerformanceTier.survival);
    });

    test('didHaveMemoryPressure evicts ImageCache and drops to survival', () {
      final profiler = RuntimeDeviceProfiler.instance;
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3000000000,
          cpuCores: 8,
        ),
      );
      expect(profiler.tier, DevicePerformanceTier.ultra);

      profiler.didHaveMemoryPressure();
      expect(profiler.hasMemoryPressure, isTrue);
      expect(profiler.tier, DevicePerformanceTier.survival);
      expect(
        PaintingBinding.instance.imageCache.maximumSizeBytes,
        15 << 20,
      );
    });
  });

  group('Polyline Decimation & Dynamic UI Adaptation Tests', () {
    test('PolylineSimplifier.decimate respects tier maxPolylinePoints', () {
      final raw = List<LatLng>.generate(
        500,
        (i) => LatLng(31.2 + i * 0.001, 72.3 + (i % 5) * 0.0004),
      );

      final ultra = PolylineSimplifier.decimate(raw, 400);
      final balanced = PolylineSimplifier.decimate(raw, 200);
      final survival = PolylineSimplifier.decimate(raw, 100);

      expect(ultra.length, lessThanOrEqualTo(400));
      expect(balanced.length, lessThanOrEqualTo(200));
      expect(survival.length, lessThanOrEqualTo(100));
      expect(survival.first, raw.first);
      expect(survival.last, raw.last);
    });

    testWidgets(
        'GlassContainer & PulsingGlowWidget toggle BackdropFilter and animation dynamically',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final profiler = RuntimeDeviceProfiler.instance;
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3000000000,
          cpuCores: 8,
        ),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                GlassContainer(
                  blur: 16,
                  child: Text('Glass Card'),
                ),
                PulsingGlowWidget(
                  glowColor: Colors.blue,
                  child: Text('Glow Badge'),
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.byType(BackdropFilter), findsOneWidget);

      // Trigger survival tier via Battery Saver
      profiler.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 8000000000,
          availRamBytes: 3000000000,
          isPowerSaveMode: true,
        ),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('Glass Card'), findsOneWidget);
      expect(find.text('Glow Badge'), findsOneWidget);

      debugDefaultTargetPlatformOverride = null;
    });

    test('PricingMLService falls back deterministically when TFLite fails',
        () async {
      final ml = PricingMLService();
      ml.resetSessionForTesting();

      final econ = await ml.predictTripEconomics(
        distanceKm: 6.5,
        durationMin: 15,
        vehicleType: VehicleType.car,
        bookedSeats: 1,
        fuelPrice: 280.0,
      );

      expect(ml.isModelDisabledForSession, isTrue);
      expect(econ.totalFare, greaterThan(0));
      expect(econ.fuelCost, greaterThan(0));
      expect(econ.driverNetProfit.isFinite, isTrue);
    });
  });
}
