import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/presentation/admin/admin_operations_screen.dart';
import 'package:swiftride/providers/admin_provider.dart';

void main() {
  group('Wave 2: Scheduled & Intercity Advance Rides Tests', () {
    test('RideModel validates scheduledAt bounds (30 mins to 7 days) and serializes intercity fields', () {
      final now = DateTime(2026, 12, 15, 11, 0);
      expect(RideModel.isValidScheduledTime(now.add(const Duration(minutes: 10)), now: now), isFalse);
      expect(RideModel.isValidScheduledTime(now.add(const Duration(minutes: 45)), now: now), isTrue);
      expect(RideModel.isValidScheduledTime(now.add(const Duration(days: 6)), now: now), isTrue);
      expect(RideModel.isValidScheduledTime(now.add(const Duration(days: 8)), now: now), isFalse);

      final schedRide = RideModel(
        id: 'sched_1',
        riderId: 'pass_1',
        pickup: const LocationPoint(latitude: 31.27, longitude: 72.33, address: 'Jhang'),
        dropoff: const LocationPoint(latitude: 31.42, longitude: 73.08, address: 'Faisalabad'),
        offeredFare: 1200,
        suggestedFare: 1200,
        distanceKm: 75.0,
        durationMin: 80,
        vehicleType: 'sevenSeater',
        bookedSeats: 2,
        remainingSeats: 4,
        pin: '4321',
        createdAt: now,
        isScheduled: true,
        scheduledAt: now.add(const Duration(hours: 3)),
        isIntercity: true,
        corridorTag: 'Jhang ↔ Faisalabad',
      );

      final parsed = RideModel.fromMap(schedRide.toMap());
      expect(parsed.isScheduled, isTrue);
      expect(parsed.isIntercity, isTrue);
      expect(parsed.corridorTag, 'Jhang ↔ Faisalabad');
      expect(parsed.totalSeats, 6);
      expect(parsed.emptySeats, 4);
    });
  });

  group('Wave 2: Admin Operations Console & Rules Tests', () {
    testWidgets('AdminOperationsScreen renders Live Marketplace Pulse, Review Queue, and Fuel/Campaigns', (tester) async {
      final adminProv = AdminProvider();

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AdminProvider>(
            notifier: adminProv,
            child: const AdminOperationsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Operations Console'), findsOneWidget);
      expect(find.text('Live Marketplace Pulse'), findsOneWidget);
      expect(find.text('CNIC & License Review Queue'), findsOneWidget);
      expect(find.text('Fuel Rates & Promo Campaigns'), findsOneWidget);
      expect(find.text('Promo: JHANG0'), findsOneWidget);
      expect(find.text('Promo: CAPTAIN0'), findsOneWidget);
      expect(find.text('Promo: FIRST50'), findsOneWidget);
    });

    test('firestore.rules restricts system_config/promo_campaigns and fuel_rates writes to isAdmin()', () {
      final rules = File('firestore.rules').readAsStringSync();
      expect(rules, contains('match /system_config/promo_campaigns'));
      expect(rules, contains('match /system_config/fuel_rates'));
      expect(rules, contains('allow write: if isAdmin();'));
    });
  });
}
