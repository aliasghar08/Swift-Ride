import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_offer_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/safety_event_model.dart';
import 'package:swiftride/domain/models/safety_event_type.dart';
import 'package:swiftride/domain/models/subscription_model.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/presentation/auth/phone_auth_screen.dart';
import 'package:swiftride/presentation/view_models/rider_view_model.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/services/auth_service.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';
import 'package:swiftride/services/firestore/firestore_ride_service.dart';
import 'package:swiftride/services/firestore/firestore_safety_service.dart';
import 'package:swiftride/services/firestore/firestore_user_service.dart';

void main() {
  group('AuthService Tests', () {
    final authService = AuthService();

    test('AuthService falls back gracefully when Firebase is not initialized', () async {
      expect(authService.isAuthenticated, isFalse);
      expect(authService.currentFirebaseUser, isNull);

      String? sentVerificationId;
      int? sentResendToken;

      await authService.sendOtp(
        phoneNumber: '+923000000000',
        onCodeSent: (vId, token) {
          sentVerificationId = vId;
          sentResendToken = token;
        },
        onError: (err) => fail('Should not fail: $err'),
      );

      expect(sentVerificationId, isNotNull);
      expect(sentVerificationId, startsWith('mock_verification_id_'));
      expect(sentResendToken, isNull);
    });

    test('AuthService syncUserProfile creates and saves AppUser', () async {
      final user = await authService.syncUserProfile(
        uid: 'test_uid_999',
        phone: '+923001234567',
        fullName: 'Babar Azam',
        defaultRole: UserRole.rider,
      );

      expect(user.id, equals('test_uid_999'));
      expect(user.fullName, equals('Babar Azam'));
      expect(user.phone, equals('+923001234567'));
      expect(user.role, equals(UserRole.rider));
      expect(user.rating, equals(5.0));
      expect(user.totalRides, equals(0));
    });
  });

  group('FirestoreUserService Tests', () {
    final userService = FirestoreUserService();

    test('CRUD in-memory fallback operations', () async {
      final user = AppUser(
        id: 'user_tariq_1',
        phone: '+923019876543',
        fullName: 'Tariq Khan',
        role: UserRole.driver,
        rating: 4.88,
        totalRides: 15,
        createdAt: DateTime.now(),
      );

      await userService.saveUser(user);
      final retrieved = await userService.getUser('user_tariq_1');

      expect(retrieved, isNotNull);
      expect(retrieved!.id, equals('user_tariq_1'));
      expect(retrieved.fullName, equals('Tariq Khan'));
      expect(retrieved.role, equals(UserRole.driver));

      await userService.updateFcmToken('user_tariq_1', 'fcm_token_xyz_123');
      final updated = await userService.getUser('user_tariq_1');
      expect(updated!.fcmTokens, contains('fcm_token_xyz_123'));
    });
  });

  group('FirestoreRideService Tests', () {
    final rideService = FirestoreRideService();

    test('Complete ride lifecycle: create, offer, arrive, verify PIN, complete', () async {
      final ride = RideModel(
        id: 'ride_test_pk_101',
        riderId: 'rider_ali_77',
        status: RideStatus.requested,
        pickup: const LocationPoint(latitude: 33.6844, longitude: 73.0479, address: 'Blue Area, Islamabad'),
        dropoff: const LocationPoint(latitude: 33.7294, longitude: 73.0931, address: 'F-7 Markaz, Islamabad'),
        offeredFare: 350.0, // PKR 350
        suggestedFare: 320.0,
        distanceKm: 6.5,
        durationMin: 14.0,
        commissionAmount: 0.0,
        pin: '7890',
        createdAt: DateTime.now(),
      );

      // 1. Create ride
      await rideService.createRide(ride);
      var fetched = await rideService.getRide('ride_test_pk_101');
      expect(fetched, isNotNull);
      expect(fetched!.status, equals(RideStatus.requested));
      expect(fetched.offeredFare, equals(350.0));

      // 2. Submit counter-offer (PKR 380)
      final offer = RideOffer(
        id: 'offer_test_1',
        rideId: 'ride_test_pk_101',
        driverId: 'driver_imran_55',
        driverName: 'Imran Abbas',
        counterFare: 380.0,
        etaMinutes: 4,
        vehicleSummary: 'White Suzuki Alto (ISB-9988)',
        driverRating: 4.92,
        createdAt: DateTime.now(),
      );
      await rideService.submitOffer(offer);

      // 3. Accept offer
      await rideService.acceptOffer('ride_test_pk_101', offer);
      fetched = await rideService.getRide('ride_test_pk_101');
      expect(fetched!.status, equals(RideStatus.accepted));
      expect(fetched.driverId, equals('driver_imran_55'));
      expect(fetched.acceptedFare, equals(380.0));

      // 4. Mark driver arrived
      await rideService.markDriverArrived('ride_test_pk_101');
      fetched = await rideService.getRide('ride_test_pk_101');
      expect(fetched!.status, equals(RideStatus.driverArrived));

      // 5. Verify 4-digit PIN (invalid and valid)
      final invalidPinResult = await rideService.verifyPinAndStartTrip('ride_test_pk_101', '0000');
      expect(invalidPinResult, isFalse);

      final validPinResult = await rideService.verifyPinAndStartTrip('ride_test_pk_101', '7890');
      expect(validPinResult, isTrue);

      fetched = await rideService.getRide('ride_test_pk_101');
      expect(fetched!.status, equals(RideStatus.inProgress));

      // 6. Complete trip
      await rideService.completeTrip('ride_test_pk_101');
      fetched = await rideService.getRide('ride_test_pk_101');
      expect(fetched!.status, equals(RideStatus.completed));

      // Completing a trip must NOT settle payment. Settlement is owned by the
      // payment flow; marking it paid here recorded money as collected that had
      // never been charged.
      expect(fetched.paymentStatus, isNot(equals('paid')));
      expect(fetched.paymentStatus, equals('pending'));
    });
  });

  group('FirestoreDriverService Tests', () {
    final driverService = FirestoreDriverService();

    test('Driver profile persistence and live telemetry updates', () async {
      final profile = DriverProfile(
        userId: 'driver_hamza_88',
        licenseNumber: 'ISB-DL-48201',
        vehicle: const VehicleInfo(
          make: 'Toyota',
          model: 'Corolla',
          year: 2021,
          plate: 'LEE-4400',
          color: 'Super White',
        ),
        isVerified: true,
        isOnline: true,
        subscriptionStatus: SubscriptionStatus.trial,
        subscriptionExpiresAt: DateTime.now().add(const Duration(days: 365)),
        rating: 4.96,
        totalRides: 88,
        totalEarnings: 45000.0, // PKR 45,000
        latitude: 33.6844,
        longitude: 73.0479,
        createdAt: DateTime.now(),
      );

      await driverService.saveDriverProfile(profile);
      var fetched = await driverService.getDriverProfile('driver_hamza_88');
      expect(fetched, isNotNull);
      expect(fetched!.licenseNumber, equals('ISB-DL-48201'));
      expect(fetched.vehicle.model, equals('Corolla'));

      await driverService.updateOnlineStatus('driver_hamza_88', false);
      fetched = await driverService.getDriverProfile('driver_hamza_88');
      expect(fetched!.isOnline, isFalse);

      await driverService.updateDriverLocation(
        driverId: 'driver_hamza_88',
        latitude: 33.7100,
        longitude: 73.0550,
      );
      fetched = await driverService.getDriverProfile('driver_hamza_88');
      expect(fetched!.latitude, closeTo(33.7100, 0.001));
      expect(fetched.longitude, closeTo(73.0550, 0.001));
    });
  });

  group('FirestoreSafetyService Tests', () {
    final safetyService = FirestoreSafetyService();

    test('Records SOS alert and generates shared trip token', () async {
      final event = SafetyEvent(
        id: 'sos_alert_1',
        rideId: 'ride_test_pk_101',
        type: SafetyEventType.sos,
        latitude: 33.6844,
        longitude: 73.0479,
        metadata: {
          'message': 'Emergency dispatched',
          'alertLevel': 'CRITICAL',
        },
        createdAt: DateTime.now(),
      );

      await safetyService.recordSafetyEvent(event);
      final events = await safetyService.getRideSafetyEvents('ride_test_pk_101');
      expect(events.length, equals(1));
      expect(events.first.type, equals(SafetyEventType.sos));

      // Public trip share token
      await safetyService.saveSharedTripToken(
        token: 'share_token_abc',
        rideId: 'ride_test_pk_101',
        expiresAt: DateTime.now().add(const Duration(hours: 4)),
      );

      final rideId = await safetyService.getRideIdByShareToken('share_token_abc');
      expect(rideId, equals('ride_test_pk_101'));
    });
  });

  group('PhoneAuthScreen Widget Tests', () {
    testWidgets('Renders phone authentication UI and completes clean OTP flow without test autofill', (WidgetTester tester) async {
      final auth = AuthProvider();

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: auth,
            child: const PhoneAuthScreen(),
          ),
        ),
      );

      // Verify UI elements
      expect(find.text('Enter Your Mobile Number'), findsOneWidget);
      expect(find.text('+92'), findsOneWidget);
      expect(find.text('Continue with Phone'), findsOneWidget);
      // Verify AI Guest button and demo hints are absent
      expect(find.text('Continue as AI Guest / Passenger'), findsNothing);
      expect(find.text('Fill Demo / Test Number (+92 300 0000000)'), findsNothing);
      expect(find.textContaining('3001234567'), findsNothing);
      expect(find.textContaining('123456'), findsNothing);

      // Long-pressing logo must NOT autofill any test number
      await tester.longPress(find.byIcon(Icons.directions_car_filled));
      await tester.pumpAndSettle();
      expect(find.text('3000000000'), findsNothing);

      // Enter phone number manually
      await tester.enterText(find.byType(TextField).first, '3087502250');
      await tester.pump();

      // Tap Continue with Phone
      await tester.tap(find.text('Continue with Phone'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      // Should transition to OTP screen
      expect(find.text('Enter 6-Digit Code'), findsOneWidget);
      expect(find.text('Verify & Login'), findsOneWidget);
      expect(find.textContaining('Resend Code in 00:'), findsOneWidget);

      // Enter 6-digit OTP and verify transition to Profile Setup
      await tester.enterText(find.byType(TextField).first, '654321');
      await tester.pump();
      await tester.tap(find.text('Verify & Login'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      // Verify Profile Setup step UI
      expect(find.text('Select Account Role'), findsOneWidget);
      expect(find.text('Passenger'), findsOneWidget);
      expect(find.text('Driver'), findsOneWidget);
      expect(find.textContaining('Region: Jhang (31.2785, 72.3317) · AI Bidding Ready'), findsOneWidget);
    });

    testWidgets(
      'Main login page auto-fetches user profile by phone, autofills name & optional email, and allows editing before proceeding',
      (WidgetTester tester) async {
        final auth = AuthProvider();
        final userService = FirestoreUserService();

        // Seed an existing user profile for +923015556677
        await userService.saveUser(
          AppUser(
            id: 'user_923015556677',
            phone: '+923015556677',
            email: 'ali.jhang@example.com',
            fullName: 'Ali Asghar',
            role: UserRole.rider,
            rating: 4.95,
            totalRides: 12,
            createdAt: DateTime.now(),
          ),
        );

        bool authCompleted = false;
        await tester.pumpWidget(
          MaterialApp(
            home: CustomChangeNotifierProvider<AuthProvider>(
              notifier: auth,
              child: PhoneAuthScreen(
                onAuthSuccess: () {
                  authCompleted = true;
                },
              ),
            ),
          ),
        );

        // Enter phone number on main page -> should auto-fetch and autofill name & email
        await tester.enterText(
          find.byKey(const Key('auth_phone_field')),
          '3015556677',
        );
        await tester.pumpAndSettle();

        expect(find.text('Ali Asghar'), findsOneWidget);
        expect(find.text('ali.jhang@example.com'), findsOneWidget);
        expect(
          find.textContaining('Profile fetched from phone & autofilled'),
          findsOneWidget,
        );

        // User modifies their autofilled name and optional email before proceeding
        await tester.enterText(
          find.byKey(const Key('auth_name_field')),
          'Ali Asghar Updated',
        );
        await tester.enterText(
          find.byKey(const Key('auth_email_field')),
          'ali.updated@example.com',
        );
        await tester.pump();

        // Tap Continue with Phone
        await tester.ensureVisible(find.text('Continue with Phone'));
        await tester.tap(find.text('Continue with Phone'));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        // Enter 6-digit OTP -> auto-triggers verification and navigates directly
        // without showing the profile setup screen since name was provided on main page
        await tester.enterText(find.byType(TextField).first, '123456');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        expect(authCompleted, isTrue);
        expect(auth.currentUser.fullName, equals('Ali Asghar Updated'));
        expect(auth.currentUser.email, equals('ali.updated@example.com'));
        expect(auth.currentUser.phone, equals('+923015556677'));
      },
    );

    test(
      'Ride cancellation records reason, clears currentRide, and preserves route state in RiderViewModel',
      () async {
        const pickup = LocationPoint(
          latitude: 31.2785,
          longitude: 72.3317,
          address: 'Plot 14, Ayub Chowk, Jhang Sadar',
        );
        const dropoff = LocationPoint(
          latitude: 31.2690,
          longitude: 72.3180,
          address: 'House 22, Satellite Town, Jhang',
        );

        final initialRide = RideModel(
          id: 'ride_cancel_test_1',
          riderId: 'rider_cancel_test_1',
          status: RideStatus.requested,
          pickup: pickup,
          dropoff: dropoff,
          offeredFare: 280.0,
          suggestedFare: 280.0,
          distanceKm: 3.4,
          durationMin: 8.0,
          commissionAmount: 5.6,
          pin: '4821',
          createdAt: DateTime.now(),
        );
        await FirestoreRideService().createRide(initialRide);

        final rideProv = RideProvider(initialRide: initialRide);
        final viewModel = RiderViewModel();

        expect(rideProv.currentRide, isNotNull);

        final activeRide = rideProv.currentRide!;
        await viewModel.restoreFromCancelledRide(activeRide);
        rideProv.cancelRide('Need to edit pickup or destination');

        // Active ride is cleared so UI exits the active ride sheet
        expect(rideProv.currentRide, isNull);
        expect(
          rideProv.lastCancellationReason,
          equals('Need to edit pickup or destination'),
        );
        expect(
          rideProv.rideHistory.any(
            (r) =>
                r.id == 'ride_cancel_test_1' &&
                r.status == RideStatus.cancelled,
          ),
          isTrue,
        );

        // RiderViewModel preserves pickup, dropoff, and fare (1 step back, not blank home)
        expect(
          viewModel.pickupLocation?.address,
          equals('Plot 14, Ayub Chowk, Jhang Sadar'),
        );
        expect(
          viewModel.dropoffLocation?.address,
          equals('House 22, Satellite Town, Jhang'),
        );
        expect(viewModel.fareController.text, equals('280'));
        viewModel.dispose();
        rideProv.dispose();
      },
    );
  });
}
