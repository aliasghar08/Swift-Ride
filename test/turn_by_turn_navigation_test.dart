import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/presentation/common/live_navigation_hud.dart';
import 'package:swiftride/presentation/rider/route_preview_screen.dart';
import 'package:swiftride/presentation/view_models/rider_view_model.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/services/map_service.dart';
import 'package:swiftride/services/native_map_service.dart';

RouteOption _buildSampleRoute() {
  const step1 = RouteStep(
    maneuver: 'TURN_LEFT',
    instruction:
        'Turn left onto Gojra Road\nPass by Allied Bank (on the right)',
    primaryInstruction: 'Turn left onto Gojra Road',
    secondaryInstruction: 'Pass by Allied Bank (on the right)',
    distanceKm: 0.25,
    distanceMeters: 250,
    distanceText: '250 m',
    durationMin: 1.0,
    durationText: '1 min',
    roadName: 'Gojra Road',
    landmarkCue: 'Pass by Allied Bank (on the right)',
    startLocation: LatLng(31.2785, 72.3317),
    endLocation: LatLng(31.2805, 72.3317),
  );
  const step2 = RouteStep(
    maneuver: 'ROUNDABOUT_RIGHT',
    instruction: 'At the roundabout, take the 2nd exit onto M-2 Motorway',
    primaryInstruction: 'At the roundabout, take the 2nd exit onto M-2 Motorway',
    distanceKm: 1.4,
    distanceMeters: 1400,
    distanceText: '1.4 km',
    durationMin: 2.0,
    durationText: '2 min',
    roadName: 'M-2 Motorway',
    roundaboutExit: '2nd Exit',
    highwayCode: 'M-2',
    isToll: true,
    startLocation: LatLng(31.2805, 72.3317),
    endLocation: LatLng(31.2905, 72.3417),
  );

  return const RouteOption(
    id: 'test_route_1',
    polylinePoints: [
      LatLng(31.2785, 72.3317),
      LatLng(31.2805, 72.3317),
      LatLng(31.2905, 72.3417),
    ],
    distanceKm: 1.65,
    durationMin: 3.0,
    staticDurationMin: 3.0,
    summary: 'Via Gojra Road',
    labels: ['FASTEST'],
    trafficLevel: 'NORMAL',
    trafficIntervals: [],
    steps: [step1, step2],
    economics: RouteEconomics(
      fuelCost: 50,
      maintenanceCost: 10,
      tollCost: 0,
      driverCost: 60,
      riderFare: 150,
      commission: 3,
      driverProfit: 87,
      profitPerMin: 29,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MapService Unified Meter-First Distance Formatter', () {
    test('Formats distances < 1000m in rounded meters and >= 1000m in km', () {
      expect(MapService.formatDistance(0), '10 m');
      expect(MapService.formatDistance(5), '10 m');
      expect(MapService.formatDistance(44), '45 m');
      expect(MapService.formatDistance(94), '95 m');
      expect(MapService.formatDistance(250), '250 m');
      expect(MapService.formatDistance(324), '320 m');
      expect(MapService.formatDistance(990), '990 m');
      expect(MapService.formatDistance(996), '990 m');
      expect(MapService.formatDistance(1000), '1 km');
      expect(MapService.formatDistance(1420), '1.4 km');
      expect(MapService.formatDistance(2400), '2.4 km');
      expect(MapService.formatDistance(12000), '12 km');
    });

    test('Formats spoken TTS distances in meters under 1km', () {
      expect(MapService.formatSpokenDistance(45), '45 meters');
      expect(MapService.formatSpokenDistance(320), '320 meters');
      expect(MapService.formatSpokenDistance(1000), '1 kilometer');
      expect(MapService.formatSpokenDistance(1400), '1.4 kilometers');
    });

    test('RouteStep.fromJson overrides decimal km with meter formatting and extracts cues', () {
      final step = RouteStep.fromJson({
        'distanceMeters': 300,
        'staticDuration': '60s',
        'localizedValues': {
          'distance': {'text': '0.3 km'},
        },
        'navigationInstruction': {
          'maneuver': 'ROUNDABOUT_LEFT',
          'instructions':
              'At the roundabout, take the 2nd exit onto N-5 Highway (Toll road)\nPass by City Hospital',
        },
      });

      expect(step.formattedDistance, '300 m');
      expect(step.distanceText, '300 m');
      expect(step.roundaboutExit, '2nd Exit');
      expect(step.highwayCode, 'N-5');
      expect(step.isToll, isTrue);
      expect(step.landmarkCue, 'Pass by City Hospital');
      expect(step.roadName, 'N-5 Highway');
    });
  });

  group('LiveNavigationHud Meter Countdown, Next+Then & Voice Mute', () {
    testWidgets('Renders meter distance, Then banner, landmark cue, and toggles voice mute',
        (tester) async {
      final route = _buildSampleRoute();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveNavigationHud(
              isDriver: true,
              activeRoute: route,
              currentVehicleLocation: const LatLng(31.2785, 72.3317),
              currentSpeedKmh: 36,
              heading: 0,
              destinationAddress: 'Jhang Sadar',
              remainingDistanceKm: 0.45,
              remainingDurationMin: 2,
              isMapPanned: false,
              is3DMode: true,
              isTrafficLayerActive: true,
              onRecenter: () {},
              onToggle3D: (_) {},
              onToggleTraffic: (_) {},
            ),
          ),
        ),
      );

      // Primary countdown in meters (< 1km) and remaining distance in meters
      expect(find.text('220 m'), findsOneWidget);
      expect(find.text('(450 m)'), findsOneWidget);
      expect(find.text('Turn left onto Gojra Road'), findsOneWidget);
      expect(find.text('Pass by Allied Bank (on the right)'), findsOneWidget);

      // "Then" next-turn preview strip
      expect(find.byKey(const Key('hud_then_banner')), findsOneWidget);
      expect(find.text('Then'), findsOneWidget);
      expect(
        find.textContaining('take the 2nd exit onto M-2 Motorway in 1.4 km'),
        findsOneWidget,
      );

      // Voice mute toggle switches volume_up -> volume_off
      expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      await tester.tap(find.byKey(const Key('hud_voice_mute_toggle')));
      await tester.pump();
      expect(find.byIcon(Icons.volume_off_rounded), findsOneWidget);
    });
  });

  group('RoutePreviewScreen Detailed Step Cards & Full Route Pill', () {
    testWidgets('Displays meter distances, landmark/highway chips, and Full Route reset pill',
        (tester) async {
      final route = _buildSampleRoute();
      final vm = RiderViewModel();
      await vm.setPickup(
        const LocationPoint(
          latitude: 31.2785,
          longitude: 72.3317,
          address: 'Pickup Spot',
        ),
      );
      await vm.setDestination(
        const LocationPoint(
          latitude: 31.2905,
          longitude: 72.3417,
          address: 'Dropoff Spot',
        ),
      );
      vm.setTestRoutes([route]);

      final locProv = LocationProvider(autoStart: false);
      final rideProv = RideProvider();

      await tester.pumpWidget(
        CustomChangeNotifierProvider<LocationProvider>(
          notifier: locProv,
          child: CustomChangeNotifierProvider<RideProvider>(
            notifier: rideProv,
            child: MaterialApp(
              home: RoutePreviewScreen(viewModel: vm),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.keyboard_arrow_up_rounded));
      await tester.pumpAndSettle();

      // Step cards show meter distance, landmark cue, roundabout & highway badges
      expect(find.text('250 m · ~1 min'), findsOneWidget);
      expect(find.text('Pass by Allied Bank (on the right)'), findsOneWidget);
      await tester.ensureVisible(find.text('2nd Exit'));
      await tester.pumpAndSettle();
      expect(find.text('2nd Exit'), findsOneWidget);
      expect(find.text('M-2'), findsOneWidget);
      expect(find.text('Toll road'), findsOneWidget);

      // Tap "Preview Turns (2)" to focus Step 1 and reveal "Full Route" pill
      await tester.tap(find.text('Preview Turns (2)'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('route_preview_full_route_pill')),
        findsOneWidget,
      );
      expect(find.text('Full Route'), findsOneWidget);

      locProv.dispose();
      rideProv.dispose();
      vm.dispose();
    });
  });
}
