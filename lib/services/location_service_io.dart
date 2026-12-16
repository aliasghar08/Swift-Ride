// Native (iOS + Android) implementation of LocationService.
//
// Talks to the platform MethodChannel registered in AppDelegate.swift (iOS)
// and MainActivity.kt (Android). Compiled only when dart.library.io is
// available — i.e. on real native targets, not on web.

import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../core/constants/app_constants.dart';
import '../core/utils/async_queues.dart';
import '../core/utils/geohash_util.dart';
import 'location_models.dart';
import 'native/native_channel_constants.dart';

class LocationService {
  LocationService() {
    _channel.setMethodCallHandler(_handleNativeMethodCall);
    debugPrint('════ [IO FILE LOADED] ════');
  }

  static const MethodChannel _channel =
      MethodChannel(NativeChannelConstants.locationChannel);

  Future<dynamic> _handleNativeMethodCall(MethodCall call) async {
    if (call.method == 'onLocationUpdate') {
      final args = call.arguments;
      if (args is Map) {
        final lat = (args['latitude'] as num?)?.toDouble();
        final lng = (args['longitude'] as num?)?.toDouble();
        if (lat != null && lng != null) {
          _currentLat = lat;
          _currentLng = lng;
          _currentHeading =
              (args['heading'] as num?)?.toDouble() ?? _currentHeading;
          _currentSpeed =
              (args['speed'] as num?)?.toDouble() ?? _currentSpeed;
          _hasRealFix = true;

          _locationStreamController.add(
            LocationUpdate(
              latitude: lat,
              longitude: lng,
              heading: _currentHeading,
              speed: _currentSpeed,
              geohash: GeohashUtil.encode(lat, lng),
              timestamp: DateTime.now(),
            ),
          );
        }
      }
    } else if (call.method == 'onDriverWentOffline') {
      final args = call.arguments;
      final reason = args is Map ? (args['reason']?.toString() ?? 'auto_sleep') : 'auto_sleep';
      debugPrint('[LocationService] Native service went offline: $reason');
      _driverAutoOfflineController.add(reason);
    }
    return null;
  }

  Timer? _broadcastTimer;
  Timer? _pollingTimer;
  final StreamController<LocationUpdate> _locationStreamController =
      StreamController<LocationUpdate>.broadcast();
  final StreamController<String> _driverAutoOfflineController =
      StreamController<String>.broadcast();
  Stream<String> get driverAutoOfflineStream => _driverAutoOfflineController.stream;

  /// Bounded FIFO ring-buffer (capacity 64) for offline GPS telemetry updates
  /// during 2G/3G drops, coalescing stationary duplicates (< 10 m).
  final BoundedRingQueue<LocationUpdate> _offlineTelemetryQueue =
      BoundedRingQueue<LocationUpdate>(capacity: 64);
  LocationUpdate? _lastBufferedTelemetry;

  int get offlineTelemetryCount => _offlineTelemetryQueue.length;

  /// Buffers an offline [LocationUpdate], coalescing stationary duplicates
  /// within 10 meters of the previously buffered point.
  void bufferOfflineTelemetry(LocationUpdate update) {
    final prev = _lastBufferedTelemetry;
    if (prev != null) {
      final movedMeters = GeohashUtil.distanceKm(
            prev.latitude,
            prev.longitude,
            update.latitude,
            update.longitude,
          ) *
          1000.0;
      if (movedMeters < 10.0) {
        return;
      }
    }
    _lastBufferedTelemetry = update;
    _offlineTelemetryQueue.enqueue(update);
  }

  /// Drains all buffered offline telemetry updates in chronological FIFO order.
  List<LocationUpdate> drainOfflineTelemetry() {
    _lastBufferedTelemetry = null;
    return _offlineTelemetryQueue.drain();
  }

  double _currentLat = AppConstants.defaultLat;
  double _currentLng = AppConstants.defaultLng;
  double _currentHeading = 0.0;
  double _currentSpeed = 0.0;
  double _simAngle = 0.0;
  bool _isBroadcasting = false;
  bool _hasRealFix = false;

  /// Development-only synthetic movement. Opt-in AND hard-gated to debug
  /// builds — a release build can never publish invented coordinates.
  bool simulateMovementForDemo = false;

  Stream<LocationUpdate> get locationStream => _locationStreamController.stream;
  double get currentLat => _currentLat;
  double get currentLng => _currentLng;
  double get currentHeading => _currentHeading;
  double get currentSpeed => _currentSpeed;
  bool get isBroadcasting => _isBroadcasting;

