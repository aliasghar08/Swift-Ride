import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'native/native_push_service.dart';

class PushNotificationService {
  PushNotificationService._();
  static final PushNotificationService instance = PushNotificationService._();

  static const String webVapidKey =
      'BIkT-JAqg_eWAUN0U_CVemQ3GmTWuLrrdO6KRmZ1pPLQrAoFqJErAIu4L6HS97dVR25FStVLuEItda4xUXnzndk';

  NativePushService get _push => NativePushService.instance;
  FirebaseFirestore get _db => FirebaseFirestore.instance;

  StreamSubscription<PushNotificationPayload>? _eventSub;
  StreamSubscription<String>? _tokenRefreshSub;
  bool _initialized = false;

  Future<void> initialize({
    required void Function(Map<String, dynamic> data) onNotificationTap,
  }) async {
    if (Firebase.apps.isEmpty) {
      debugPrint('[PushNotificationService] Firebase uninitialized; skipping setup.');
      return;
    }
    if (_initialized) {
      await ensurePermissionAndSyncToken();
      return;
    }
    _initialized = true;

    try {
      // 1. Request OS permission (iOS & Android 13+)
      final granted = await _push.requestPermission();
      if (!granted) {
        debugPrint('Push notifications denied by user.');
        return;
      }

      // 2. Fetch & sync current token
      final token = await _push.getToken();
      if (token != null) {
        await syncTokenToFirestore(token);
      }

      // 3. Listen for token rotations
      _tokenRefreshSub = _push.onTokenRefresh.listen(syncTokenToFirestore);

      // 4. Foreground & tap events
      _eventSub = _push.onNotificationEvent.listen((payload) {
        if (payload.event == 'opened') {
          onNotificationTap(payload.data);
        } else {
          debugPrint(
            'Foreground FCM: ${payload.title} | type=${payload.data['type']}',
          );
        }
      });

      // 5. Handle tap when app was terminated
      final initialMessage = await _push.getInitialNotification();
      if (initialMessage != null) {
        onNotificationTap(initialMessage.data);
      }
    } catch (e) {
      debugPrint('[PushNotificationService] initialize notice: $e');
    }
  }

  /// Requests notification permission (if needed) and syncs the active FCM
  /// token to both `users/{uid}` and `drivers/{uid}`. Safe to call on role
  /// switch to Driver Mode or when toggling Online.
  Future<bool> ensurePermissionAndSyncToken({String? userId}) async {
    if (Firebase.apps.isEmpty) return false;
    try {
      final granted = await _push.requestPermission();
      if (!granted) return false;
      final token = await _push.getToken();
      if (token == null || token.isEmpty) return false;
      await syncTokenToFirestore(token, userId: userId);
      return true;
    } catch (e) {
      debugPrint('[PushNotificationService] ensurePermissionAndSyncToken notice: $e');
      return false;
    }
  }

  Future<void> syncTokenToFirestore(String token, {String? userId}) async {
    try {
      if (Firebase.apps.isEmpty || token.isEmpty) return;
      final uid = (userId != null && userId.isNotEmpty)
          ? userId
          : FirebaseAuth.instance.currentUser?.uid;
      if (uid == null || uid.isEmpty) return;

      final payload = {
        'fcmToken': token,
        'fcmTokens': FieldValue.arrayUnion([token]),
        'lastTokenUpdatedAt': FieldValue.serverTimestamp(),
        'platform': defaultTargetPlatform.name,
      };

      // Update both user profile and driver profile (if active driver)
      await _db.collection('users').doc(uid).set(payload, SetOptions(merge: true));
      final driverRef = _db.collection('drivers').doc(uid);
      DocumentSnapshot<Map<String, dynamic>>? driverSnap;
      try {
        driverSnap = await driverRef.get();
      } catch (_) {}
      if (driverSnap != null && driverSnap.exists) {
        await driverRef.update(payload).catchError((_) {});
      }
    } catch (e) {
      debugPrint('[PushNotificationService] syncTokenToFirestore notice: $e');
    }
  }

  Future<void> removeCurrentTokenOnLogout() async {
    try {
      if (Firebase.apps.isEmpty) return;
      final uid = FirebaseAuth.instance.currentUser?.uid;
      final token = await _push.getToken();

      if (uid != null && uid.isNotEmpty && token != null) {
        await _db.collection('users').doc(uid).update({
          'fcmTokens': FieldValue.arrayRemove([token]),
        }).catchError((_) {});

        final driverRef = _db.collection('drivers').doc(uid);
        DocumentSnapshot<Map<String, dynamic>>? driverSnap;
        try {
          driverSnap = await driverRef.get();
        } catch (_) {}
        if (driverSnap != null && driverSnap.exists) {
          await driverRef.update({
            'fcmTokens': FieldValue.arrayRemove([token]),
          }).catchError((_) {});
        }
      }
      await _push.deleteToken();
    } catch (e) {
      debugPrint('[PushNotificationService] removeCurrentTokenOnLogout notice: $e');
    }
  }

  void dispose() {
    _eventSub?.cancel();
    _tokenRefreshSub?.cancel();
    _initialized = false;
  }
}
