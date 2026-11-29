import 'dart:async';
import 'package:flutter/material.dart';
import 'package:swiftride/services/location_service.dart';
import '../core/constants/app_constants.dart';
import '../core/utils/geohash_util.dart';
import '../domain/models/location_point_model.dart';
import '../presentation/common/oem_location_fix_sheet.dart';
import '../services/coordinate_parser.dart';
import '../services/map_service.dart';
import '../services/native/native_storage_service.dart';
import '../services/native_map_service.dart';

enum LocationTrackingMode { idle, balanced, highAccuracy }

/// Streams live driver coordinates, calculates heading rotations, and drives
/// map animations. Also exposes [hasRealFix] so the UI can distinguish "still
/// waiting for GPS" from "we have coordinates to show".
class LocationProvider extends ChangeNotifier {
  final LocationService _locationService;
  StreamSubscription<LocationUpdate>? _subscription;

  double _latitude = AppConstants.defaultLat;
  double _longitude = AppConstants.defaultLng;
  double _heading = 0.0;
  double _speed = 0.0;
  bool _isBroadcasting = false;
  bool _hasRealFix = false;
  String _address = '';
  NativeGeocodedAddress? _detailedAddress;
  double _lastGeotaggedLat = 0.0;
  double _lastGeotaggedLng = 0.0;
  LocationTrackingMode _trackingMode = LocationTrackingMode.balanced;
  OemLocationDiagnostics _diagnostics = const OemLocationDiagnostics();
  bool _isGpsStalled = false;
  Timer? _stallTimer;

  /// Invoked on every location update. The driver cockpit uses this to publish
  /// telemetry to the backend while a trip is active.
  void Function(double latitude, double longitude, double heading)? onLocationUpdate;

  LocationProvider({
    LocationService? locationService,
    bool autoStart = true,
  }) : _locationService = locationService ?? LocationService() {
    _hasRealFix = _locationService.hasRealFix;
    unawaited(refreshDiagnostics());

    _subscription = _locationService.locationStream.listen((update) {
      _latitude = update.latitude;
      _longitude = update.longitude;
      _heading = update.heading;
      _speed = update.speed;
      final wasFirst = !_hasRealFix;
      _hasRealFix = true;
      _stallTimer?.cancel();
      _isGpsStalled = false;
      notifyListeners();
      if (wasFirst) {
        debugPrint('[LocationProvider] first real fix: '
            '${update.latitude.toStringAsFixed(5)}, '
            '${update.longitude.toStringAsFixed(5)}');
      }

      // Asynchronously resolve human-readable geotagged address when moved > 50m
      // or when current address is empty / non-granular (e.g. bare "Jhang")
      final needsResolution = _address.isEmpty ||
          !NativeMapService.isGranularAddress(_address) ||
          GeohashUtil.distanceKm(_latitude, _longitude, _lastGeotaggedLat, _lastGeotaggedLng) > 0.05;

      if (needsResolution) {
        _lastGeotaggedLat = _latitude;
        _lastGeotaggedLng = _longitude;
        MapService.instance.reverseGeocodeDetailed(_latitude, _longitude).then((detailed) {
          if (detailed != null) {
            final trimmed = detailed.formattedAddress.trim();
            if (trimmed.isNotEmpty &&
                !trimmed.startsWith('Location (') &&
                !trimmed.startsWith('Pinned Spot')) {
              // Never overwrite an already-granular address with a bare city or non-granular fallback
              if (detailed.isGranular ||
                  NativeMapService.isGranularAddress(trimmed) ||
                  _address.isEmpty ||
                  !NativeMapService.isGranularAddress(_address)) {
                _detailedAddress = detailed;
                _address = trimmed;
                notifyListeners();
              }
            }
          }
        }).catchError((_) {});
      }

      onLocationUpdate?.call(update.latitude, update.longitude, update.heading);
    });

    if (autoStart) {
      startBroadcaster();
    }
  }

  double get latitude => _latitude;
  double get longitude => _longitude;
  double get heading => _heading;
  double get speed => _speed;
  bool get isBroadcasting => _isBroadcasting;
  bool get hasRealFix => _hasRealFix;
  String get address => _address;
  NativeGeocodedAddress? get detailedAddress => _detailedAddress;
  OemLocationDiagnostics get diagnostics => _diagnostics;
  bool get isApproximateOnly => _diagnostics.isApproximateOnly;
  bool get isGpsStalled => _isGpsStalled;

  /// Visible for testing to seed geocoded details.
  @visibleForTesting
  void setDetailedAddressForTesting(NativeGeocodedAddress detailed) {
    _detailedAddress = detailed;
    _address = detailed.formattedAddress;
    notifyListeners();
  }

  @visibleForTesting
  void setDiagnosticsForTesting(OemLocationDiagnostics diag) {
    _diagnostics = diag;
    notifyListeners();
  }

