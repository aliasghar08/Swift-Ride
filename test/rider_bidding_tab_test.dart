import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ai.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/routing/app_router.dart';
import 'package:swiftride/core/theme/theme_provider.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_offer_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/presentation/common/collapsible_route_sheet.dart';
import 'package:swiftride/presentation/rider/rider_bidding_tab.dart';
import 'package:swiftride/presentation/rider/rider_home_screen.dart';
import 'package:swiftride/providers/admin_provider.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/providers/safety_provider.dart';
import 'package:swiftride/services/firestore/firestore_ride_service.dart';

RideModel _makeRequestedRide({
  String id = 'ride_live_1',
  RideStatus status = RideStatus.requested,
  double offeredFare = 300,
}) {
  return RideModel(
    id: id,
    riderId: 'passenger_1',
    driverId: status == RideStatus.accepted ? 'driver_1' : null,
    status: status,
    pickup: const LocationPoint(
      latitude: 31.5204,
      longitude: 74.3587,
      address: 'Gulberg III, Lahore',
    ),
    dropoff: const LocationPoint(
      latitude: 31.5497,
      longitude: 74.3436,
      address: 'Packages Mall, Lahore',
    ),
    offeredFare: offeredFare,
    suggestedFare: offeredFare,
    distanceKm: 4.8,
    durationMin: 12.0,
    pin: '5228',
    createdAt: DateTime.now(),
    notifiedDriverCount: 4,
    dispatchTier: 1,
  );
}

