import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/services/runtime_device_profiler.dart';
import 'package:swiftride/presentation/common/glass_container.dart';
import 'package:swiftride/presentation/common/native_platform_map.dart';
import 'package:swiftride/presentation/common/reserved_bottom_ad_bar.dart';
import 'package:swiftride/services/polyline_service.dart';

class _CounterNotifier extends ChangeNotifier {
  int relevant = 0;
  int unrelated = 0;

  void bumpUnrelated() {
    unrelated++;
    notifyListeners();
  }

  void bumpRelevant() {
    relevant++;
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Low-End Device Performance & Memory Guards', () {
    tearDown(() {
      RuntimeDeviceProfiler.instance.resetForTesting();
    });

    testWidgets('GlassContainer strips blurred BoxShadow and ClipRRect in survival tier', (tester) async {
      RuntimeDeviceProfiler.instance.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 2147483648, // 2 GB
          availRamBytes: 400000000, // 400 MB
          isLowRamDevice: true,
          cpuCores: 4,
        ),
        hasMemoryPressure: true,
      );
      expect(RuntimeDeviceProfiler.instance.tier, DevicePerformanceTier.survival);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: GlassContainer(
              blur: 16.0,
              shadows: [BoxShadow(color: Colors.black, blurRadius: 16)],
              child: Text('Survival Card'),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(ClipRRect), findsNothing);
      final containers = tester.widgetList<Container>(find.byType(Container));
      for (final c in containers) {
        final dec = c.decoration;
        if (dec is BoxDecoration) {
          expect(dec.boxShadow, isNull);
        }
      }
    });

    testWidgets('NativePlatformMap wraps PlatformView in RepaintBoundary', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NativePlatformMap(
              initialCenter: LatLng(31.2785, 72.3317),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byType(NativePlatformMap),
          matching: find.byType(RepaintBoundary),
        ),
        findsOneWidget,
      );
    });

    testWidgets('CustomSelector ignores unrelated ChangeNotifier updates', (tester) async {
      final notifier = _CounterNotifier();
      int builds = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<_CounterNotifier>(
            notifier: notifier,
            child: CustomSelector<_CounterNotifier, int>(
              selector: (n) => n.relevant,
              builder: (context, value, _) {
                builds++;
                return Text('val=$value');
              },
            ),
          ),
        ),
      );

      expect(builds, 1);
      expect(find.text('val=0'), findsOneWidget);

      notifier.bumpUnrelated();
      await tester.pump();
      expect(builds, 1);

      notifier.bumpRelevant();
      await tester.pump();
      expect(builds, 2);
      expect(find.text('val=1'), findsOneWidget);
    });

    test('PolylineService.decodePolylineAsync decodes both short and >600-char polylines', () async {
      final pts = List.generate(
        350,
        (i) => LatLng(31.2785 + i * 0.0001, 72.3317 + i * 0.0001),
      );
      final encoded = PolylineService.encodePolyline(pts);
      expect(encoded.length, greaterThan(600));

      final decoded = await PolylineService.decodePolylineAsync(encoded);
      expect(decoded.length, 350);
      expect(decoded.first.latitude, closeTo(pts.first.latitude, 0.00002));
      expect(decoded.last.longitude, closeTo(pts.last.longitude, 0.00002));
    });

    testWidgets('ReservedBottomAdBar collapses under survival critical memory pressure', (tester) async {
      RuntimeDeviceProfiler.instance.setSnapshotForTesting(
        const DeviceHealthSnapshot(
          totalRamBytes: 2147483648,
          availRamBytes: 350000000, // < 450 MB triggers hasMemoryPressure
          isLowRamDevice: true,
          cpuCores: 4,
        ),
        hasMemoryPressure: true,
      );
      expect(RuntimeDeviceProfiler.instance.tier, DevicePerformanceTier.survival);
      expect(RuntimeDeviceProfiler.instance.hasMemoryPressure, isTrue);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ReservedBottomAdBar(routeName: 'RiderHomeScreen'),
          ),
        ),
      );
      await tester.pump();

      final offstage = tester.widget<Offstage>(
        find.descendant(
          of: find.byType(ReservedBottomAdBar),
          matching: find.byType(Offstage),
        ),
      );
      expect(offstage.offstage, isTrue);
    });

    test('PolylineSimplifier.decimateAsync offloads >300-point polylines to <= maxPoints', () async {
      final pts = List.generate(
        450,
        (i) => LatLng(31.2785 + i * 0.0002, 72.3317 + (i % 7) * 0.0001),
      );
      final simplified = await PolylineSimplifier.decimateAsync(pts, 80);
      expect(simplified.length, lessThanOrEqualTo(80));
      expect(simplified.first, pts.first);
      expect(simplified.last, pts.last);
    });

    test('NativeMapController.filterMarkersForTier caps driver markers to 8 in survival tier', () {
      final markers = <Marker>{
        const Marker(markerId: MarkerId('pickup'), position: LatLng(31.27, 72.33)),
        const Marker(markerId: MarkerId('dropoff'), position: LatLng(31.28, 72.34)),
        for (int i = 0; i < 15; i++)
          Marker(markerId: MarkerId('driver_$i'), position: LatLng(31.27 + i * 0.001, 72.33)),
      };

      final survivalMarkers = NativeMapController.filterMarkersForTier(
        markers,
        isSurvival: true,
      );
      expect(survivalMarkers.length, 10); // 2 trip pins + 8 drivers

      final ultraMarkers = NativeMapController.filterMarkersForTier(
        markers,
        isSurvival: false,
      );
      expect(ultraMarkers.length, 17);
    });
  });
}
