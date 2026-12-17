import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/utils/geohash_util.dart';
import 'package:swiftride/domain/models/demand_hotspot_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/presentation/driver/driver_dashboard_screen.dart';
import 'package:swiftride/presentation/driver/driver_demand_radar_screen.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/location_provider.dart';

void main() {
  group('CityFootprint Resolution', () {
    test('resolves Lahore (26 km), Islamabad (22 km), and Jhang (8 km)', () {
      final lahore = CityFootprint.resolve(31.5204, 74.3587);
      expect(lahore.name, 'Lahore');
      expect(lahore.radarRadiusKm, 26.0);

      final islamabad = CityFootprint.resolve(33.6844, 73.0479);
      expect(islamabad.name, 'Islamabad');
      expect(islamabad.radarRadiusKm, 22.0);

      final jhang = CityFootprint.resolve(31.2681, 72.3181);
      expect(jhang.name, 'Jhang');
      expect(jhang.radarRadiusKm, 8.0);
    });
  });

  group('DemandHotspot Competition & Vehicle Filtering', () {
    test('parses competitionLevel and vehicle-specific counts', () {
      final hotspot = DemandHotspot.fromMap({
        'cellId': 'tts5u1',
        'zoneName': 'Johar Town / Emporium',
        'lat': 31.4697,
        'lng': 74.2728,
        'demandScore': 0.85,
        'activeRequests': 9,
        'competingDriversTotal': 4,
        'competingDriversByVehicle': {'bike': 2, 'rikshaw': 1, 'car': 1, 'van': 0},
        'opportunityScore': 2.25,
        'competitionLevel': 'LOW',
        'avgFarePkr': 420,
      });

      expect(hotspot.competitionLevel, 'LOW');
      expect(hotspot.competingDriversFor('bike'), 2);
      expect(hotspot.competingDriversFor('car'), 1);
      expect(hotspot.competingDriversFor('sevenSeater'), 0);
    });
  });

  group('DriverDemandRadarScreen', () {
    testWidgets('renders city coverage, competition meter, and Navigate CTA',
        (tester) async {
      final driverProv = DriverProvider();
      final locProv = LocationProvider();
      DemandHotspot? navigatedTo;

      final hotspot = DemandHotspot(
        cellId: 'tts5u1',
        zoneName: 'Johar Town / Emporium',
        lat: 31.4697,
        lng: 74.2728,
        demandScore: 0.82,
        activeRequests: 9,
        competingDriversTotal: 2,
        competingDriversByVehicle: const {'bike': 1, 'car': 1},
        opportunityScore: 4.5,
        competitionLevel: 'LOW',
        avgFarePkr: 420,
        updatedAt: DateTime.now(),
        expiresAt: DateTime.now().add(const Duration(minutes: 10)),
      );

      await tester.pumpWidget(
        CustomMultiProvider(
          providers: [
            (child) => CustomChangeNotifierProvider<DriverProvider>(
                  notifier: driverProv,
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<LocationProvider>(
                  notifier: locProv,
                  child: child,
                ),
          ],
          child: MaterialApp(
            home: DriverDemandRadarScreen(
              useNativeMap: false,
              hotspotsOverride: [hotspot],
              onNavigateToHotspot: (h) => navigatedTo = h,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Johar Town / Emporium'), findsOneWidget);
      expect(find.textContaining('Low Competition'), findsWidgets);
      expect(find.text('Navigate to Position'), findsOneWidget);

      await tester.tap(find.text('Navigate to Position'));
      await tester.pump();
      expect(navigatedTo?.cellId, 'tts5u1');
    });
  });

  group('DriverDashboardScreen', () {
    testWidgets('renders metrics, Fixed 2% Fee badge, withdraw button, Khata, and Trip History',
        (tester) async {
      final driverProv = DriverProvider();
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_dash').copyWith(
          totalRides: 42,
          rating: 4.9,
          totalEarnings: 10000,
        ),
      );

      await tester.pumpWidget(
        CustomChangeNotifierProvider<DriverProvider>(
          notifier: driverProv,
          child: const MaterialApp(
            home: Scaffold(body: DriverDashboardScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Driver Dashboard'), findsOneWidget);
      expect(find.text('2% Fee'), findsOneWidget);
      expect(find.text('Total Rides'), findsOneWidget);
      expect(find.text('42'), findsOneWidget);
      expect(find.text('Rating'), findsOneWidget);
      expect(find.text('★ 4.9'), findsOneWidget);
      expect(find.text('Saved Fees'), findsOneWidget);

      await tester.tap(find.text('Earnings'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Withdraw Earnings'), findsOneWidget);
      expect(find.text('Daily Khata (Aaj Ki Bachat)'), findsOneWidget);
      expect(find.textContaining('Trip History'), findsOneWidget);
    });
  });
}
