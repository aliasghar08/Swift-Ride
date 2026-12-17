import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart';

/// Three-state device presence stored in Firebase RTDB `presence/{uid}`.
///
/// - [foreground]: app is open & visible to the user.
/// - [background]: app is minimized or swiped away while still reachable via FCM
///   and background services (never marks a driver offline).
/// - [offline]: signed out or disconnected past the presence threshold.
enum DevicePresenceState { foreground, background, offline }

class DevicePresenceSnapshot {
  final DevicePresenceState state;
  final int? lastActiveAtMs;
  final String? activeRideId;

  const DevicePresenceSnapshot({
    required this.state,
    this.lastActiveAtMs,
    this.activeRideId,
  });

  factory DevicePresenceSnapshot.fromMap(Map<dynamic, dynamic>? raw) {
    if (raw == null) {
      return const DevicePresenceSnapshot(state: DevicePresenceState.offline);
    }
    final rawState = (raw['state'] ?? '').toString().toLowerCase();
    final state = switch (rawState) {
      'foreground' => DevicePresenceState.foreground,
      'background' => DevicePresenceState.background,
      _ => DevicePresenceState.offline,
    };
    final rawTs = raw['lastActiveAt'];
    final ts = rawTs is num ? rawTs.toInt() : int.tryParse('$rawTs');
    final rideId = raw['activeRideId']?.toString();
    return DevicePresenceSnapshot(
      state: state,
      lastActiveAtMs: ts,
      activeRideId: (rideId != null && rideId.isNotEmpty) ? rideId : null,
    );
  }

  /// True when the counterparty is explicitly offline OR their last heartbeat
  /// is stale by at least [threshold] (covers abrupt signal loss / swipe-kill).
  bool isOfflineFor(Duration threshold, {int? nowMs}) {
    final current = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (lastActiveAtMs != null &&
        (current - lastActiveAtMs!) >= threshold.inMilliseconds) {
      return true;
    }
    return state == DevicePresenceState.offline && lastActiveAtMs == null;
  }
}

typedef PresenceWriteFn = Future<void> Function(
  String uid,
  Map<String, dynamic> payload,
);

/// Battery-safe RTDB presence tracker using pure-Dart REST + SSE against
/// `presence/{uid}.json` (zero native plugin bloat).
///
/// Never modifies `drivers/{uid}.isOnline` or `driver_explicitly_offline_<uid>`
/// so Manual-Only Offline remains strictly enforced.
class PresenceService {
  PresenceService._internal({PresenceWriteFn? testWriter})
      : _testWriter = testWriter;

  static final PresenceService instance = PresenceService._internal();

  @visibleForTesting
  factory PresenceService.forTesting({PresenceWriteFn? writer}) {
    return PresenceService._internal(testWriter: writer);
  }

  static const String _rtdbBaseUrl =
      'https://swift-ride-5ab75-default-rtdb.asia-southeast1.firebasedatabase.app';

  final PresenceWriteFn? _testWriter;
  HttpClient? _httpClient;

  String? _uid;
  String? _activeRideId;
  DevicePresenceState _currentState = DevicePresenceState.foreground;
  Timer? _activeTripHeartbeatTimer;

  String? get currentUid => _uid;
  DevicePresenceState get currentState => _currentState;

