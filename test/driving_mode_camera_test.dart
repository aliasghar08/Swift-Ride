import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/services/runtime_device_profiler.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('survival tier keeps minimum 30+ degree tilt for Driving Mode', () {
    final cfg = NativeMapController.navigationCameraConfig(
      DevicePerformanceTier.survival,
    );
    expect(cfg.tilt, greaterThanOrEqualTo(30.0));
  });

  test('computeLookAheadBearing aligns stationary driver along route polyline', () {
    const origin = LatLng(31.2785, 72.3317);
    // Eastward route segment (~110m ahead)
    const polyline = [
      LatLng(31.2785, 72.3317),
      LatLng(31.2785, 72.3329),
    ];

    final bearing = NativeMapController.computeLookAheadBearing(
      origin,
      polyline,
    );
    expect(bearing, isNotNull);
    expect(bearing!, closeTo(90.0, 2.0));
  });

  test('followNavigation bypasses deadband on force=true and forwards top/bottom padding', () async {
    const viewId = 991;
    const channel = MethodChannel('com.swiftride.app/native_map_view_$viewId');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final controller = NativeMapController(viewId);
    controller.markMapReady();

    final first = await controller.followNavigation(
      target: const LatLng(31.2785, 72.3317),
      bearing: 90.0,
      zoom: 17.5,
      tilt: 48.0,
      topPadding: 130.0,
      bottomPadding: 120.0,
      force: true,
    );
    expect(first, isTrue);

    // Same pose with force=false is suppressed by deadband
    final suppressed = await controller.followNavigation(
      target: const LatLng(31.2785, 72.3317),
      bearing: 90.0,
      zoom: 17.5,
      tilt: 48.0,
      topPadding: 130.0,
      bottomPadding: 120.0,
      force: false,
    );
    expect(suppressed, isFalse);

    // Same pose with force=true executes immediately
    final forced = await controller.followNavigation(
      target: const LatLng(31.2785, 72.3317),
      bearing: 90.0,
      zoom: 17.5,
      tilt: 48.0,
      topPadding: 130.0,
      bottomPadding: 120.0,
      force: true,
    );
    expect(forced, isTrue);
    expect(calls.length, 2);

    final args = Map<String, dynamic>.from(calls.last.arguments as Map);
    expect(args['tilt'], 48.0);
    expect(args['bearing'], 90.0);
    expect(args['paddingTop'], 130);
    expect(args['paddingBottom'], 120);
  });

  test('computeDrivingTopPadding places vehicle in lower third and clamps landscape', () {
    final portraitTop = NativeMapController.computeDrivingTopPadding(
      screenHeight: 800.0,
      bottomPadding: 120.0,
    );
    // y_target = (800 + top - 120) / 2 -> ~496dp (~62% down)
    expect(portraitTop, closeTo(312.0, 1.0));

    final landscapeTop = NativeMapController.computeDrivingTopPadding(
      screenHeight: 375.0,
      bottomPadding: 120.0,
    );
    expect(landscapeTop, 0.0);
  });
}