  /// True once we have received a genuine GPS fix from the platform.
  bool get hasRealFix => _hasRealFix;

  static Future<T?> _invokeSafe<T>(String method, [dynamic arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      // No native handler registered. This is normal during unit tests
      // (flutter test runs in a headless Dart VM with no Flutter engine)
      // and on any platform where the native side has not been wired up.
      // Stay silent so test output stays readable.
      return null;
    } on PlatformException catch (e) {
      debugPrint('[LocationService.io] $method failed: ${e.code} ${e.message}');
      return null;
    } catch (e) {
      debugPrint('[LocationService.io] $method failed: $e');
      return null;
    }
  }

  static Future<Map<String, dynamic>?> _invokeMapSafe(
    String method, [
    dynamic arguments,
  ]) async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('[LocationService.io] $method failed: ${e.code} ${e.message}');
      return null;
    } catch (e) {
      debugPrint('[LocationService.io] $method failed: $e');
      return null;
    }
  }

  Future<bool> checkPermission() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodCheckLocationPermissions,
    );
    return res ?? false; // fail closed
  }

  /// Like [checkPermission] but returns `null` when no native location
  /// handler exists (e.g. headless unit tests), so callers can avoid showing
  /// a permission disclosure that could never lead to an OS prompt.
  Future<bool?> permissionStatus() async {
    try {
      return await _channel.invokeMethod<bool>(
        NativeChannelConstants.methodCheckLocationPermissions,
      );
    } on MissingPluginException {
      return null;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestPermission() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodRequestLocationPermissions,
    );
    final granted = res ?? false;
    if (granted && _isBroadcasting) {
      unawaited(startLiveTracking());
    }
    return granted;
  }

  Future<bool> checkBackgroundPermission() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodCheckBackgroundLocationPermission,
    );
    return res ?? false;
  }

  Future<bool?> backgroundPermissionStatus() async {
    try {
      return await _channel.invokeMethod<bool>(
        NativeChannelConstants.methodCheckBackgroundLocationPermission,
      );
    } on MissingPluginException {
      return null;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestBackgroundPermission() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodRequestBackgroundLocationPermission,
    );
    return res ?? false;
  }

  Future<bool> promptLocationAccuracy() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodPromptLocationAccuracy,
    );
    return res ?? false;
  }

  Future<OemLocationDiagnostics> getLocationDiagnostics() async {
    final res = await _invokeMapSafe(
      NativeChannelConstants.methodGetLocationDiagnostics,
    );
    return OemLocationDiagnostics.fromMap(res);
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodRequestIgnoreBatteryOptimizations,
    );
    return res ?? false;
  }

  Future<bool> openOemAutoStartSettings() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodOpenOemAutoStartSettings,
    );
    return res ?? false;
  }

  Future<bool> openAppSettings() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodOpenAppSettings,
    );
    return res ?? false;
  }

  Future<bool> openLocationSettings() async {
    final res = await _invokeSafe<bool>(
      NativeChannelConstants.methodOpenLocationSettings,
    );
    return res ?? false;
  }

  Future<LocationFetchResult>? _inFlightFetch;

  /// Single-shot fetch with explicit status and deduplication. Never invents coordinates.
  Future<LocationFetchResult> fetchCurrentPositionDetailed() async {
    if (_inFlightFetch != null) {
      return _inFlightFetch!;
    }
    final future = _doFetchCurrentPositionDetailed();
    _inFlightFetch = future;
    try {
      return await future;
    } finally {
      _inFlightFetch = null;
    }
  }

  Future<LocationFetchResult> _doFetchCurrentPositionDetailed() async {
    // Never launch the OS permission prompt from here. It must only be shown
    // right after the in-app prominent disclosure (PermissionDisclosures),
    // per Google Play's Prominent Disclosure & Consent policy.
    final hasPermission = await checkPermission();
    if (!hasPermission) {
      final diag = await getLocationDiagnostics();
      if (diag.isPermissionPermanentlyDenied) {
        return const LocationFetchResult(
          LocationFetchStatus.permissionPermanentlyDenied,
        );
      }
      return const LocationFetchResult(LocationFetchStatus.permissionDenied);
    }

    Map<String, dynamic>? res;
    try {
      res = await _channel.invokeMapMethod<String, dynamic>(
        NativeChannelConstants.methodGetCurrentLocation,
      );
    } on MissingPluginException {
      return const LocationFetchResult(LocationFetchStatus.error);
    } on PlatformException catch (e) {
      debugPrint('[LocationService.io] getCurrentLocation failed: ${e.code} ${e.message}');
      switch (e.code) {
        case 'LOCATION_SERVICES_DISABLED':
          return const LocationFetchResult(LocationFetchStatus.serviceDisabled);
        case 'PERMISSION_PERMANENTLY_DENIED':
          return const LocationFetchResult(
            LocationFetchStatus.permissionPermanentlyDenied,
          );
        case 'PERMISSION_DENIED':
          return const LocationFetchResult(LocationFetchStatus.permissionDenied);
        case 'GPS_HARDWARE_TIMEOUT':
        case 'LOCATION_TIMEOUT':
          return const LocationFetchResult(LocationFetchStatus.timeout);
        default:
          return const LocationFetchResult(LocationFetchStatus.error);
      }
    } catch (e) {
      debugPrint('[LocationService.io] getCurrentLocation failed: $e');
      return const LocationFetchResult(LocationFetchStatus.error);
    }

    if (res == null) {
      final diag = await getLocationDiagnostics();
      if (diag.isLocationCompletelyDisabled) {
        return const LocationFetchResult(LocationFetchStatus.serviceDisabled);
      }
      final granted = await checkPermission();
      if (!granted) {
        return LocationFetchResult(
          diag.isPermissionPermanentlyDenied
              ? LocationFetchStatus.permissionPermanentlyDenied
              : LocationFetchStatus.permissionDenied,
        );
      }
      return const LocationFetchResult(LocationFetchStatus.timeout);
    }

    final lat = (res['latitude'] as num?)?.toDouble();
    final lng = (res['longitude'] as num?)?.toDouble();
    if (lat == null || lng == null) {
      return const LocationFetchResult(LocationFetchStatus.error);
    }

    final heading = (res['heading'] as num?)?.toDouble() ?? 0.0;
    final speed = (res['speed'] as num?)?.toDouble() ?? 0.0;
    final altitude = (res['altitude'] as num?)?.toDouble() ?? 0.0;
    final isMock = res['isMock'] as bool? ?? false;

    _currentLat = lat;
    _currentLng = lng;
    _currentHeading = heading;
    _currentSpeed = speed;
    _hasRealFix = true;

    return LocationFetchResult(
      LocationFetchStatus.ok,
      NativeLocationPoint(
        latitude: lat,
        longitude: lng,
        heading: heading,
        speed: speed,
        altitude: altitude,
        isMock: isMock,
      ),
    );
  }

  /// Convenience wrapper that returns null instead of a status. Kept for
  /// backwards compatibility with existing callers.
  Future<NativeLocationPoint?> fetchCurrentPosition() async {
    final r = await fetchCurrentPositionDetailed();
    return r.point;
  }

  /// Resolves on the first real GPS fix, or null on timeout / denial.
  Future<NativeLocationPoint?> waitForFirstFix({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_hasRealFix) {
      return NativeLocationPoint(
        latitude: _currentLat,
        longitude: _currentLng,
        heading: _currentHeading,
        speed: _currentSpeed,
      );
    }

    // Permission is requested only via the in-app disclosure flow. Without
    // it there is nothing to wait for.
    final hasPerm = await checkPermission();
    if (!hasPerm) return null;

    final completer = Completer<NativeLocationPoint?>();
    late StreamSubscription<LocationUpdate> sub;

    sub = locationStream.listen((u) {
      if (!completer.isCompleted) {
        _hasRealFix = true;
        completer.complete(
          NativeLocationPoint(
            latitude: u.latitude,
            longitude: u.longitude,
            heading: u.heading,
            speed: u.speed,
          ),
        );
        sub.cancel();
      }
    });

    // Kick off tracking so we actually receive updates.
    await startLiveTracking();

    Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete(null);
        sub.cancel();
      }
    });

    return completer.future;
  }

  Future<void> setDriverOnlineState(bool isOnline, {String? driverUid}) async {
    await _invokeSafe(
      NativeChannelConstants.methodSetDriverOnlineState,
      {
        'isOnline': isOnline,
        if (driverUid != null && driverUid.isNotEmpty) 'driverUid': driverUid,
      },
    );
  }

  Future<Map<String, String>> getDeviceRegionSignals() async {
    final res = await _invokeSafe<Map<dynamic, dynamic>>('getDeviceRegionSignals');
    if (res == null) return const {};
    return res.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
  }

  Future<void> setHasActiveRide(bool hasActiveRide) async {
    await _invokeSafe(
      NativeChannelConstants.methodSetHasActiveRide,
      {'hasActiveRide': hasActiveRide},
    );
  }

  Future<void> startLiveTracking({String mode = 'balanced'}) async {
    final hasPerm = await checkPermission();
    if (!hasPerm) return;

    await _invokeSafe(
      NativeChannelConstants.methodStartLocationUpdates,
      {'mode': mode},
    );

    // Fetch immediately so callers do not wait for the first native tick
    fetchCurrentPositionDetailed().then((r) {
      if (r.isOk) {
        _locationStreamController.add(
          LocationUpdate(
            latitude: _currentLat,
            longitude: _currentLng,
            heading: _currentHeading,
            speed: _currentSpeed,
            geohash: GeohashUtil.encode(_currentLat, _currentLng),
            timestamp: DateTime.now(),
          ),
        );
      }
    });

    // Gentle heartbeat fallback (12s for balanced/idle, 3s for high accuracy)
    // rather than aggressive 4s polling, saving substantial battery & CPU.
    final interval = mode == 'high_accuracy'
        ? const Duration(seconds: 3)
        : const Duration(seconds: 12);

    _pollingTimer?.cancel();
    _pollingTimer = Timer.periodic(interval, (_) async {
      final r = await fetchCurrentPositionDetailed();
      if (r.isOk) {
        _locationStreamController.add(
          LocationUpdate(
            latitude: _currentLat,
            longitude: _currentLng,
            heading: _currentHeading,
            speed: _currentSpeed,
            geohash: GeohashUtil.encode(_currentLat, _currentLng),
            timestamp: DateTime.now(),
          ),
        );
      }
    });
  }

  void stopLiveTracking() {
    _pollingTimer?.cancel();
    _pollingTimer = null;
    _invokeSafe(NativeChannelConstants.methodStopLocationUpdates);
  }

  void startBroadcasting({
    Duration interval = const Duration(seconds: 3),
    double speedKmh = 35.0,
  }) {
    startDriverLocationBroadcast(interval: interval, speedKmh: speedKmh);
  }

  void stopBroadcasting() {
    stopDriverLocationBroadcast();
  }

  void startDriverLocationBroadcast({
    Duration interval = const Duration(seconds: 3),
    double speedKmh = 35.0,
  }) {
    if (_isBroadcasting) return;
    _isBroadcasting = true;

    startLiveTracking();

    if (!kDebugMode || !simulateMovementForDemo) return;

    _broadcastTimer = Timer.periodic(interval, (_) {
      _simAngle += 0.08;
      final speedFactor = speedKmh / 3600.0 * interval.inSeconds;
      final latDelta = (cos(_simAngle) * speedFactor) / 111.0;
      final lngDelta = (sin(_simAngle) * speedFactor) / 111.0;

      final prevLat = _currentLat;
      final prevLng = _currentLng;

      _currentLat += latDelta;
      _currentLng += lngDelta;

      _currentHeading =
          _calculateBearing(prevLat, prevLng, _currentLat, _currentLng);

      _locationStreamController.add(
        LocationUpdate(
          latitude: _currentLat,
          longitude: _currentLng,
          heading: _currentHeading,
          geohash: GeohashUtil.encode(_currentLat, _currentLng),
          timestamp: DateTime.now(),
        ),
      );
    });
  }

  void stopDriverLocationBroadcast() {
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
    stopLiveTracking();
    _isBroadcasting = false;
  }

  void updatePosition(double lat, double lng, {double? heading}) {
    updateLocationManually(lat, lng, heading: heading ?? 0.0);
  }

  void updateLocationManually(double lat, double lng, {double heading = 0.0}) {
    _currentLat = lat;
    _currentLng = lng;
    _currentHeading = heading;
    _hasRealFix = true;

    _locationStreamController.add(
      LocationUpdate(
        latitude: lat,
        longitude: lng,
        heading: heading,
        geohash: GeohashUtil.encode(lat, lng),
        timestamp: DateTime.now(),
      ),
    );
  }

  static double _calculateBearing(
      double lat1, double lng1, double lat2, double lng2) {
    final dLon = (lng2 - lng1) * (pi / 180.0);
    final lat1Rad = lat1 * (pi / 180.0);
    final lat2Rad = lat2 * (pi / 180.0);

    final y = sin(dLon) * cos(lat2Rad);
    final x = cos(lat1Rad) * sin(lat2Rad) -
        sin(lat1Rad) * cos(lat2Rad) * cos(dLon);

    final brng = atan2(y, x);
    return ((brng * (180.0 / pi)) + 360.0) % 360.0;
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
    stopDriverLocationBroadcast();
    _locationStreamController.close();
  }
}