  void _syncActiveTripHeartbeat() {
    _activeTripHeartbeatTimer?.cancel();
    _activeTripHeartbeatTimer = null;
    if (_uid == null || _activeRideId == null || _testWriter != null) {
      return;
    }
    _activeTripHeartbeatTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) => unawaited(_writeState(_currentState)),
    );
  }

  HttpClient get _client => _httpClient ??= (HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 15));

  Future<void> startForUser(String uid, {String? activeRideId}) async {
    final trimmed = uid.trim();
    if (trimmed.isEmpty) return;
    if (_uid == trimmed) {
      if (activeRideId != _activeRideId) {
        await setActiveRideId(activeRideId);
      }
      return;
    }

    await stop(markOffline: false);
    _uid = trimmed;
    _activeRideId = activeRideId;
    _syncActiveTripHeartbeat();
    await _writeState(_currentState);
  }

  /// Updates presence on app lifecycle changes.
  ///
  /// Backgrounded/swiped-away apps report `'background'` (reachable via FCM),
  /// never `'offline'`, and never alter `drivers/{uid}.isOnline`.
  Future<void> onAppLifecycleChanged(AppLifecycleState lifecycle) async {
    final next = lifecycle == AppLifecycleState.resumed
        ? DevicePresenceState.foreground
        : DevicePresenceState.background;
    if (_currentState == next && _uid == null) return;
    _currentState = next;
    await _writeState(next);
  }

  Future<void> setActiveRideId(String? rideId) async {
    final normalized = (rideId != null && rideId.trim().isNotEmpty)
        ? rideId.trim()
        : null;
    if (_activeRideId == normalized) return;
    _activeRideId = normalized;
    _syncActiveTripHeartbeat();
    await _writeState(_currentState);
  }

  Future<String?> _resolveIdToken() async {
    if (Firebase.apps.isEmpty) return null;
    try {
      return await FirebaseAuth.instance.currentUser?.getIdToken(false);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeState(DevicePresenceState state) async {
    final uid = _uid;
    if (uid == null || uid.isEmpty) return;

    final stateName = switch (state) {
      DevicePresenceState.foreground => 'foreground',
      DevicePresenceState.background => 'background',
      DevicePresenceState.offline => 'offline',
    };

    if (_testWriter != null) {
      await _testWriter(uid, {
        'state': stateName,
        'lastActiveAt': DateTime.now().millisecondsSinceEpoch,
        'activeRideId': _activeRideId,
      });
      return;
    }

    if (Firebase.apps.isEmpty) return;
    final token = await _resolveIdToken();
    if (token == null || token.isEmpty) return;

    try {
      final uri = Uri.parse('$_rtdbBaseUrl/presence/$uid.json?auth=$token');
      final req = await _client.putUrl(uri).timeout(const Duration(seconds: 6));
      req.headers.set('Content-Type', 'application/json; charset=utf-8');
      req.add(
        utf8.encode(
          jsonEncode({
            'state': stateName,
            'lastActiveAt': {'.sv': 'timestamp'},
            'activeRideId': _activeRideId,
          }),
        ),
      );
      final resp = await req.close().timeout(const Duration(seconds: 6));
      await resp.drain<void>();
    } catch (e) {
      debugPrint('[PresenceService] write error: $e');
    }
  }

  /// Watches `presence/{uid}` via RTDB Server-Sent Events (SSE).
  Stream<DevicePresenceSnapshot> watchUserPresence(String uid) {
    final trimmed = uid.trim();
    if (trimmed.isEmpty || Firebase.apps.isEmpty) {
      return const Stream<DevicePresenceSnapshot>.empty();
    }

    late final StreamController<DevicePresenceSnapshot> controller;
    var cancelled = false;
    HttpClient? sseClient;

    Future<void> connectLoop() async {
      while (!cancelled) {
        try {
          final token = await _resolveIdToken();
          if (token == null || token.isEmpty || cancelled) break;
          sseClient = HttpClient()
            ..connectionTimeout = const Duration(seconds: 10);
          final uri =
              Uri.parse('$_rtdbBaseUrl/presence/$trimmed.json?auth=$token');
          final req = await sseClient!.getUrl(uri);
          req.headers.set('Accept', 'text/event-stream');
          final resp = await req.close();
          if (resp.statusCode != 200) {
            await resp.drain<void>();
            break;
          }
          String? eventName;
          await for (final line
              in resp.transform(utf8.decoder).transform(const LineSplitter())) {
            if (cancelled) break;
            if (line.startsWith('event:')) {
              eventName = line.substring(6).trim();
            } else if (line.startsWith('data:') &&
                (eventName == 'put' || eventName == 'patch')) {
              final rawJson = line.substring(5).trim();
              try {
                final decoded = jsonDecode(rawJson);
                if (decoded is Map && decoded['data'] is Map) {
                  controller.add(
                    DevicePresenceSnapshot.fromMap(
                      decoded['data'] as Map<dynamic, dynamic>,
                    ),
                  );
                }
              } catch (_) {}
            }
          }
        } catch (_) {
          if (cancelled) break;
        } finally {
          sseClient?.close(force: true);
          sseClient = null;
        }
        if (!cancelled) {
          await Future<void>.delayed(const Duration(seconds: 5));
        }
      }
    }

    controller = StreamController<DevicePresenceSnapshot>(
      onListen: () {
        unawaited(connectLoop());
      },
      onCancel: () {
        cancelled = true;
        sseClient?.close(force: true);
      },
    );
    return controller.stream;
  }

  Future<void> stop({bool markOffline = true}) async {
    _activeTripHeartbeatTimer?.cancel();
    _activeTripHeartbeatTimer = null;
    final prevUid = _uid;
    if (markOffline && prevUid != null && prevUid.isNotEmpty) {
      await _writeState(DevicePresenceState.offline);
    }
    _uid = null;
    _activeRideId = null;
  }
}
