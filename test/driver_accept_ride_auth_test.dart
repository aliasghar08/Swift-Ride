import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' hide AuthProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/services/auth_service.dart';
import 'package:swiftride/services/firestore/firestore_ride_service.dart';
import 'package:swiftride/services/native/cloud_functions_client.dart';
import 'package:swiftride/services/ride_dispatch_service.dart';

class _FakeUser implements User {
  @override
  final String uid;
  @override
  final String? phoneNumber;
  @override
  final String? email;

  int forceRefreshCalls = 0;

  _FakeUser({
    required this.uid,
    this.phoneNumber,
    this.email,
  });

  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async {
    if (forceRefresh) {
      forceRefreshCalls++;
      return 'refreshed_token_$forceRefreshCalls';
    }
    return 'cached_token_abc';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFirebaseAuth implements FirebaseAuth {
  User? _currentUser;
  final Stream<User?> _authStream;

  _FakeFirebaseAuth({
    User? initialUser,
    Stream<User?>? authStream,
  })  : _currentUser = initialUser,
        _authStream = authStream ?? const Stream<User?>.empty();

  @override
  User? get currentUser => _currentUser;

  set currentUser(User? user) => _currentUser = user;

  @override
  Stream<User?> authStateChanges() => _authStream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Driver Cockpit Auth Hydration & Accept Ride', () {
    test(
      'cold-start race: currentUser null initially, emits User 200ms later -> hydrates & accepts cleanly',
      () async {
        final controller = StreamController<User?>.broadcast();
        final fakeAuth = _FakeFirebaseAuth(
          initialUser: null,
          authStream: controller.stream,
        );
        final hydratedUser = _FakeUser(
          uid: 'drv_cold_start',
          phoneNumber: '+923001112233',
        );

        Future.delayed(const Duration(milliseconds: 200), () {
          fakeAuth.currentUser = hydratedUser;
          controller.add(hydratedUser);
        });

        final user = await AuthService.ensureAuthenticatedUser(
          expectedUid: 'drv_cold_start',
          actionLabel: 'accept rides',
          authOverride: fakeAuth,
        );

        expect(user.uid, equals('drv_cold_start'));
        expect(hydratedUser.forceRefreshCalls, equals(1));

        // Verify RideProvider.acceptRideAtomically succeeds cleanly
        final firestore = FirestoreRideService();
        final ride = RideModel(
          id: 'ride_cold_accept',
          riderId: 'passenger_1',
          status: RideStatus.requested,
          pickup: const LocationPoint(
            latitude: 31.5204,
            longitude: 74.3587,
            address: 'Pickup',
          ),
          dropoff: const LocationPoint(
            latitude: 31.5497,
            longitude: 74.3436,
            address: 'Dropoff',
          ),
          offeredFare: 80,
          suggestedFare: 80,
          distanceKm: 2.0,
          durationMin: 6.0,
          pin: '1234',
          createdAt: DateTime.now(),
        );
        firestore.putMemoryRide(ride);

        final rideProv = RideProvider(
          firestore: firestore,
          dispatchService: RideDispatchService(rideService: firestore),
          initialRide: ride,
        );
        final outcome = await rideProv.acceptRideAtomically(
          rideId: ride.id,
          driver: DriverProfile(
            userId: user.uid,
            licenseNumber: 'LHR-123',
            subscriptionExpiresAt: DateTime.now().add(const Duration(days: 30)),
            createdAt: DateTime.now(),
            vehicle: const VehicleInfo(
              make: 'Suzuki',
              model: 'Alto',
              year: 2022,
              plate: 'LEA-1234',
              color: 'White',
            ),
            cnicStatus: 'verified',
          ),
          driverName: 'Captain Ali',
          acceptedFare: 80,
        );

        expect(outcome, equals(RideAcceptOutcome.accepted));
        expect(rideProv.currentRide?.status, equals(RideStatus.accepted));
        await controller.close();
      },
    );

    test(
      'Google/Apple signed-in driver (phoneNumber == null) hydrates & force-refreshes token without requiring phoneNumber',
      () async {
        final googleDriver = _FakeUser(
          uid: 'drv_google_uid',
          phoneNumber: null,
          email: 'captain.google@swiftride.pk',
        );
        final fakeAuth = _FakeFirebaseAuth(initialUser: googleDriver);

        final user = await AuthService.ensureAuthenticatedUser(
          phoneNumber: null,
          expectedUid: 'drv_google_uid',
          actionLabel: 'accept rides',
          authOverride: fakeAuth,
        );

        expect(user.uid, equals('drv_google_uid'));
        expect(user.phoneNumber, isNull);
        expect(googleDriver.forceRefreshCalls, equals(1));
      },
    );

    test(
      'split-brain stale cache (currentUser == null) marks requiresReauth = true and clears on sign-in',
      () async {
        final fakeAuth = _FakeFirebaseAuth(initialUser: null);
        final authProv = AuthProvider(
          initialUser: AppUser(
            id: 'cached_drv_uid',
            fullName: 'Cached Driver',
            phone: '+923009998877',
            role: UserRole.driver,
            createdAt: DateTime.now(),
          ),
        );

        expect(authProv.requiresReauth, isFalse);

        await expectLater(
          () => AuthService.ensureAuthenticatedUser(
            expectedUid: authProv.currentUser.id,
            actionLabel: 'accept rides',
            onRequiresReauth: authProv.markRequiresReauth,
            authOverride: fakeAuth,
          ),
          throwsA(
            isA<AuthSessionRequiredException>().having(
              (e) => e.message,
              'message',
              'Sign in required to accept rides.',
            ),
          ),
        );

        expect(authProv.requiresReauth, isTrue);
        expect(authProv.isAuthenticated, isFalse);

        // User signs in -> next ensureAuthenticatedUser clears requiresReauth
        final signedInUser = _FakeUser(uid: 'cached_drv_uid');
        fakeAuth.currentUser = signedInUser;
        final hydrated = await AuthService.ensureAuthenticatedUser(
          expectedUid: authProv.currentUser.id,
          actionLabel: 'accept rides',
          onRequiresReauth: authProv.markRequiresReauth,
          authOverride: fakeAuth,
        );
        expect(hydrated.uid, equals('cached_drv_uid'));
        expect(authProv.requiresReauth, isFalse);
      },
    );

    test(
      'sanitizeAcceptErrorMessage surfaces real server reason instead of generic fallback',
      () {
        const err = AppFunctionException(
          code: 'failed-precondition',
          message: 'Please select an active vehicle in My Garage before submitting offers.',
        );
        expect(
          RideDispatchService.sanitizeAcceptErrorMessage(err),
          equals('Please select an active vehicle in My Garage before submitting offers.'),
        );

        const timeoutErr = AppFunctionException(
          code: 'deadline-exceeded',
          message: 'timed out',
        );
        expect(
          RideDispatchService.sanitizeAcceptErrorMessage(timeoutErr),
          contains('Connection timed out'),
        );
      },
    );
  });
}
