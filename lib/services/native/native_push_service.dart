import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'native_storage_service.dart';

/// Parsed push notification payload emitted by native Android/iOS FCM bridges.
class PushNotificationPayload {
  final String event; // 'foreground' | 'opened' | 'initial'
  final String? messageId;
  final String? title;
  final String? body;
  final Map<String, dynamic> data;

  const PushNotificationPayload({
    this.event = 'foreground',
    this.messageId,
    this.title,
    this.body,
    this.data = const {},
  });

  factory PushNotificationPayload.fromMap(Map<dynamic, dynamic> map) {
    final rawData = map['data'];
    final parsedData = rawData is Map
        ? rawData.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};

    return PushNotificationPayload(
      event: map['event']?.toString() ?? 'foreground',
      messageId: map['messageId']?.toString(),
      title: map['title']?.toString(),
      body: map['body']?.toString(),
      data: parsedData,
    );
  }
}

/// In-house native push notification bridge replacing `firebase_messaging`.
///
/// Communicates with `NativePushHandler.kt` / `SwiftRideMessagingService.kt`
/// on Android and `IosPushService.swift` on iOS over dedicated platform channels.
class NativePushService {
  NativePushService._internal();

  static final NativePushService instance = NativePushService._internal();

  static const MethodChannel _methodChannel = MethodChannel(
    'com.dartnexuslab.swiftride/push',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.dartnexuslab.swiftride/push_events',
  );

  final StreamController<String> _tokenRefreshController =
      StreamController<String>.broadcast();
  final StreamController<PushNotificationPayload> _notificationController =
      StreamController<PushNotificationPayload>.broadcast();

  StreamSubscription<dynamic>? _eventSub;

  bool get _isSupportedPlatform {
    if (kIsWeb || NativeStorageService.isTestEnvironment) return false;
    try {
      return Platform.isAndroid || Platform.isIOS;
    } catch (_) {
      return false;
    }
  }

  void _ensureListening() {
    if (_eventSub != null || !_isSupportedPlatform) return;
    _eventSub = _eventChannel.receiveBroadcastStream().listen(
      ingestRawEvent,
      onError: (Object error) {
        debugPrint('[NativePushService] event stream error: $error');
      },
    );
  }

  /// Parses an incoming native event map and dispatches it to [onTokenRefresh]
  /// or [onNotificationEvent]. Exposed for unit testing.
  @visibleForTesting
  void ingestRawEvent(dynamic raw) {
    if (raw is! Map) return;
    final event = raw['event']?.toString() ?? '';
    if (event == 'token_refresh') {
      final token = raw['token']?.toString();
      if (token != null && token.isNotEmpty) {
        _tokenRefreshController.add(token);
      }
      return;
    }
    if (event == 'foreground' || event == 'opened') {
      _notificationController.add(PushNotificationPayload.fromMap(raw));
    }
  }

  /// Parses a raw initial notification map returned from `getInitialNotification`.
  @visibleForTesting
  static PushNotificationPayload? parseInitialNotification(dynamic raw) {
    if (raw is! Map || raw.isEmpty) return null;
    final map = Map<dynamic, dynamic>.from(raw);
    map['event'] ??= 'opened';
    return PushNotificationPayload.fromMap(map);
  }

  /// Requests OS notification permission (`POST_NOTIFICATIONS` on Android 13+,
  /// `UNUserNotificationCenter` alert/badge/sound on iOS).
  Future<bool> requestPermission() async {
    if (!_isSupportedPlatform) return false;
    _ensureListening();
    try {
      final granted = await _methodChannel.invokeMethod<bool>('requestPermission');
      return granted ?? false;
    } catch (e) {
      debugPrint('[NativePushService] requestPermission error: $e');
      return false;
    }
  }

  /// Checks whether OS notification permission is currently granted.
  Future<bool> hasPermission() async {
    if (!_isSupportedPlatform) return false;
    try {
      final granted = await _methodChannel.invokeMethod<bool>('hasPermission');
      return granted ?? false;
    } catch (e) {
      debugPrint('[NativePushService] hasPermission error: $e');
      return false;
    }
  }

  /// Fetches the current FCM registration token from the native SDK.
  Future<String?> getToken() async {
    if (!_isSupportedPlatform) return null;
    _ensureListening();
    try {
      final token = await _methodChannel.invokeMethod<String>('getToken');
      return (token != null && token.isNotEmpty) ? token : null;
    } catch (e) {
      debugPrint('[NativePushService] getToken error: $e');
      return null;
    }
  }

  /// Deletes the current FCM registration token on sign-out.
  Future<void> deleteToken() async {
    if (!_isSupportedPlatform) return;
    try {
      await _methodChannel.invokeMethod<bool>('deleteToken');
    } catch (e) {
      debugPrint('[NativePushService] deleteToken error: $e');
    }
  }

  /// Returns and clears any notification payload that launched the app from
  /// a terminated state.
  Future<PushNotificationPayload?> getInitialNotification() async {
    if (!_isSupportedPlatform) return null;
    _ensureListening();
    try {
      final raw = await _methodChannel.invokeMethod<dynamic>('getInitialNotification');
      return parseInitialNotification(raw);
    } catch (e) {
      debugPrint('[NativePushService] getInitialNotification error: $e');
      return null;
    }
  }

  /// Stream of rotated FCM registration tokens.
  Stream<String> get onTokenRefresh {
    _ensureListening();
    return _tokenRefreshController.stream;
  }

  /// Stream of foreground and tapped notification events.
  Stream<PushNotificationPayload> get onNotificationEvent {
    _ensureListening();
    return _notificationController.stream;
  }
}
