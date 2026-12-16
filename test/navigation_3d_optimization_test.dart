import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/services/runtime_device_profiler.dart';
import 'package:swiftride/core/utils/navigation_math.dart';
import 'package:swiftride/services/native/native_audio_service.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Camera Conflation & Deadband', () {
    test('followNavigation suppresses <3.0m and <4.0deg deltas and conflates bursts', () async {
      final calls = <Map<dynamic, dynamic>>[];
      const channel = MethodChannel('com.swiftride.app/native_map_view_99');
      Completer<void>? inFlightGate;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'animateCamera') {
          calls.add(Map<dynamic, dynamic>.from(call.arguments as Map));
          if (inFlightGate != null && !inFlightGate.isCompleted) {
            await inFlightGate.future;
          }
          return true;
        }
        return true;
      });

      final controller = NativeMapController(99);

      // 1. Initial call goes through
      final ok1 = await controller.followNavigation(
        target: const LatLng(31.5204, 74.3587),
        bearing: 90.0,
        tilt: 48.0,
      );
      expect(ok1, isTrue);
      expect(calls.length, 1);

      // 2. Tiny movement (< 3m) and tiny bearing change (< 4 deg) -> suppressed
      final okTiny = await controller.followNavigation(
        target: const LatLng(31.520405, 74.358705), // ~0.7 m
        bearing: 92.0, // 2 deg
        tilt: 48.0,
      );
      expect(okTiny, isFalse);
      expect(calls.length, 1);

      // 3. Burst while in-flight: intermediate pose is superseded, latest executes
      inFlightGate = Completer<void>();
      final fA = controller.followNavigation(
        target: const LatLng(31.5210, 74.3590),
        bearing: 120.0,
        tilt: 48.0,
      );
      final fB = controller.followNavigation(
        target: const LatLng(31.5220, 74.3600),
        bearing: 150.0,
        tilt: 48.0,
      );
      final fC = controller.followNavigation(
        target: const LatLng(31.5230, 74.3610),
        bearing: 180.0,
        tilt: 48.0,
      );

      inFlightGate.complete();
      final results = await Future.wait([fA, fB, fC]);
      expect(results[0], isTrue);
      expect(results[1], isFalse); // superseded by fC
      expect(results[2], isTrue);
      expect(calls.length, 3);
      expect(calls.last['bearing'], 180.0);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });

  group('Adaptive 3D Tier Configuration', () {
    test('scales tilt, buildings, gestures, and polyline budget across device tiers', () {
      final ultra = NativeMapController.navigationCameraConfig(DevicePerformanceTier.ultra);
      expect(ultra.tilt, 48.0);
      expect(ultra.buildingsEnabled, isTrue);
      expect(ultra.tiltGesturesEnabled, isTrue);
      expect(ultra.maxPolylinePoints, 400);

      final balanced = NativeMapController.navigationCameraConfig(DevicePerformanceTier.balanced);
      expect(balanced.tilt, 35.0);
      expect(balanced.buildingsEnabled, isFalse);
      expect(balanced.tiltGesturesEnabled, isTrue);
      expect(balanced.maxPolylinePoints, 200);

      final survival = NativeMapController.navigationCameraConfig(DevicePerformanceTier.survival);
      expect(survival.tilt, 0.0);
      expect(survival.buildingsEnabled, isFalse);
      expect(survival.indoorEnabled, isFalse);
      expect(survival.tiltGesturesEnabled, isFalse);
      expect(survival.rotateGesturesEnabled, isFalse);
      expect(survival.maxPolylinePoints, 100);
    });
  });

  group('Road-Snap, Bearing Smoothing & Monotonic Step Cursor', () {
    test('snapToRoutePolyline snaps within 22m and leaves >45m un-snapped', () {
      const polyline = [
        LatLng(31.5000, 74.3000),
        LatLng(31.5100, 74.3000),
      ];

      // ~10m east of centerline -> snaps onto longitude 74.3000
      const nearFix = LatLng(31.5050, 74.3001);
      final snapped = snapToRoutePolyline(nearFix, polyline, maxSnapMeters: 22.0);
      expect(snapped.longitude, closeTo(74.3000, 1e-6));
      expect(snapped.latitude, closeTo(31.5050, 1e-4));

      // ~95m east of centerline -> left un-snapped for off-route detection
      const farFix = LatLng(31.5050, 74.3010);
      final unsnapped = snapToRoutePolyline(farFix, polyline, maxSnapMeters: 22.0);
      expect(unsnapped.longitude, farFix.longitude);
    });

    test('smoothBearing freezes when stationary and interpolates shortest 360 arc', () {
      expect(smoothBearing(120.0, 270.0, 2.5, 8.0), 120.0);
      expect(smoothBearing(120.0, 270.0, 20.0, 40.0), 120.0);

      // Shortest arc from 350 -> 10 is +20 deg; 350 + 0.35 * 20 = 357
      final smoothed = smoothBearing(350.0, 10.0, 30.0, 5.0);
      expect(smoothed, closeTo(357.0, 0.01));
    });

    test('MonotonicStepCursor advances forward O(1) without regressing', () {
      final cursor = MonotonicStepCursor();
      const steps = [
        LatLng(31.5000, 74.3000),
        LatLng(31.5050, 74.3000),
        LatLng(31.5100, 74.3000),
      ];

      expect(cursor.advance(const LatLng(31.5001, 74.3000), steps), 1);
      // Moving slightly back does not regress cursor
      expect(cursor.advance(const LatLng(31.4990, 74.3000), steps), 1);
      // Reaching step 1 endpoint advances to step 2
      expect(cursor.advance(const LatLng(31.5050, 74.3000), steps), 2);
    });
  });

  group('Preemptive Priority Voice Queue', () {
    test('high-priority alert preempts queued normal prompts and falls back from ur-PK to en-US', () async {
      final spoken = <(String, String)>[];
      var stoppedCount = 0;
      final gate = Completer<void>();

      final queue = NavigationVoiceQueue(
        speaker: (text, locale) async {
          if (text == '500m normal' && !gate.isCompleted) {
            await gate.future;
          }
          spoken.add((text, locale));
          return locale != 'ur-PK'; // Simulate missing ur-PK TTS pack
        },
        stopper: () async {
          stoppedCount++;
          return true;
        },
      );

      final f1 = queue.enqueue(VoicePrompt(
        text: '500m normal',
        priority: VoicePromptPriority.normal,
      ));
      final f2 = queue.enqueue(VoicePrompt(
        text: '150m normal',
        priority: VoicePromptPriority.normal,
      ));
      final f3 = queue.enqueue(VoicePrompt(
        text: 'اب بائیں مڑیں',
        fallbackText: 'In 30 meters, turn left',
        locale: 'ur-PK',
        priority: VoicePromptPriority.high,
      ));

      gate.complete();
      await Future.wait([f1, f2, f3]);

      expect(stoppedCount, 1);
      // 150m normal was preempted/dropped; ur-PK failed and fell back to en-US
      expect(spoken.any((e) => e.$1 == '150m normal'), isFalse);
      expect(spoken.any((e) => e.$1 == 'In 30 meters, turn left' && e.$2 == 'en-US'), isTrue);
    });
  });
}
