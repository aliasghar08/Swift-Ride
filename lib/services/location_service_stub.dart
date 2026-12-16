// Fallback used only when neither dart.library.io nor a web library is
// available. Never reports a fix.

import 'dart:async';
import 'package:flutter/foundation.dart';

import '../core/constants/app_constants.dart';
import 'location_models.dart';

class LocationService {
  LocationService() {
    debugPrint('════ [STUB FILE LOADED] ════');
  }

  final StreamController<LocationUpdate> _controller =
      StreamController<LocationUpdate>.broadcast();

  bool simulateMovementForDemo = false;

  Stream<LocationUpdate> get locationStream => _controller.stream;
  double get currentLat => AppConstants.defaultLat;
  double get currentLng => AppConstants.defaultLng;
  double get currentHeading => 0.0;
  bool get isBroadcasting => false;
  bool get hasRealFix => false;

  Future<bool> checkPermission() async => false;
  Future<bool> requestPermission() async => false;
  Future<bool?> permissionStatus() async => null;
  Future<bool> checkBackgroundPermission() async => false;
  Future<bool> requestBackgroundPermission() async => false;
  Future<bool?> backgroundPermissionStatus() async => null;

  Future<bool> promptLocationAccuracy() async => false;
  Future<OemLocationDiagnostics> getLocationDiagnostics() async =>
      const OemLocationDiagnostics();
  Future<bool> requestIgnoreBatteryOptimizations() async => false;
  Future<bool> openOemAutoStartSettings() async => false;
  Future<bool> openAppSettings() async => false;
  Future<bool> openLocationSettings() async => false;

  Future<LocationFetchResult> fetchCurrentPositionDetailed() async =>
      const LocationFetchResult(LocationFetchStatus.error);

  Future<Map<String, String>> getDeviceRegionSignals() async => const {};

  Future<NativeLocationPoint?> fetchCurrentPosition() async => null;

  Future<NativeLocationPoint?> waitForFirstFix({
    Duration timeout = const Duration(seconds: 15),
  }) async => null;

  Future<void> setDriverOnlineState(bool isOnline, {String? driverUid}) async {}

  Future<void> setHasActiveRide(bool hasActiveRide) async {}

  Future<void> startLiveTracking({String mode = 'balanced'}) async {}

  void stopLiveTracking() {}

  void startBroadcasting({
    Duration interval = const Duration(seconds: 3),
    double speedKmh = 35.0,
  }) {}

  void stopBroadcasting() {}

  void startDriverLocationBroadcast({
    Duration interval = const Duration(seconds: 3),
    double speedKmh = 35.0,
  }) {}

  void stopDriverLocationBroadcast() {}

  void updatePosition(double lat, double lng, {double? heading}) {}

  void updateLocationManually(double lat, double lng, {double heading = 0.0}) {}

  void dispose() => _controller.close();
}