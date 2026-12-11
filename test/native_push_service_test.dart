import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/services/native/native_push_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NativePushService Unit Tests', () {
    test('parseInitialNotification returns null on null or empty map', () {
      expect(NativePushService.parseInitialNotification(null), isNull);
      expect(NativePushService.parseInitialNotification({}), isNull);
    });

    test('parseInitialNotification parses ride dispatch cold-start payload', () {
      final parsed = NativePushService.parseInitialNotification({
        'title': 'New Ride Request',
        'body': 'Jhang Sadar -> Superior College',
        'messageId': 'msg_101',
        'data': {
          'type': 'NEW_RIDE_REQUEST',
          'rideId': 'ride_999',
        },
      });

      expect(parsed, isNotNull);
      expect(parsed!.event, 'opened');
      expect(parsed.title, 'New Ride Request');
      expect(parsed.body, 'Jhang Sadar -> Superior College');
      expect(parsed.messageId, 'msg_101');
      expect(parsed.data['type'], 'NEW_RIDE_REQUEST');
      expect(parsed.data['rideId'], 'ride_999');
    });

    test('ingestRawEvent dispatches token_refresh and foreground/opened notification events', () async {
      final push = NativePushService.instance;
      final refreshedTokens = <String>[];
      final events = <PushNotificationPayload>[];

      final tokenSub = push.onTokenRefresh.listen(refreshedTokens.add);
      final eventSub = push.onNotificationEvent.listen(events.add);

      push.ingestRawEvent({
        'event': 'token_refresh',
        'token': 'fcm_tok_xyz',
      });
      push.ingestRawEvent({
        'event': 'foreground',
        'messageId': 'm1',
        'title': 'SwiftRide',
        'body': 'Captain arrived',
        'data': {'type': 'DRIVER_ARRIVED', 'rideId': 'r1'},
      });
      push.ingestRawEvent({
        'event': 'opened',
        'messageId': 'm2',
        'title': 'New Ride Request',
        'body': 'Tap to view',
        'data': {'type': 'NEW_RIDE_REQUEST', 'rideId': 'r2'},
      });

      await Future<void>.delayed(Duration.zero);

      expect(refreshedTokens, ['fcm_tok_xyz']);
      expect(events.length, 2);
      expect(events[0].event, 'foreground');
      expect(events[0].data['type'], 'DRIVER_ARRIVED');
      expect(events[1].event, 'opened');
      expect(events[1].data['rideId'], 'r2');

      await tokenSub.cancel();
      await eventSub.cancel();
    });
  });
}