  @visibleForTesting
  void setGpsStalledForTesting(bool stalled) {
    _isGpsStalled = stalled;
    notifyListeners();
  }

  /// Resolved city of current location (defaults to 'Jhang' if unavailable).
  String get currentCity {
    final detailedCity = _detailedAddress?.city.trim();
    if (detailedCity != null && detailedCity.isNotEmpty) {
      return detailedCity;
    }
    if (_address.isNotEmpty) {
      final parts = _address.split(',');
      if (parts.length >= 2) {
        final candidate = parts[parts.length - 2].trim();
        if (candidate.isNotEmpty && !candidate.toLowerCase().contains('pakistan')) {
          return candidate;
        }
      }
    }
    return 'Jhang';
  }

  /// Resolved area or verified neighborhood of current location.
  /// Never falls back to street names (e.g. "Green Belt", "Usmania Road")
  /// to prevent street-pollution in location scoping.
  String get currentArea {
    final neighborhood = _detailedAddress?.neighborhood.trim();
    if (neighborhood != null && neighborhood.isNotEmpty) {
      return neighborhood;
    }
    return '';
  }

  /// Current location encoded as a precision-7 geohash.
  String get geohash => GeohashUtil.encode(_latitude, _longitude, 7);

  /// Current location formatted as a geotagged [LocationPoint].
  LocationPoint get locationPoint => LocationPoint.withGeotag(
        latitude: _latitude,
        longitude: _longitude,
        address: _address.isNotEmpty
            ? _address
            : CoordinateParser.formatOfflineGeotag(_latitude, _longitude),
      );

  /// Waits for the first genuine GPS fix (or times out). Returns null on
  /// timeout / denied permission. Callers should not fall back to invented
  /// coordinates on null — they should show an error state.
  Future<NativeLocationPoint?> waitForFirstFix({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_hasRealFix) {
      return NativeLocationPoint(
        latitude: _latitude,
        longitude: _longitude,
        heading: _heading,
      );
    }
    _startStallTimer();
    final fix = await _locationService.waitForFirstFix(timeout: timeout);
    if (fix != null) {
      _hasRealFix = true;
      _latitude = fix.latitude;
      _longitude = fix.longitude;
      _heading = fix.heading;
      _speed = fix.speed;
      unawaited(refreshAddress(force: true));
      notifyListeners();
    }
    return fix;
  }

  /// Resolves the current coordinates to a human-readable street/plot address via MapService.
  Future<String> refreshAddress({bool force = false}) async {
    if (!force && _address.isNotEmpty && NativeMapService.isGranularAddress(_address)) {
      return _address;
    }
    try {
      final detailed = await MapService.instance.reverseGeocodeDetailed(_latitude, _longitude);
      if (detailed != null) {
        final trimmed = detailed.formattedAddress.trim();
        if (trimmed.isNotEmpty &&
            !trimmed.startsWith('Location (') &&
            !trimmed.startsWith('Pinned Spot')) {
          if (detailed.isGranular ||
              NativeMapService.isGranularAddress(trimmed) ||
              _address.isEmpty ||
              !NativeMapService.isGranularAddress(_address)) {
            _detailedAddress = detailed;
            _address = trimmed;
            notifyListeners();
          }
        }
      }
    } catch (_) {}
    return _address;
  }

  /// Whether foreground location permission is currently granted.
  Future<bool> hasPermission() => _locationService.checkPermission();

  /// `null` when no native location platform is available (unit tests).
  Future<bool?> permissionStatus() => _locationService.permissionStatus();

  /// Launches the OS runtime location prompt. Call ONLY from the "Continue"
  /// button of the in-app prominent disclosure (see PermissionDisclosures).
  Future<bool> requestPermission() async {
    final granted = await _locationService.requestPermission();
    if (granted) {
      // Kick an immediate fix now that we are allowed to read GPS.
      unawaited(_locationService.startLiveTracking());
    }
    return granted;
  }

  /// Whether background ("all the time") location permission is currently granted.
  Future<bool> hasBackgroundPermission() =>
      _locationService.checkBackgroundPermission();

  /// `null` when no native location platform is available (unit tests).
  Future<bool?> backgroundPermissionStatus() =>
      _locationService.backgroundPermissionStatus();

  /// Launches the OS background location permission prompt. Call ONLY from the
  /// "Continue" button of the in-app background location prominent disclosure.
  Future<bool> requestBackgroundPermission() =>
      _locationService.requestBackgroundPermission();

  LocationTrackingMode get trackingMode => _trackingMode;

