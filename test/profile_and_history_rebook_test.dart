import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/presentation/profile/profile_screen.dart';
import 'package:swiftride/presentation/rider/ride_history_screen.dart';
import 'package:swiftride/presentation/view_models/rider_view_model.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Profile & Firebase Storage Avatar Management', () {
    test('uploadProfilePhoto & removeProfilePhoto update photoUrl and Storage path', () async {
      final auth = AuthProvider();
      await auth.updateUserProfile(
        fullName: 'Ali Asghar',
        phone: '+923001234567',
        role: UserRole.both,
      );

      final url = await auth.uploadProfilePhoto(Uint8List.fromList([1, 2, 3, 4]));
      expect(url, contains('avatar.jpg'));
      expect(auth.currentUser.photoUrl, url);

      await auth.removeProfilePhoto();
      expect(auth.currentUser.photoUrl, isNull);
    });

    testWidgets('ProfileScreen renders Captain readiness and updates name/email', (tester) async {
      final auth = AuthProvider();
      await auth.updateUserProfile(
        fullName: 'Tariq Mahmood',
        phone: '+923001112233',
        role: UserRole.both,
      );
      final driverProv = DriverProvider();

      await tester.pumpWidget(
        CustomChangeNotifierProvider<AuthProvider>(
          notifier: auth,
          child: CustomChangeNotifierProvider<DriverProvider>(
            notifier: driverProv,
            child: const MaterialApp(home: ProfileScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('profile_cnic_status_tile')), findsOneWidget);

      await tester.enterText(find.byKey(const Key('profile_name_field')), 'Tariq Khan');
      await tester.enterText(find.byKey(const Key('profile_email_field')), 'tariq@swiftride.pk');
      await tester.tap(find.byKey(const Key('profile_save_btn')));
      await tester.pumpAndSettle();

      expect(auth.currentUser.fullName, 'Tariq Khan');
      expect(auth.currentUser.email, 'tariq@swiftride.pk');
    });
  });

  group('RideHistoryDetailSheet & Repeat/Return Rebooking', () {
    final sampleRide = RideModel(
      id: 'sr123456789',
      riderId: 'u1',
      driverId: 'drv1',
      pickup: const LocationPoint(
        latitude: 31.5204,
        longitude: 74.3587,
        address: 'Liberty Market',
      ),
      dropoff: const LocationPoint(
        latitude: 31.4700,
        longitude: 74.4100,
        address: 'DHA Phase 5',
      ),
      stops: const [
        RideStop(
          stopIndex: 0,
          location: LocationPoint(
            latitude: 31.5000,
            longitude: 74.3700,
            address: 'Model Town Link Road',
          ),
          status: 'completed',
        ),
        RideStop(
          stopIndex: 1,
          location: LocationPoint(
            latitude: 31.4850,
            longitude: 74.3900,
            address: 'Cavalry Ground',
          ),
          status: 'completed',
        ),
      ],
      distanceKm: 11.4,
      durationMin: 24.0,
      suggestedFare: 480,
      offeredFare: 480,
      acceptedFare: 460,
      paymentMethod: 'raast_qr',
      vehicleType: 'car',
      bookedSeats: 2,
      pin: '7391',
      status: RideStatus.completed,
      createdAt: DateTime(2026, 12, 16),
    );

    testWidgets('RideHistoryDetailSheet displays stops, fare, PIN, and counterparty', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RideHistoryDetailSheet(ride: sampleRide),
          ),
        ),
      );

      expect(find.text('Trip Receipt #SR-SR1234'), findsOneWidget);
      expect(find.text('Pickup: Liberty Market'), findsOneWidget);
      expect(find.text('Stop 1: Model Town Link Road (completed)'), findsOneWidget);
      expect(find.text('Stop 2: Cavalry Ground (completed)'), findsOneWidget);
      expect(find.text('Drop-off: DHA Phase 5'), findsOneWidget);
      expect(find.textContaining('PIN: 7391'), findsOneWidget);
      expect(find.textContaining('Agreed Fare: PKR 460'), findsOneWidget);
      expect(find.text('Captain ID: drv1'), findsOneWidget);
    });

    test('RiderViewModel repeatRideFromHistory & bookReturnRideFromHistory', () async {
      final vm = RiderViewModel();

      await vm.repeatRideFromHistory(sampleRide);
      expect(vm.pickupLocation?.address, 'Liberty Market');
      expect(vm.dropoffLocation?.address, 'DHA Phase 5');
      expect(vm.transitStops.map((s) => s.address).toList(), [
        'Model Town Link Road',
        'Cavalry Ground',
      ]);
      expect(vm.bookedSeats, 2);

      await vm.bookReturnRideFromHistory(sampleRide);
      expect(vm.pickupLocation?.address, 'DHA Phase 5');
      expect(vm.dropoffLocation?.address, 'Liberty Market');
      expect(vm.transitStops.map((s) => s.address).toList(), [
        'Cavalry Ground',
        'Model Town Link Road',
      ]);
    });
  });
}
