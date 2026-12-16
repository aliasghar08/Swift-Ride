import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/routing/app_router.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/services/push_notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PushNotificationService', () {
    test('singleton instance is non-null and holds valid web VAPID key', () {
      final service = PushNotificationService.instance;
      expect(service, isNotNull);
      expect(
        PushNotificationService.webVapidKey,
        'BIkT-JAqg_eWAUN0U_CVemQ3GmTWuLrrdO6KRmZ1pPLQrAoFqJErAIu4L6HS97dVR25FStVLuEItda4xUXnzndk',
      );
    });

    test('initialize runs safely when Firebase is uninitialized in test environment', () async {
      final service = PushNotificationService.instance;
      // Should not throw
      await service.initialize(onNotificationTap: (data) {});
      expect(service, isNotNull);
    });

    test('removeCurrentTokenOnLogout runs safely without active session', () async {
      final service = PushNotificationService.instance;
      // Should not throw
      await service.removeCurrentTokenOnLogout();
      expect(service, isNotNull);
    });

    test('ensurePermissionAndSyncToken runs safely when Firebase is uninitialized', () async {
      final service = PushNotificationService.instance;
      final ok = await service.ensurePermissionAndSyncToken(userId: 'drv_test');
      expect(ok, isFalse);
    });

    test('AppRouter.handleNotificationTap routes dispatch payloads gracefully', () {
      final testPayloads = [
        {'type': 'NEW_RIDE_REQUEST', 'rideId': 'r1'},
        {'type': 'COUNTER_OFFER', 'rideId': 'r2'},
        {'type': 'OFFER_ACCEPTED', 'rideId': 'r3'},
        {'type': 'DRIVER_ARRIVED', 'rideId': 'r4'},
        {'type': 'SAFETY_ALERT', 'rideId': 'r5'},
        {'type': 'SOS', 'rideId': 'r6'},
      ];

      for (final payload in testPayloads) {
        expect(() => AppRouter.handleNotificationTap(payload), returnsNormally);
      }
    });

    testWidgets('AppRouter.handleNotificationTap switches activeRole to driver on NEW_RIDE_REQUEST', (tester) async {
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'u_driver_tap',
          phone: '+923001234567',
          fullName: 'Captain Tap',
          role: UserRole.both,
          createdAt: DateTime(2026, 1, 1),
        ),
        initialRole: UserRole.rider,
      );

      await tester.pumpWidget(
        CustomChangeNotifierProvider<AuthProvider>(
          notifier: authProv,
          child: MaterialApp(
            navigatorKey: AppRouter.navigatorKey,
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        ),
      );

      expect(authProv.activeRole, UserRole.rider);
      AppRouter.handleNotificationTap({'type': 'NEW_RIDE_REQUEST', 'rideId': 'ride_tap_1'});
      await tester.pump();
      expect(authProv.activeRole, UserRole.driver);
    });
  });
}
