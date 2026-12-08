import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ai.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/theme/theme_provider.dart';
import 'package:swiftride/presentation/common/google_map_view.dart';
import 'package:swiftride/presentation/rider/rider_home_screen.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/providers/safety_provider.dart';
import 'package:swiftride/services/android_map_poi_service.dart';
import 'package:swiftride/services/ios_map_poi_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Google Maps POI Visibility & NativeMapController Tests', () {
    test('All 4 ThemeProvider map styles keep POIs and icons visible', () {
      for (final preset in SwiftThemePreset.values) {
        final provider = ThemeProvider();
        provider.setPreset(preset);
        final decoded = jsonDecode(provider.mapStyleJson) as List<dynamic>;
        for (final rule in decoded.cast<Map<String, dynamic>>()) {
          final feature = rule['featureType'] as String?;
          final element = rule['elementType'] as String?;
          final stylers = (rule['stylers'] as List<dynamic>? ?? [])
              .cast<Map<String, dynamic>>();
          final hasVisOff = stylers.any((s) => s['visibility'] == 'off');
          if (feature == 'poi' ||
              feature == 'poi.business' ||
              element == 'labels.icon') {
            expect(
              hasVisOff,
              isFalse,
              reason: '${preset.name} should never hide $feature/$element',
            );
          }
        }
      }
    });

    test('NativeMapController parses onPoiTap MethodCall into MapPoi', () {
      MapPoi? received;
      final ctrl = NativeMapController(42, onPoiTap: (poi) => received = poi);

      final handled = ctrl.handleMethodCall(
        const MethodCall('onPoiTap', {
          'placeId': 'ChIJN1t_tDeuEmsRUsoyG83frY4',
          'name': 'Faisal Mosque',
          'latitude': 33.7295,
          'longitude': 73.0372,
        }),
      );

      expect(handled, isTrue);
      expect(received, isNotNull);
      expect(received!.placeId, 'ChIJN1t_tDeuEmsRUsoyG83frY4');
      expect(received!.name, 'Faisal Mosque');
      expect(received!.location.latitude, closeTo(33.7295, 1e-6));
      expect(received!.location.longitude, closeTo(73.0372, 1e-6));

      // Reject incomplete payloads safely
      expect(
        ctrl.handleMethodCall(const MethodCall('onPoiTap', {'name': 'NoId'})),
        isFalse,
      );
    });

    testWidgets('RiderHomeScreen POI tap opens card and supports Set as Destination & Set as Pickup', (tester) async {
      await tester.pumpWidget(
        CustomMultiProvider(
          providers: [
            (child) => CustomChangeNotifierProvider<AuthProvider>(
                  notifier: AuthProvider(),
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<DriverProvider>(
                  notifier: DriverProvider(),
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<LocationProvider>(
                  notifier: LocationProvider(),
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<RideProvider>(
                  notifier: RideProvider(),
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<SafetyProvider>(
                  notifier: SafetyProvider(),
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<SafetyCheckProvider>(
                  notifier: SafetyCheckProvider(),
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<AiChatProvider>(
                  notifier: AiChatProvider(),
                  child: child,
                ),
          ],
          child: const MaterialApp(
            home: RiderHomeScreen(),
          ),
        ),
      );
      await tester.pump();

      final mapFinder = find.byType(GoogleMapView);
      expect(mapFinder, findsOneWidget);
      final mapWidget = tester.widget<GoogleMapView>(mapFinder);
      expect(mapWidget.onPoiTap, isNotNull);

      // Simulate tapping a POI on the native Google Map
      mapWidget.onPoiTap!(
        const MapPoi(
          placeId: 'ChIJ_test_hospital',
          name: 'Shifa International Hospital',
          location: LatLng(33.6752, 73.0679),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('poi_selection_card')), findsOneWidget);
      expect(find.text('Shifa International Hospital'), findsOneWidget);
      expect(find.text('Google Maps'), findsOneWidget);
      expect(find.byKey(const Key('poi_set_pickup_button')), findsOneWidget);
      expect(find.byKey(const Key('poi_set_destination_button')), findsOneWidget);

      // Tap Set as Pickup -> dismisses card and populates pickup
      await tester.tap(find.byKey(const Key('poi_set_pickup_button')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('poi_selection_card')), findsNothing);

      // Tap another POI and choose Set as Destination
      mapWidget.onPoiTap!(
        const MapPoi(
          placeId: 'ChIJ_test_mall',
          name: 'Centaurus Mall',
          location: LatLng(33.7077, 73.0501),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('poi_selection_card')), findsOneWidget);

      await tester.tap(find.byKey(const Key('poi_set_destination_button')));
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const Key('poi_selection_card')), findsNothing);
    });

    test('AndroidMapPoiService and IosMapPoiService parse POIs and dispatch padding independently', () async {
      const androidSvc = AndroidMapPoiService();
      const iosSvc = IosMapPoiService();

      const payload = {
        'placeId': 'ChIJ_jhang_1',
        'name': 'DHQ Hospital Jhang',
        'latitude': 31.2785,
        'longitude': 72.3317,
      };
      expect(androidSvc.parsePoiEvent(payload)?.name, 'DHQ Hospital Jhang');
      expect(iosSvc.parsePoiEvent(payload)?.placeId, 'ChIJ_jhang_1');

      final recorded = <MethodCall>[];
      const channel = MethodChannel('com.swiftride.app/native_map_view_999');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        recorded.add(call);
        return true;
      });

      const pad = EdgeInsets.only(top: 150, bottom: 260, left: 8, right: 8);
      await androidSvc.applyViewportPadding(channel, pad);
      await iosSvc.applyViewportPadding(channel, pad);

      expect(recorded.length, 2);
      expect(recorded[0].method, 'setPadding');
      expect((recorded[0].arguments as Map)['bottom'], 260.0);
      expect(recorded[1].method, 'setPadding');
      expect((recorded[1].arguments as Map)['bottom'], 260.0);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
  });
}
