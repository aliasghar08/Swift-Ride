import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/presentation/common/collapsible_route_sheet.dart';
import 'package:swiftride/presentation/common/live_navigation_hud.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  group('LocationProvider GNSS Deadband & Speedometer', () {
    test('stationary speed (< 1.5 km/h) or poor accuracy (> 25m) clamps to 0.0', () {
      final loc = LocationProvider(autoStart: false);

      loc.setTelemetryForTesting(speedMps: 0.0, accuracyMeters: 8.0);
      expect(loc.currentSpeedKmh, 0.0);

      // Raw GPS drift ~0.3 m/s (1.08 km/h < 1.5 km/h deadband)
      loc.setTelemetryForTesting(speedMps: 0.3, accuracyMeters: 10.0);
      expect(loc.currentSpeedKmh, 0.0);

      // Moving at 12.5 m/s == 45 km/h
      loc.setTelemetryForTesting(speedMps: 12.5, accuracyMeters: 6.0);
      expect(loc.currentSpeedKmh, closeTo(45.0, 0.01));

      // Poor accuracy (> 25m) clamps even non-zero speed to 0.0
      loc.setTelemetryForTesting(speedMps: 12.5, accuracyMeters: 30.0);
      expect(loc.currentSpeedKmh, 0.0);

      loc.dispose();
    });

    test('negative speedMps (-1) falls back to timestamped Haversine delta', () {
      final t1 = DateTime(2026, 12, 7, 12, 0, 0);
      final t2 = t1.add(const Duration(seconds: 10));
      final kmh = LocationProvider.computeFilteredSpeedKmh(
        speedMps: -1.0,
        accuracyMeters: 5.0,
        prevLat: 31.5204,
        prevLng: 74.3587,
        prevTimestamp: t1,
        currentLat: 31.5213, // ~100m north in 10s -> ~36 km/h
        currentLng: 74.3587,
        currentTimestamp: t2,
      );
      expect(kmh, greaterThan(25.0));
      expect(kmh, lessThan(50.0));
    });
  });

  group('LiveNavigationHud Real-Time Speedometer & Offer Preview', () {
    Widget buildHud({
      required double speedKmh,
      bool isOfferPreview = false,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: LiveNavigationHud(
            isDriver: true,
            activeRoute: null,
            currentVehicleLocation: const LatLng(31.5204, 74.3587),
            currentSpeedKmh: speedKmh,
            heading: 0,
            destinationAddress: 'Liberty Market, Lahore',
            remainingDistanceKm: 2.5,
            remainingDurationMin: 6.0,
            isMapPanned: false,
            is3DMode: true,
            isTrafficLayerActive: true,
            isOfferPreview: isOfferPreview,
            onRecenter: () {},
            onToggle3D: (_) {},
            onToggleTraffic: (_) {},
          ),
        ),
      );
    }

    testWidgets('stationary GPS renders 0 km/h and never 42 km/h', (tester) async {
      await tester.pumpWidget(buildHud(speedKmh: 0.0));
      await tester.pump();

      expect(find.text('0'), findsOneWidget);
      expect(find.text('km/h'), findsOneWidget);
      expect(find.textContaining('42'), findsNothing);
    });

    testWidgets('moving GPS (45 km/h) renders 45 km/h', (tester) async {
      await tester.pumpWidget(buildHud(speedKmh: 45.0));
      await tester.pump();

      expect(find.text('45'), findsOneWidget);
      expect(find.text('km/h'), findsOneWidget);
    });

    testWidgets('offer preview hides live speedometer and shows Offer Preview pill',
        (tester) async {
      await tester.pumpWidget(buildHud(speedKmh: 0.0, isOfferPreview: true));
      await tester.pump();

      expect(find.text('Offer Preview • Est. 6 min'), findsOneWidget);
      expect(find.text('km/h'), findsNothing);
    });
  });

  group('Active Driving CollapsibleRouteSheet Guidance', () {
    testWidgets('starts collapsed with Drag up for route guidance and expands on upward drag',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: CollapsibleRouteSheet(
                    dragUpCue: 'Drag up for route guidance',
                    compactTitle: '6 min • 2.5 km • Arrival 9:13 PM',
                    compactSubtitle: 'En Route • Liberty Market',
                    expandedChild: const Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Route Guidance • LOW Traffic'),
                        Text('1. Turn right onto Main Blvd • 450 m'),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
      expect(find.text('6 min • 2.5 km • Arrival 9:13 PM'), findsOneWidget);
      expect(find.text('Route Guidance • LOW Traffic'), findsNothing);

      await tester.drag(
        find.byIcon(Icons.keyboard_arrow_up_rounded),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();

      expect(find.text('Route Guidance • LOW Traffic'), findsOneWidget);
      expect(find.text('1. Turn right onto Main Blvd • 450 m'), findsOneWidget);
    });
  });
}
