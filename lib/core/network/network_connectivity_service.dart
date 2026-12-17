import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../../services/native/cloud_functions_client.dart';

/// Thrown when an operation requiring cloud connectivity is attempted offline.
class NoInternetException implements Exception {
  final String message;

  const NoInternetException([
    this.message =
        'Internet is unavailable. Please connect to Wi-Fi or mobile data to verify your CNIC.',
  ]);

  @override
  String toString() => message;
}

/// Checks live internet reachability before cloud uploads / Cloud Function calls
/// and translates network/socket errors into clear user-facing messages.
class NetworkConnectivityService {
  static final NetworkConnectivityService instance =
      NetworkConnectivityService();

  final Future<bool> Function()? _probe;
  final Stream<bool>? _externalStream;
  final StreamController<bool> _statusController =
      StreamController<bool>.broadcast();
  bool? _testOverride;
  bool _lastKnownOnline = true;

  NetworkConnectivityService({
    Future<bool> Function()? probe,
    Stream<bool>? connectivityStream,
  })  : _probe = probe,
        _externalStream = connectivityStream;

  bool get lastKnownOnline => _testOverride ?? _lastKnownOnline;

  /// Overrides connectivity state in unit/widget tests and notifies listeners.
  @visibleForTesting
  void setTestConnectivityOverride(bool? isOnline) {
    _testOverride = isOnline;
    if (isOnline != null) {
      _lastKnownOnline = isOnline;
      _statusController.add(isOnline);
    }
  }

  /// Returns `true` only when the device is definitely offline (explicit
  /// override or [SocketException]). Does NOT fail on slow-link [TimeoutException]
  /// so valid requests on spotty 2G/3G/LTE connections are never rejected early.
  Future<bool> isDefinitelyOffline() async {
    if (_testOverride != null) {
      return !_testOverride!;
    }
    if (_probe != null) {
      try {
        final ok = await _probe().timeout(const Duration(seconds: 2));
        _updateStatus(ok);
        return !ok;
      } on TimeoutException {
        return false;
      } catch (_) {
        _updateStatus(false);
        return true;
      }
    }
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return false;
    }
    try {
      final result = await InternetAddress.lookup('dns.google')
          .timeout(const Duration(seconds: 2));
      final ok = result.isNotEmpty && result.first.rawAddress.isNotEmpty;
      _updateStatus(ok);
      return !ok;
    } on SocketException {
      _updateStatus(false);
      return true;
    } on TimeoutException {
      // Slow DNS on spotty mobile data: let the 30s RPC attempt proceed.
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Verifies live internet reachability with a 3-second timeout so captive
  /// portals or dead Wi-Fi links without internet return `false`.
  Future<bool> hasInternetConnection() async {
    if (_testOverride != null) {
      return _testOverride!;
    }
    if (_probe != null) {
      try {
        final ok = await _probe().timeout(const Duration(seconds: 3));
        _updateStatus(ok);
        return ok;
      } catch (_) {
        _updateStatus(false);
        return false;
      }
    }

    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      _updateStatus(true);
      return true;
    }

    try {
      final result = await InternetAddress.lookup('dns.google')
          .timeout(const Duration(seconds: 3));
      final ok = result.isNotEmpty && result.first.rawAddress.isNotEmpty;
      _updateStatus(ok);
      return ok;
    } on SocketException {
      _updateStatus(false);
      return false;
    } on TimeoutException {
      _updateStatus(false);
      return false;
    } catch (_) {
      _updateStatus(false);
      return false;
    }
  }

  void _updateStatus(bool online) {
    if (_lastKnownOnline != online) {
      _lastKnownOnline = online;
      if (!_statusController.isClosed) {
        _statusController.add(online);
      }
    }
  }

  /// Emits live online/offline status changes for UI banners.
  Stream<bool> watchConnectivity({
    Duration pollInterval = const Duration(seconds: 12),
  }) async* {
    if (_externalStream != null) {
      yield* _externalStream;
      return;
    }

    yield await hasInternetConnection();

    final merged = StreamController<bool>();
    Timer? timer;
    StreamSubscription<bool>? sub;

    sub = _statusController.stream.listen((val) {
      if (!merged.isClosed) merged.add(val);
    });

    if (_testOverride == null) {
      timer = Timer.periodic(pollInterval, (_) async {
        final ok = await hasInternetConnection();
        if (!merged.isClosed) merged.add(ok);
      });
    }

    merged.onCancel = () {
      timer?.cancel();
      sub?.cancel();
    };

    yield* merged.stream;
  }

  /// Returns true if [error] indicates a network, socket, or timeout failure.
  static bool isNetworkException(Object error) {
    if (error is NoInternetException ||
        error is SocketException ||
        error is TimeoutException) {
      return true;
    }
    if (error is AppFunctionException) {
      return error.code == 'unavailable' ||
          error.code == 'deadline-exceeded' ||
          error.code == 'network-request-failed';
    }
    if (error is FirebaseException) {
      return error.code == 'unavailable' ||
          error.code == 'network-request-failed' ||
          error.code == 'deadline-exceeded';
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('socketexception') ||
        msg.contains('failed host lookup') ||
        msg.contains('network is unreachable') ||
        msg.contains('connection refused') ||
        msg.contains('no internet') ||
        msg.contains('internet is unavailable') ||
        msg.contains('timed out');
  }

  /// Translates [error] into a clear user-facing message.
  static String toUserMessage(Object error) {
    if (error is NoInternetException) {
      return error.message;
    }
    if (isNetworkException(error)) {
      return 'No internet connection available. Please connect to Wi-Fi or mobile data and try again.';
    }
    return error.toString().replaceFirst('Exception: ', '');
  }
}