  /// Sets adaptive GPS polling mode to preserve battery.
  /// Use [LocationTrackingMode.highAccuracy] during active trips or online driver navigation;
  /// use [LocationTrackingMode.balanced] during idle map browsing or rider destination entry.
  void setTrackingMode(LocationTrackingMode mode) {
    if (_trackingMode == mode) return;
    _trackingMode = mode;
    if (_isBroadcasting) {
      if (mode == LocationTrackingMode.idle) {
        _locationService.stopLiveTracking();
      } else {
        _locationService.startLiveTracking(
          mode: mode == LocationTrackingMode.highAccuracy
              ? 'high_accuracy'
              : 'balanced',
        );
      }
    }
  }

  /// Pauses continuous satellite tracking when the app is obscured/backgrounded.
  void pauseTracking() {
    _locationService.stopLiveTracking();
  }

  /// Resumes adaptive tracking when returning to foreground.
  void resumeTracking() {
    if (_trackingMode != LocationTrackingMode.idle && _isBroadcasting) {
      _locationService.startLiveTracking(
        mode: _trackingMode == LocationTrackingMode.highAccuracy
            ? 'high_accuracy'
            : 'balanced',
      );
    }
  }

  void startBroadcaster({LocationTrackingMode mode = LocationTrackingMode.balanced}) {
    _trackingMode = mode;
    _startStallTimer();
    _locationService.startLiveTracking(
      mode: mode == LocationTrackingMode.highAccuracy
          ? 'high_accuracy'
          : 'balanced',
    );
    _isBroadcasting = true;
    notifyListeners();
  }

  void _startStallTimer() {
    _stallTimer?.cancel();
    if (_hasRealFix || !_diagnostics.isAggressiveOem) {
      _isGpsStalled = false;
      return;
    }
    _stallTimer = Timer(const Duration(seconds: 6), () {
      if (!_hasRealFix && _diagnostics.isAggressiveOem) {
        _isGpsStalled = true;
        notifyListeners();
      }
    });
  }

  void clearGpsStall() {
    _stallTimer?.cancel();
    _isGpsStalled = false;
    notifyListeners();
  }

  Future<OemLocationDiagnostics> refreshDiagnostics() async {
    try {
      final d = await _locationService.getLocationDiagnostics();
      _diagnostics = d;
      if (d.isAggressiveOem && !_hasRealFix) {
        _startStallTimer();
      }
      notifyListeners();
      if (d.isLocationCompletelyDisabled) {
        unawaited(promptLocationAccuracy());
      }
      return d;
    } catch (_) {
      return _diagnostics;
    }
  }

  Future<bool> promptLocationAccuracy() =>
      _locationService.promptLocationAccuracy();

  Future<bool> requestIgnoreBatteryOptimizations() =>
      _locationService.requestIgnoreBatteryOptimizations();

  Future<bool> openOemAutoStartSettings() =>
      _locationService.openOemAutoStartSettings();

  Future<bool> checkAndPromptOemFixIfNeeded(
    BuildContext context, {
    bool isDriverOnline = false,
  }) async {
    await refreshDiagnostics();
    if (!context.mounted) return false;
    if (!_diagnostics.isAggressiveOem) return false;

    final shouldPrompt = (isDriverOnline && !_diagnostics.isIgnoringBatteryOptimizations) ||
        _isGpsStalled;

    if (!shouldPrompt) return false;

    final storage = NativeStorageService();
    final now = DateTime.now().millisecondsSinceEpoch;
    final lastPrompt = await storage.getInt('oem_fix_prompt_last_shown') ?? 0;

    final cooldownMs = _isGpsStalled ? 30 * 60 * 1000 : 24 * 60 * 60 * 1000;
    if (now - lastPrompt < cooldownMs) {
      return false;
    }

    if (!context.mounted) return false;
    await storage.setInt('oem_fix_prompt_last_shown', now);
    if (!context.mounted) return false;

    await OemLocationFixSheet.show(
      context,
      diagnostics: _diagnostics,
      onIgnoredBattery: () async {
        await requestIgnoreBatteryOptimizations();
        await refreshDiagnostics();
      },
      onOpenedAutoStart: () async {
        await openOemAutoStartSettings();
      },
      onEnabledAccuracy: () async {
        await promptLocationAccuracy();
        await refreshDiagnostics();
      },
      onDismiss: () {
        clearGpsStall();
      },
    );
    return true;
  }

  void stopBroadcaster() {
    _locationService.stopBroadcasting();
    _isBroadcasting = false;
    notifyListeners();
  }

  void updatePosition(double lat, double lng, {double? heading}) {
    _latitude = lat;
    _longitude = lng;
    if (heading != null) _heading = heading;
    _hasRealFix = true;
    _locationService.updatePosition(lat, lng, heading: heading);
    notifyListeners();
  }

  @override
  void dispose() {
    _stallTimer?.cancel();
    stopBroadcaster();
    _subscription?.cancel();
    _locationService.dispose();
    super.dispose();
  }
}