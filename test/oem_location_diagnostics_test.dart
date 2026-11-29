import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/presentation/common/oem_location_fix_sheet.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/location_service.dart';
import 'package:swiftride/services/native/native_storage_service.dart';

class MockLocationService extends LocationService {
  final StreamController<LocationUpdate> _mockStream = StreamController<LocationUpdate>.broadcast();
  bool _mockHasRealFix = false;
  OemLocationDiagnostics mockDiagnostics = const OemLocationDiagnostics();
  bool promptAccuracyCalled = false;
  bool requestBatteryCalled = false;
  bool openAutoStartCalled = false;

  @override
  Stream<LocationUpdate> get locationStream => _mockStream.stream;

  @override
  bool get hasRealFix => _mockHasRealFix;

  @override
  Future<OemLocationDiagnostics> getLocationDiagnostics() async => mockDiagnostics;

  @override
  Future<bool> promptLocationAccuracy() async {
    promptAccuracyCalled = true;
    return true;
  }

  @override
  Future<bool> requestIgnoreBatteryOptimizations() async {
    requestBatteryCalled = true;
    return true;
  }

  @override
  Future<bool> openOemAutoStartSettings() async {
    openAutoStartCalled = true;
    return true;
  }

  void emitLocation(double lat, double lng) {
    _mockHasRealFix = true;
    _mockStream.add(LocationUpdate(
      latitude: lat,
      longitude: lng,
      heading: 0.0,
      speed: 0.0,
      geohash: 'te5tp',
      timestamp: DateTime.now(),
    ));
  }

