import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'firestore/firestore_user_service.dart';
import 'native/native_notification_service.dart';
import 'native/native_push_service.dart';
import 'push_notification_service.dart';

/// Registers this device for push and routes incoming messages via [NativePushService].
class FcmService {
  FcmService({
    FirestoreUserService? userService,
    NativeNotificationService? notificationService,
  })  : _users = userService ?? FirestoreUserService(),
        _notifications = notificationService ?? NativeNotificationService();

  final FirestoreUserService _users;
  final NativeNotificationService _notifications;

  StreamSubscription<PushNotificationPayload>? _eventSub;
  StreamSubscription<String>? _tokenRefreshSub;

  String? _userId;
  String? _token;

  /// Invoked when a message is tapped (app backgrounded or launched from it).
  void Function(PushNotificationPayload message)? onMessageOpened;

  /// True once a device token has been obtained and persisted.
  bool get isRegistered => _token != null;

  String? get token => _token;

  /// Registers this device and starts listening for foreground/opened push events.
  Future<bool> initialize({required String userId}) async {
    if (kIsWeb || userId.isEmpty || Firebase.apps.isEmpty) return false;

    _userId = userId;

    try {
      final push = NativePushService.instance;

      _token = await push.getToken();
      if (_token != null) {
        await _users.addFcmToken(userId, _token!);
        await PushNotificationService.instance.syncTokenToFirestore(_token!, userId: userId);
      }

      _tokenRefreshSub = push.onTokenRefresh.listen((fresh) {
        _token = fresh;
        final uid = _userId;
        if (uid != null) {
          unawaited(_users.addFcmToken(uid, fresh));
          unawaited(PushNotificationService.instance.syncTokenToFirestore(fresh, userId: uid));
        }
      });

      _eventSub = push.onNotificationEvent.listen((payload) {
        if (payload.event == 'opened') {
          onMessageOpened?.call(payload);
        } else {
          unawaited(_showForeground(payload));
        }
      });

      // App launched from a terminated state by tapping a notification.
      final initial = await push.getInitialNotification();
      if (initial != null) onMessageOpened?.call(initial);

      return _token != null;
    } catch (e) {
      debugPrint('[FcmService] initialize failed: $e');
      return false;
    }
  }

  /// Displays a message that arrived while the app was in the foreground.
  Future<void> _showForeground(PushNotificationPayload message) async {
    final type = message.data['type'];
    final isSos = type == 'SOS';
    final isRideRequest = type == 'NEW_RIDE_REQUEST' || type == 'RIDE_REQUEST';

    final isSharedOffer = message.data['isShared']?.toString() == 'true' ||
        message.data['isPool']?.toString() == 'true';
    if (isSharedOffer && (isRideRequest || type == 'AVAILABLE_RIDE' || type == 'NEW_RIDE')) {
      final emptySeatsVal = message.data['emptySeats'];
      final bookedSeatsVal = message.data['bookedSeats'];
      final totalSeatsVal = message.data['totalSeats'];

      if (emptySeatsVal != null) {
        final emptySeats = int.tryParse(emptySeatsVal.toString());
        if (emptySeats != null && emptySeats <= 0) {
          debugPrint('[FcmService] Suppressing notification for ride with 0 empty seats.');
          return;
        }
      }
      if (bookedSeatsVal != null && totalSeatsVal != null) {
        final booked = int.tryParse(bookedSeatsVal.toString()) ?? 0;
        final total = int.tryParse(totalSeatsVal.toString()) ?? 4;
        if (booked >= total) {
          debugPrint('[FcmService] Suppressing notification for fully booked ride ($booked/$total).');
          return;
        }
      }
    }

    await _notifications.showNotification(
      id: message.messageId?.hashCode ??
          DateTime.now().millisecondsSinceEpoch.remainder(1 << 31),
      title: message.title ?? (isSos ? '🚨 EMERGENCY SOS' : 'SwiftRide'),
      body: message.body ?? '',
      channelId: isSos
          ? 'swiftride_emergency'
          : (isRideRequest ? 'swift_ride_dispatch' : 'swiftride_alerts'),
      payload: jsonEncode(message.data),
    );
  }

  /// Unregisters this device, e.g. on sign-out.
  Future<void> unregister() async {
    final uid = _userId;
    final current = _token;

    await _eventSub?.cancel();
    await _tokenRefreshSub?.cancel();
    _eventSub = null;
    _tokenRefreshSub = null;

    try {
      if (uid != null && current != null) {
        await _users.removeFcmToken(uid, current);
      }
      await NativePushService.instance.deleteToken();
    } catch (e) {
      debugPrint('[FcmService] unregister failed: $e');
    }

    _userId = null;
    _token = null;
  }

  void dispose() {
    _eventSub?.cancel();
    _tokenRefreshSub?.cancel();
  }
}
