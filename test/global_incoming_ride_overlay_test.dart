import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/routing/app_router.dart';
import 'package:swiftride/core/theme/app_theme.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/presentation/driver/widgets/global_incoming_ride_overlay.dart';
import 'package:swiftride/presentation/driver/widgets/ride_offer_countdown_badge.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/services/firestore/firestore_ride_service.dart';
import 'package:swiftride/services/ride_dispatch_service.dart';

class _TestAuthProvider extends AuthProvider {
  _TestAuthProvider({UserRole role = UserRole.passenger, String uid = 'driver_1'})
      : super(
          initialUser: AppUser(
            id: uid,
            fullName: 'Captain Ali',
            phone: '+923001234567',
            email: 'ali@example.com',
            role: UserRole.both,
            createdAt: DateTime.now(),
          ),
          initialRole: role,
        );

  @override
  bool get isAuthenticated => true;
}

class _TestDriverProvider extends DriverProvider {
  _TestDriverProvider({bool isOnline = true})
      : super(
          initialProfile: DriverProfile(
            userId: 'driver_1',
            licenseNumber: 'LHR-1234',
            subscriptionExpiresAt: DateTime.now().add(const Duration(days: 30)),
            createdAt: DateTime.now(),
            isOnline: isOnline,
            cnicStatus: 'verified',
            vehicle: const VehicleInfo(
              type: 'bike',
              make: 'Honda',
              model: 'CD 70',
              year: 2022,
              plate: 'JGB-292',
              color: 'Red',
            ),
          ),
        );
}

class _FakeAcceptDispatchService extends RideDispatchService {
  _FakeAcceptDispatchService({super.rideService});
  int acceptCalls = 0;

  @override
  Future<RideAcceptOutcome> acceptRide({
    required String rideId,
    required String driverName,
    required String vehicleInfo,
    double? acceptedFare,
    String? fallbackDemoDriverId,
    String? expectedPhone,
    void Function(bool)? onRequiresReauth,
    int? clockOffsetMs,
  }) async {
    acceptCalls++;
    return RideAcceptOutcome.accepted;
  }
}

RideModel _makeIncomingRide({
  String id = 'ride_global_1',
  String riderId = 'passenger_2',
  double fare = 110,
  RideStatus status = RideStatus.requested,
}) {
  return RideModel(
    id: id,
    riderId: riderId,
    pickup: const LocationPoint(latitude: 31.2785, longitude: 72.3317, address: 'City Center'),
    dropoff: const LocationPoint(latitude: 31.2985, longitude: 72.3517, address: 'Aspire College'),
    vehicleType: 'bike',
    offeredFare: fare,
    suggestedFare: fare,
    distanceKm: 4.2,
    durationMin: 12,
    pin: '1234',
    status: status,
    createdAt: DateTime.now(),
    expiresAt: DateTime.now().add(const Duration(seconds: 120)),
  );
}

