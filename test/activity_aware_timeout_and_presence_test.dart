import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/network/network_connectivity_service.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/presentation/common/counterparty_presence_banner.dart';
import 'package:swiftride/presentation/driver/widgets/ride_offer_countdown_badge.dart';
import 'package:swiftride/services/native/cloud_functions_client.dart';
import 'package:swiftride/services/presence_service.dart';

void main() {
  tearDown(() {
    NetworkConnectivityService.instance.setTestConnectivityOverride(null);
  });

  test('PresenceService maps resumed->foreground, paused/detached->background, stop->offline', () async {
    final writes = <Map<String, dynamic>>[];
    final service = PresenceService.forTesting(
      writer: (uid, payload) async {
        writes.add({'uid': uid, ...payload});
      },
    );

    await service.startForUser('u_1', activeRideId: 'r_1');
    await service.onAppLifecycleChanged(AppLifecycleState.paused);
    await service.onAppLifecycleChanged(AppLifecycleState.detached);
    await service.onAppLifecycleChanged(AppLifecycleState.resumed);
    await service.stop();

    expect(
      writes.map((w) => w['state']).toList(),
      ['foreground', 'background', 'background', 'foreground', 'offline'],
    );
  });

  test('RideModel.effectiveExpiresAt extends on activity and clamps at maxExpiresAt', () {
    final t0 = DateTime.now();
    final ride = RideModel(
      id: 'r_lease',
      riderId: 'p1',
      pickup: const LocationPoint(latitude: 31.27, longitude: 72.33, address: 'A'),
      dropoff: const LocationPoint(latitude: 31.29, longitude: 72.35, address: 'B'),
      offeredFare: 100,
      suggestedFare: 100,
      distanceKm: 3.0,
      durationMin: 10.0,
      pin: '1234',
      status: RideStatus.requested,
      createdAt: t0,
      expiresAt: t0.add(const Duration(seconds: 180)),
      inactivityTimeoutSec: 180,
      lastDriverActivityAt: t0.add(const Duration(minutes: 14)),
      maxExpiresAt: t0.add(const Duration(minutes: 15)),
    );

    expect(ride.effectiveExpiresAt, t0.add(const Duration(minutes: 15)));
  });

  test('CloudFunctionsClient fails fast when NetworkConnectivityService reports offline', () async {
    NetworkConnectivityService.instance.setTestConnectivityOverride(false);
    var transportCalled = false;
    final client = CloudFunctionsClient.forTesting(
      idTokenProvider: () async => 'tok',
      appCheckTokenProvider: () async => null,
      transport: (uri, headers, body, timeout) async {
        transportCalled = true;
        return const CloudFunctionsHttpResponse(statusCode: 200, body: '{}');
      },
    );

    await expectLater(
      () => client.call<Map<String, dynamic>>('submitOffer', {'rideId': 'r1'}),
      throwsA(
        isA<AppFunctionException>()
            .having((e) => e.code, 'code', 'unavailable')
            .having((e) => e.details?.toString(), 'details', 'phase=connectivity_preflight'),
      ),
    );
    expect(transportCalled, isFalse);
  });

  testWidgets('RideOfferCountdownBadge pauses expiration while isPaused is true', (tester) async {
    var expired = false;
    final ride = RideModel(
      id: 'r_pause',
      riderId: 'p1',
      pickup: const LocationPoint(latitude: 31.27, longitude: 72.33, address: 'A'),
      dropoff: const LocationPoint(latitude: 31.29, longitude: 72.35, address: 'B'),
      offeredFare: 100,
      suggestedFare: 100,
      distanceKm: 3.0,
      durationMin: 10.0,
      pin: '1234',
      status: RideStatus.requested,
      createdAt: DateTime.now().subtract(const Duration(seconds: 200)),
      expiresAt: DateTime.now().subtract(const Duration(seconds: 5)),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RideOfferCountdownBadge(
            ride: ride,
            isPaused: true,
            onExpired: () => expired = true,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(expired, isFalse);
  });

  testWidgets('CounterpartyPresenceBanner shows non-blocking nudge when offline >= 2 min', (tester) async {
    final controller = StreamController<DevicePresenceSnapshot>();
    addTearDown(controller.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CounterpartyPresenceBanner(
            counterpartyUid: 'driver_1',
            counterpartyLabel: 'Captain',
            presenceStream: controller.stream,
            onCallPressed: () {},
            onCancelPressed: () {},
          ),
        ),
      ),
    );

    controller.add(
      DevicePresenceSnapshot(
        state: DevicePresenceState.offline,
        lastActiveAtMs: DateTime.now()
            .subtract(const Duration(minutes: 3))
            .millisecondsSinceEpoch,
      ),
    );
    await tester.pump();

    expect(
      find.text('Captain appears offline or inactive — Call or Cancel?'),
      findsOneWidget,
    );
    expect(find.text('Call'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
  });

  testWidgets('CounterpartyPresenceBanner triggers on abrupt disconnect (foreground with stale lastActiveAt > 2 min)', (tester) async {
    final controller = StreamController<DevicePresenceSnapshot>();
    addTearDown(controller.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CounterpartyPresenceBanner(
            counterpartyUid: 'driver_1',
            counterpartyLabel: 'Captain',
            presenceStream: controller.stream,
          ),
        ),
      ),
    );

    controller.add(
      DevicePresenceSnapshot(
        state: DevicePresenceState.foreground,
        lastActiveAtMs: DateTime.now()
            .subtract(const Duration(minutes: 3))
            .millisecondsSinceEpoch,
      ),
    );
    await tester.pump();

    expect(
      find.text('Captain appears offline or inactive — Call or Cancel?'),
      findsOneWidget,
    );
  });

  test('NetworkConnectivityService.isDefinitelyOffline does not block slow 2G/3G links on TimeoutException', () async {
    final slowService = NetworkConnectivityService(
      probe: () => Future<bool>.delayed(const Duration(seconds: 5), () => true),
    );
    expect(await slowService.isDefinitelyOffline(), isFalse);
  });
}