Widget _wrapShell({
  required RideProvider rideProvider,
  required AuthProvider authProvider,
}) {
  return CustomChangeNotifierProvider<ThemeProvider>(
    notifier: ThemeProvider(),
    child: CustomChangeNotifierProvider<AuthProvider>(
      notifier: authProvider,
      child: CustomChangeNotifierProvider<RideProvider>(
        notifier: rideProvider,
        child: CustomChangeNotifierProvider<DriverProvider>(
          notifier: DriverProvider(),
          child: CustomChangeNotifierProvider<LocationProvider>(
            notifier: LocationProvider(),
            child: CustomChangeNotifierProvider<SafetyProvider>(
              notifier: SafetyProvider(),
              child: CustomChangeNotifierProvider<AdminProvider>(
                notifier: AdminProvider(),
                child: CustomChangeNotifierProvider<SafetyCheckProvider>(
                  notifier: SafetyCheckProvider(),
                  child: CustomChangeNotifierProvider<AiChatProvider>(
                    notifier: AiChatProvider(),
                    child: CustomChangeNotifierProvider<EarningsAdvisorProvider>(
                      notifier: EarningsAdvisorProvider(),
                      child: const MaterialApp(home: MainShellScreen()),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('RiderBiddingTab & MainShellScreen Live Bids Lifecycle', () {
    testWidgets(
      'auto-opens Live Bids on RideStatus.requested, renders zero CollapsibleRouteSheet on Map tab, and closes on accept or cancel',
      (tester) async {
        final firestore = FirestoreRideService();
        final ride = _makeRequestedRide();
        firestore.putMemoryRide(ride);

        final rideProv = RideProvider(
          firestore: firestore,
          initialRide: ride,
        );
        final authProv = AuthProvider(
          initialUser: AppUser(
            id: 'passenger_1',
            fullName: 'Sara Khan',
            phone: '+923001234567',
            role: UserRole.passenger,
            createdAt: DateTime.now(),
          ),
        );

        await tester.pumpWidget(_wrapShell(rideProvider: rideProv, authProvider: authProv));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Automatically opened dedicated Live Bids tab
        expect(find.byType(RiderBiddingTab), findsOneWidget);
        expect(find.text('Live Bids'), findsWidgets);
        expect(find.text('PIN 5228'), findsOneWidget);
        expect(find.byTooltip('Emergency SOS'), findsOneWidget);
        expect(find.text('Call'), findsNothing);
        expect(find.text('Chat'), findsNothing);
        expect(find.text('Share'), findsNothing);
        expect(find.text('Cancel Ride'), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, -120));
        await tester.pump();
        expect(find.text('Waiting for nearby captains to respond...'), findsOneWidget);

        // Switch to Ride (Map) tab -> zero CollapsibleRouteSheet / bidding card over map
        await tester.tap(find.text('Ride'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(RiderHomeScreen), findsOneWidget);
        expect(find.byType(CollapsibleRouteSheet), findsNothing);
        expect(find.textContaining('Live Bids Active'), findsOneWidget);

        // Deliver a real offer while Passenger is on the Ride (Map) tab -> auto-reopens Live Bids!
        final offer = RideOffer(
          id: 'offer_1',
          rideId: ride.id,
          driverId: 'driver_1',
          driverName: 'Captain Bilal',
          driverRating: 4.9,
          counterFare: 260,
          etaMinutes: 3,
          vehicleSummary: 'Suzuki Alto (LEA-1234)',
          status: 'PENDING',
          createdAt: DateTime.now(),
        );
        rideProv.handleIncomingOffers([offer]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(RiderBiddingTab), findsOneWidget);
        expect(find.text('Notified'), findsOneWidget);
        expect(find.text('Viewed'), findsOneWidget);
        expect(find.text('Offers'), findsOneWidget);
        await tester.drag(find.byType(ListView), const Offset(0, -300));
        await tester.pump();

        expect(find.text('Captain Bilal'), findsOneWidget);
        expect(find.text('Saves PKR 40'), findsOneWidget);
        expect(find.text('Accept PKR 260'), findsOneWidget);
        expect(find.text('Decline'), findsOneWidget);

        // Accept offer -> Live Bids closes and jumps to RiderHomeScreen with collapsed active card
        await tester.ensureVisible(find.text('Accept PKR 260'));
        await tester.pump();
        await tester.tap(find.text('Accept PKR 260'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.byType(RiderBiddingTab), findsNothing);
        expect(find.byType(RiderHomeScreen), findsOneWidget);
        expect(find.byType(CollapsibleRouteSheet), findsOneWidget);
        expect(find.textContaining('Driver En Route'), findsOneWidget);
      },
    );

    testWidgets('cancelling from Live Bids dock closes tab and returns to idle map',
        (tester) async {
      final firestore = FirestoreRideService();
      final ride = _makeRequestedRide(id: 'ride_cancel_tab');
      firestore.putMemoryRide(ride);

      final rideProv = RideProvider(
        firestore: firestore,
        initialRide: ride,
      );
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'passenger_1',
          fullName: 'Sara Khan',
          phone: '+923001234567',
          role: UserRole.passenger,
          createdAt: DateTime.now(),
        ),
      );

      await tester.pumpWidget(_wrapShell(rideProvider: rideProv, authProvider: authProv));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(RiderBiddingTab), findsOneWidget);

      await tester.tap(find.text('Cancel Ride'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(rideProv.currentRide, isNull);
      expect(find.byType(RiderBiddingTab), findsNothing);
      expect(find.byType(RiderHomeScreen), findsOneWidget);
    });

    testWidgets('displays live Drivers Viewed counter and increments idempotently',
        (tester) async {
      final firestore = FirestoreRideService();
      final ride = _makeRequestedRide(id: 'ride_viewed_counter');
      firestore.putMemoryRide(ride);

      final rideProv = RideProvider(
        firestore: firestore,
        initialRide: ride,
      );
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'passenger_1',
          fullName: 'Sara Khan',
          phone: '+923001234567',
          role: UserRole.passenger,
          createdAt: DateTime.now(),
        ),
      );

      await tester.pumpWidget(_wrapShell(rideProvider: rideProv, authProvider: authProv));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Waiting for captains to view request...'), findsOneWidget);

      // 1 captain views (and duplicate call is idempotent)
      await rideProv.recordRideViewed(ride.id, driverId: 'drv_1');
      await rideProv.recordRideViewed(ride.id, driverId: 'drv_1');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(rideProv.currentRide?.viewedDriverCount, equals(1));
      expect(find.textContaining('1 captain viewed your request'), findsOneWidget);

      // 2 more captains view -> 3 captains
      await rideProv.recordRideViewed(ride.id, driverId: 'drv_2');
      await rideProv.recordRideViewed(ride.id, driverId: 'drv_3');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(rideProv.currentRide?.viewedDriverCount, equals(3));
      expect(find.textContaining('3 captains viewed your request'), findsOneWidget);
    });

    for (final size in const [Size(320, 568), Size(360, 800)]) {
      for (final brightness in const [Brightness.dark, Brightness.light]) {
        testWidgets(
          'RiderBiddingTab renders cleanly with 0 overflows on ${size.width.toInt()}x${size.height.toInt()} (${brightness.name})',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);

            final firestore = FirestoreRideService();
            final ride = _makeRequestedRide(id: 'ride_resp_${size.width.toInt()}_${brightness.name}');
            firestore.putMemoryRide(ride);

            final rideProv = RideProvider(firestore: firestore, initialRide: ride);
            rideProv.handleIncomingOffers([
              RideOffer(
                id: 'offer_resp_1',
                rideId: ride.id,
                driverId: 'driver_1',
                driverName: 'Captain Bilal',
                driverRating: 4.9,
                counterFare: 260,
                etaMinutes: 3,
                vehicleSummary: 'Honda CD 70 • JGB-292',
                status: 'PENDING',
                createdAt: DateTime.now(),
              ),
            ]);

            final authProv = AuthProvider(
              initialUser: AppUser(
                id: 'passenger_1',
                fullName: 'Sara Khan',
                phone: '+923001234567',
                role: UserRole.passenger,
                createdAt: DateTime.now(),
              ),
            );

            await tester.pumpWidget(
              MaterialApp(
                theme: brightness == Brightness.dark ? ThemeData.dark() : ThemeData.light(),
                home: CustomChangeNotifierProvider<AuthProvider>(
                  notifier: authProv,
                  child: CustomChangeNotifierProvider<RideProvider>(
                    notifier: rideProv,
                    child: const RiderBiddingTab(),
                  ),
                ),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 250));
            await tester.scrollUntilVisible(
              find.text('Accept PKR 260'),
              150,
              scrollable: find.byType(Scrollable),
            );
            await tester.pump();

            expect(find.text('Accept PKR 260'), findsOneWidget);
            expect(find.text('Decline'), findsOneWidget);
            expect(find.text('Cancel Ride'), findsOneWidget);
            expect(find.text('Call'), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  });
}