Widget _buildHarness({
  required AuthProvider auth,
  required DriverProvider driver,
  required RideProvider ride,
  Brightness brightness = Brightness.dark,
  Size size = const Size(360, 800),
  EdgeInsets viewInsets = EdgeInsets.zero,
  Widget? screen,
}) {
  return MediaQuery(
    key: UniqueKey(),
    data: MediaQueryData(size: size, viewInsets: viewInsets),
    child: CustomMultiProvider(
      providers: [
        (child) => CustomChangeNotifierProvider<AuthProvider>(notifier: auth, child: child),
        (child) => CustomChangeNotifierProvider<DriverProvider>(notifier: driver, child: child),
        (child) => CustomChangeNotifierProvider<RideProvider>(notifier: ride, child: child),
        (child) => CustomChangeNotifierProvider<LocationProvider>(
              notifier: LocationProvider(),
              child: child,
            ),
      ],
      child: MaterialApp(
        navigatorKey: AppRouter.navigatorKey,
        theme: brightness == Brightness.dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        builder: (context, child) {
          return Stack(
            children: [
              ?child,
              const GlobalIncomingRideOverlay(),
            ],
          );
        },
        home: screen ?? const Scaffold(body: Center(child: Text('Passenger Screen'))),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    MainShellScreen.isDriverCockpitVisible.value = false;
    MainShellScreen.requestedDriverTab.value = null;
  });

  testWidgets('renders over Passenger/pushed route when online driver has eligible request', (tester) async {
    final firestore = FirestoreRideService();
    final dispatch = _FakeAcceptDispatchService(rideService: firestore);
    final rideProv = RideProvider(firestore: firestore, dispatchService: dispatch);
    final req = _makeIncomingRide(id: 'ride_test_1');
    firestore.putMemoryRide(req);
    addTearDown(() {
      firestore.putMemoryRide(req.copyWith(status: RideStatus.cancelled));
      rideProv.dispose();
    });
    rideProv.putAvailableRidesForTesting([req]);

    final auth = _TestAuthProvider(role: UserRole.passenger);
    final driver = _TestDriverProvider(isOnline: true);

    await tester.pumpWidget(_buildHarness(auth: auth, driver: driver, ride: rideProv));
    await tester.pump();

    expect(find.textContaining('Accept'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    expect(find.textContaining('Aspire College'), findsOneWidget);
  });

  testWidgets('hides when offline, self-ride, admin, active trip, or Cockpit visible', (tester) async {
    final firestore = FirestoreRideService();
    final rideProv = RideProvider(firestore: firestore);
    final req = _makeIncomingRide(id: 'ride_test_2');
    firestore.putMemoryRide(req);
    addTearDown(() {
      firestore.putMemoryRide(req.copyWith(status: RideStatus.cancelled));
      rideProv.dispose();
    });
    rideProv.putAvailableRidesForTesting([req]);

    // 1. Offline
    await tester.pumpWidget(_buildHarness(
      auth: _TestAuthProvider(role: UserRole.passenger),
      driver: _TestDriverProvider(isOnline: false),
      ride: rideProv,
    ));
    await tester.pump();
    expect(find.text('Skip'), findsNothing);

    // 2. Self-ride
    final selfReq = _makeIncomingRide(id: 'ride_test_2', riderId: 'driver_1');
    firestore.putMemoryRide(selfReq);
    rideProv.putAvailableRidesForTesting([selfReq]);
    await tester.pumpWidget(_buildHarness(
      auth: _TestAuthProvider(role: UserRole.passenger, uid: 'driver_1'),
      driver: _TestDriverProvider(isOnline: true),
      ride: rideProv,
    ));
    await tester.pump();
    expect(find.text('Skip'), findsNothing);

    // 3. Cockpit already visible (no duplicate card)
    firestore.putMemoryRide(req);
    rideProv.putAvailableRidesForTesting([req]);
    MainShellScreen.isDriverCockpitVisible.value = true;
    await tester.pumpWidget(_buildHarness(
      auth: _TestAuthProvider(role: UserRole.driver),
      driver: _TestDriverProvider(isOnline: true),
      ride: rideProv,
    ));
    await tester.pump();
    expect(find.text('Skip'), findsNothing);

    // 4. Admin mode
    MainShellScreen.isDriverCockpitVisible.value = false;
    await tester.pumpWidget(_buildHarness(
      auth: _TestAuthProvider(role: UserRole.admin),
      driver: _TestDriverProvider(isOnline: true),
      ride: rideProv,
    ));
    await tester.pump();
    expect(find.text('Skip'), findsNothing);
  });

  testWidgets('Accept switches to driver mode + Cockpit tab, Skip keeps Passenger mode and isOnline', (tester) async {
    final firestore = FirestoreRideService();
    final dispatch = _FakeAcceptDispatchService(rideService: firestore);
    final rideProv = RideProvider(firestore: firestore, dispatchService: dispatch);
    final req = _makeIncomingRide(id: 'ride_test_3a');
    firestore.putMemoryRide(req);
    addTearDown(() {
      firestore.putMemoryRide(req.copyWith(status: RideStatus.cancelled));
      rideProv.dispose();
    });
    rideProv.putAvailableRidesForTesting([req]);

    final auth = _TestAuthProvider(role: UserRole.passenger);
    final driver = _TestDriverProvider(isOnline: true);

    await tester.pumpWidget(_buildHarness(auth: auth, driver: driver, ride: rideProv));
    await tester.pump();

    // Tap Skip first -> stays in passenger mode & online
    await tester.tap(find.text('Skip'));
    await tester.pump();
    expect(auth.activeRole, UserRole.passenger);
    expect(driver.isOnline, isTrue);

    // Add a second ride and tap Accept -> switches to driver + Cockpit tab 0
    final req2 = _makeIncomingRide(id: 'ride_test_3b', fare: 140);
    firestore.putMemoryRide(req2);
    addTearDown(() => firestore.putMemoryRide(req2.copyWith(status: RideStatus.cancelled)));
    rideProv.putAvailableRidesForTesting([req2]);
    await tester.pump();

    await tester.tap(find.textContaining('Accept'));
    await tester.pumpAndSettle();

    expect(dispatch.acceptCalls, 1);
    expect(auth.activeRole, UserRole.driver);
    expect(MainShellScreen.requestedDriverTab.value, 0);
  });

  testWidgets('expanding pauses countdown and renders overflow-free at 320x568 with keyboard', (tester) async {
    final firestore = FirestoreRideService();
    final rideProv = RideProvider(firestore: firestore);
    final req = _makeIncomingRide(id: 'ride_test_4');
    firestore.putMemoryRide(req);
    addTearDown(() {
      firestore.putMemoryRide(req.copyWith(status: RideStatus.cancelled));
      rideProv.dispose();
    });
    rideProv.putAvailableRidesForTesting([req]);

    await tester.pumpWidget(_buildHarness(
      auth: _TestAuthProvider(role: UserRole.passenger),
      driver: _TestDriverProvider(isOnline: true),
      ride: rideProv,
      size: const Size(320, 568),
      viewInsets: const EdgeInsets.only(bottom: 240),
      brightness: Brightness.light,
    ));
    await tester.pump();

    await tester.tap(find.textContaining('Bike'));
    await tester.pump();

    final badge = tester.widget<RideOfferCountdownBadge>(
      find.byType(RideOfferCountdownBadge),
    );
    expect(badge.isPaused, isTrue);
    expect(find.text('Custom'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'drag-down expands overlay, swipe-up tucks to pill, and active-trip gate only hides when driverId == currentUid',
      (tester) async {
    final auth = _TestAuthProvider(role: UserRole.passenger, uid: 'driver_1');
    final driver = _TestDriverProvider(isOnline: true);
    final firestore = FirestoreRideService();
    final dispatch = _FakeAcceptDispatchService(rideService: firestore);
    final ride = RideProvider(firestore: firestore, dispatchService: dispatch);
    final incoming = _makeIncomingRide(id: 'ride_drag_1');
    firestore.putMemoryRide(incoming);
    addTearDown(() {
      firestore.putMemoryRide(incoming.copyWith(status: RideStatus.cancelled));
      ride.dispose();
    });
    ride.putAvailableRidesForTesting([incoming]);

    // Active ride where current user is a Passenger (driverId != currentUid) should NOT hide overlay.
    ride.setCurrentRideForTesting(
      _makeIncomingRide(
        id: 'passenger_trip_1',
        riderId: 'driver_1',
        status: RideStatus.accepted,
      ).copyWith(driverId: 'other_driver_99'),
    );

    await tester.pumpWidget(
      _buildHarness(auth: auth, driver: driver, ride: ride),
    );
    await tester.pump();
    expect(find.text('Accept PKR 110'), findsOneWidget);

    // Drag down on overlay to expand details.
    await tester.fling(
      find.text('Accept PKR 110'),
      const Offset(0, 100),
      600,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Pickup:'), findsOneWidget);

    // Swipe up on overlay to tuck into compact pill.
    await tester.fling(
      find.text('Accept PKR 110'),
      const Offset(0, -100),
      600,
    );
    await tester.pumpAndSettle();
    expect(find.text('Accept PKR 110'), findsNothing);
    expect(find.textContaining('1 Request'), findsOneWidget);

    // Active ride where current user IS the driver (driverId == currentUid) hides overlay.
    ride.setCurrentRideForTesting(
      _makeIncomingRide(
        id: 'driver_trip_1',
        riderId: 'passenger_2',
        status: RideStatus.accepted,
      ).copyWith(driverId: 'driver_1'),
    );
    await tester.pump();
    expect(find.textContaining('1 Request'), findsNothing);
    expect(find.text('Accept PKR 110'), findsNothing);
  });
}