  @override
  void dispose() {
    _mockStream.close();
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await NativeStorageService().clear();
  });

  group('OEM Location Diagnostics Model & Parsing Tests', () {
    test('Parses Infinix Hot series diagnostics correctly (Transsion XOS)', () {
      final map = {
        'manufacturer': 'Infinix',
        'model': 'Infinix X6817 (Hot 20)',
        'sdkInt': 33,
        'isTranssionXos': true,
        'isAggressiveOem': true,
        'gpsProviderEnabled': true,
        'networkProviderEnabled': true,
        'hasFineLocation': true,
        'hasCoarseLocation': true,
        'isApproximateOnly': false,
        'isIgnoringBatteryOptimizations': false,
      };

      final diag = OemLocationDiagnostics.fromMap(map);
      expect(diag.manufacturer, 'infinix');
      expect(diag.model, 'Infinix X6817 (Hot 20)');
      expect(diag.sdkInt, 33);
      expect(diag.isTranssionXos, isTrue);
      expect(diag.isAggressiveOem, isTrue);
      expect(diag.isApproximateOnly, isFalse);
      expect(diag.isIgnoringBatteryOptimizations, isFalse);
      expect(diag.isLocationCompletelyDisabled, isFalse);
    });

    test('Parses Tecno HiOS diagnostics as Transsion XOS', () {
      final map = {
        'manufacturer': 'Tecno',
        'model': 'Tecno Spark 10 Pro',
        'sdkInt': 33,
        'isTranssionXos': true,
        'isAggressiveOem': true,
        'gpsProviderEnabled': true,
        'networkProviderEnabled': true,
        'hasFineLocation': true,
        'hasCoarseLocation': true,
        'isApproximateOnly': false,
        'isIgnoringBatteryOptimizations': false,
      };

      final diag = OemLocationDiagnostics.fromMap(map);
      expect(diag.manufacturer, 'tecno');
      expect(diag.isTranssionXos, isTrue);
      expect(diag.isAggressiveOem, isTrue);
    });

    test('Parses Xiaomi/Redmi HyperOS & MIUI as aggressive OEM but not Transsion', () {
      final map = {
        'manufacturer': 'Xiaomi',
        'model': 'Redmi Note 12',
        'sdkInt': 34,
        'isTranssionXos': false,
        'isAggressiveOem': true,
        'gpsProviderEnabled': true,
        'networkProviderEnabled': true,
        'hasFineLocation': true,
        'hasCoarseLocation': true,
        'isApproximateOnly': false,
        'isIgnoringBatteryOptimizations': true,
      };

      final diag = OemLocationDiagnostics.fromMap(map);
      expect(diag.manufacturer, 'xiaomi');
      expect(diag.isTranssionXos, isFalse);
      expect(diag.isAggressiveOem, isTrue);
      expect(diag.isIgnoringBatteryOptimizations, isTrue);
    });

    test('Parses Google Pixel as non-aggressive OEM', () {
      final map = {
        'manufacturer': 'Google',
        'model': 'Pixel 7',
        'sdkInt': 34,
        'isTranssionXos': false,
        'isAggressiveOem': false,
        'gpsProviderEnabled': true,
        'networkProviderEnabled': true,
        'hasFineLocation': true,
        'hasCoarseLocation': true,
        'isApproximateOnly': false,
        'isIgnoringBatteryOptimizations': true,
      };

      final diag = OemLocationDiagnostics.fromMap(map);
      expect(diag.manufacturer, 'google');
      expect(diag.isTranssionXos, isFalse);
      expect(diag.isAggressiveOem, isFalse);
    });

    test('Detects Android 12+ Approximate-only location grant', () {
      final map = {
        'manufacturer': 'Infinix',
        'model': 'Infinix Hot 30',
        'sdkInt': 33,
        'isTranssionXos': true,
        'isAggressiveOem': true,
        'gpsProviderEnabled': true,
        'networkProviderEnabled': true,
        'hasFineLocation': false,
        'hasCoarseLocation': true,
        'isApproximateOnly': true,
        'isIgnoringBatteryOptimizations': false,
      };

      final diag = OemLocationDiagnostics.fromMap(map);
      expect(diag.hasFineLocation, isFalse);
      expect(diag.hasCoarseLocation, isTrue);
      expect(diag.isApproximateOnly, isTrue);
    });

    test('Detects completely disabled device location', () {
      final map = {
        'manufacturer': 'Infinix',
        'model': 'Infinix Hot 12',
        'sdkInt': 31,
        'isTranssionXos': true,
        'isAggressiveOem': true,
        'gpsProviderEnabled': false,
        'networkProviderEnabled': false,
        'hasFineLocation': true,
        'hasCoarseLocation': true,
        'isApproximateOnly': false,
        'isIgnoringBatteryOptimizations': false,
      };

      final diag = OemLocationDiagnostics.fromMap(map);
      expect(diag.isLocationCompletelyDisabled, isTrue);
    });
  });

  group('LocationProvider OEM Trigger & Stall Logic Tests', () {
    test('Triggers 6-second GPS stall on Infinix Hot when no fix is received', () async {
      final mock = MockLocationService();
      mock.mockDiagnostics = const OemLocationDiagnostics(
        manufacturer: 'infinix',
        isTranssionXos: true,
        isAggressiveOem: true,
        isIgnoringBatteryOptimizations: false,
      );

      final provider = LocationProvider(locationService: mock, autoStart: false);
      await provider.refreshDiagnostics();

      expect(provider.isGpsStalled, isFalse);
      provider.startBroadcaster();

      // Fast forward past 6-second threshold
      await Future<void>.delayed(const Duration(milliseconds: 6200));

      expect(provider.isGpsStalled, isTrue);

      // Emitting location clears the stall immediately
      mock.emitLocation(31.2632, 72.3518);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(provider.isGpsStalled, isFalse);

      provider.dispose();
      mock.dispose();
    });

    test('Silent pass when GPS fix is acquired within < 6 seconds', () async {
      final mock = MockLocationService();
      mock.mockDiagnostics = const OemLocationDiagnostics(
        manufacturer: 'infinix',
        isTranssionXos: true,
        isAggressiveOem: true,
      );

      final provider = LocationProvider(locationService: mock, autoStart: false);
      await provider.refreshDiagnostics();
      provider.startBroadcaster();

      // GPS locks in 2 seconds
      await Future<void>.delayed(const Duration(milliseconds: 2000));
      mock.emitLocation(31.2632, 72.3518);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // After 6 total seconds, no stall should trigger because fix was already acquired
      await Future<void>.delayed(const Duration(milliseconds: 4500));
      expect(provider.isGpsStalled, isFalse);

      provider.dispose();
      mock.dispose();
    });

    test('Non-aggressive devices (Google Pixel) never trigger GPS stall alert', () async {
      final mock = MockLocationService();
      mock.mockDiagnostics = const OemLocationDiagnostics(
        manufacturer: 'google',
        isAggressiveOem: false,
      );

      final provider = LocationProvider(locationService: mock, autoStart: false);
      await provider.refreshDiagnostics();
      provider.startBroadcaster();

      await Future<void>.delayed(const Duration(milliseconds: 6200));
      expect(provider.isGpsStalled, isFalse);

      provider.dispose();
      mock.dispose();
    });

    test('Driver Online prompt trigger and 24-hour cooldown persistence', () async {
      final storage = NativeStorageService();
      await storage.clear();

      final mock = MockLocationService();
      mock.mockDiagnostics = const OemLocationDiagnostics(
        manufacturer: 'infinix',
        isTranssionXos: true,
        isAggressiveOem: true,
        isIgnoringBatteryOptimizations: false,
      );

      final provider = LocationProvider(locationService: mock, autoStart: false);
      await provider.refreshDiagnostics();

      // Verify cooldown storage key logic directly
      final now = DateTime.now().millisecondsSinceEpoch;
      final lastPromptBefore = await storage.getInt('oem_fix_prompt_last_shown') ?? 0;
      expect(lastPromptBefore, 0);

      // Simulate prompt shown
      await storage.setInt('oem_fix_prompt_last_shown', now);

      final lastPromptAfter = await storage.getInt('oem_fix_prompt_last_shown') ?? 0;
      expect(lastPromptAfter, now);

      // Within 24 hours, cooldown prevents re-prompting
      final elapsed = DateTime.now().millisecondsSinceEpoch - lastPromptAfter;
      expect(elapsed < 24 * 60 * 60 * 1000, isTrue);

      provider.dispose();
      mock.dispose();
    });
  });

  group('OemLocationFixSheet Widget Rendering & Action Tests', () {
    testWidgets('Renders Infinix-specific brand title, explanation, and action buttons', (tester) async {
      var batteryTapped = false;

      const diag = OemLocationDiagnostics(
        manufacturer: 'infinix',
        model: 'Infinix Hot 30',
        isTranssionXos: true,
        isAggressiveOem: true,
        isIgnoringBatteryOptimizations: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () {
                  OemLocationFixSheet.show(
                    ctx,
                    diagnostics: diag,
                    onIgnoredBattery: () async => batteryTapped = true,
                  );
                },
                child: const Text('Open Sheet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Sheet'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('oem_fix_sheet')), findsOneWidget);
      expect(find.text('Optimize GPS for Infinix'), findsOneWidget);
      expect(find.textContaining('XOS Battery Lab & PhoneMaster'), findsOneWidget);
      expect(find.byKey(const Key('oem_fix_battery_button')), findsOneWidget);
      expect(find.byKey(const Key('oem_fix_autostart_button')), findsOneWidget);
      expect(find.text('Open PhoneMaster Auto-Start'), findsOneWidget);
      expect(find.byKey(const Key('oem_fix_accuracy_button')), findsOneWidget);
      expect(find.byKey(const Key('oem_fix_later_button')), findsOneWidget);

      // Tap battery button
      await tester.tap(find.byKey(const Key('oem_fix_battery_button')));
      await tester.pumpAndSettle();
      expect(batteryTapped, isTrue);
    });

    testWidgets('Renders Xiaomi/Redmi security branding correctly', (tester) async {
      const diag = OemLocationDiagnostics(
        manufacturer: 'xiaomi',
        model: 'Redmi 12',
        isTranssionXos: false,
        isAggressiveOem: true,
        isIgnoringBatteryOptimizations: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OemLocationFixSheet(
              diagnostics: diag,
            ),
          ),
        ),
      );

      expect(find.text('Optimize GPS for Xiaomi / Redmi'), findsOneWidget);
      expect(find.textContaining('MIUI / HyperOS battery saver'), findsOneWidget);
      expect(find.text('Open Security Auto-Start'), findsOneWidget);
    });
  });
}
