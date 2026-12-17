import 'dart:async';
import 'package:flutter/material.dart';
import 'package:swiftride/services/location_service.dart';
import '../core/constants/app_constants.dart';
import '../core/services/app_diagnostic_log_service.dart';
import '../core/utils/geohash_util.dart';
import '../core/utils/global_region_registry.dart';
import '../domain/models/location_point_model.dart';
import '../domain/models/vehicle_type.dart';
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
  double _currentSpeedKmh = 0.0;
  double? _accuracyMeters;
  double? _prevLat;
  double? _prevLng;
  DateTime? _prevTimestamp;
  VehicleType _vehicleType = VehicleType.car;
  VehicleMotionState _motionState = VehicleMotionState.atRest;
  NetworkFusionReason _networkFusionReason = NetworkFusionReason.coldStart;
  final List<LocationUpdate> _recentFixes = [];
  int _consecutiveMovingGnssFixes = 0;
  DateTime? _lastValidGnssTimestamp;
  DateTime? _lastMovedTimestamp;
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
  Timer? _fallbackRetryTimer;
  int _fallbackRetryAttempt = 0;
  String? _isoCountryCode;
  LocationIssueType _issueType = LocationIssueType.none;
  String _issueTitle = '';
  String _issueMessage = '';
  int _issueVersion = 0;

  /// Invoked on every location update. The driver cockpit uses this to publish
  /// telemetry to the backend while a trip is active.
  void Function(double latitude, double longitude, double heading)? onLocationUpdate;

  LocationProvider({
    LocationService? locationService,
    bool autoStart = true,
  }) : _locationService = locationService ?? LocationService() {
    _hasRealFix = _locationService.hasRealFix;
    unawaited(refreshDiagnostics());
    unawaited(_hydrateLastKnownLocation());

    _subscription = _locationService.locationStream.listen((update) {
      _processIncomingFix(update);
      final wasFirst = !_hasRealFix;
      _hasRealFix = true;
      _fallbackRetryTimer?.cancel();
      _fallbackRetryAttempt = 0;
      _stallTimer?.cancel();
      _isGpsStalled = false;
      _isoCountryCode =
          GlobalRegionRegistry.resolveFromCoordinates(update.latitude, update.longitude)?.isoCode ??
              _isoCountryCode;
      unawaited(_persistLastKnownLocation(update.latitude, update.longitude, iso: _isoCountryCode));
      if (_issueType != LocationIssueType.none &&
          _issueType != LocationIssueType.approximateOnly) {
        _issueType = LocationIssueType.none;
        _issueTitle = '';
        _issueMessage = '';
      }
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
      final bindingName = WidgetsBinding.instance.runtimeType.toString();
      if (!bindingName.contains('Test') && !bindingName.contains('Automated')) {
        _scheduleFallbackRetry();
      }
    }
  }

  static const String _kLastLatKey = 'last_known_lat';
  static const String _kLastLngKey = 'last_known_lng';
  static const String _kLastCountryIsoKey = 'last_known_country_iso';
  static const String _kLastAddressKey = 'last_known_address';

  bool get isUsingFallbackLocation => !_hasRealFix;
  String? get isoCountryCode => _isoCountryCode;
  RegionConfig get activeRegion =>
      GlobalRegionRegistry.resolveFromIso(_isoCountryCode) ??
      GlobalRegionRegistry.resolveFromCoordinatesOrFallback(_latitude, _longitude);

  Future<Map<String, String>> getDeviceRegionSignals() =>
      _locationService.getDeviceRegionSignals();

  Future<void> _hydrateLastKnownLocation() async {
    try {
      final storage = NativeStorageService();
      final lat = await storage.getDouble(_kLastLatKey);
      final lng = await storage.getDouble(_kLastLngKey);
      if (lat != null && lng != null && (lat != 0.0 || lng != 0.0) && !_hasRealFix) {
        final iso = await storage.getString(_kLastCountryIsoKey);
        final addr = await storage.getString(_kLastAddressKey);
        _latitude = lat;
        _longitude = lng;
        _isoCountryCode = (iso != null && iso.isNotEmpty)
            ? iso
            : GlobalRegionRegistry.resolveFromCoordinates(lat, lng)?.isoCode;
        if (addr != null && addr.isNotEmpty && _address.isEmpty) {
          _address = addr;
        }
        _hasRealFix = true;
        _fallbackRetryTimer?.cancel();
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> _persistLastKnownLocation(
    double lat,
    double lng, {
    String? iso,
    String? address,
  }) async {
    if (lat == 0.0 && lng == 0.0) return;
    try {
      final storage = NativeStorageService();
      await storage.setDouble(_kLastLatKey, lat);
      await storage.setDouble(_kLastLngKey, lng);
      if (iso != null && iso.isNotEmpty) {
        await storage.setString(_kLastCountryIsoKey, iso);
      }
      if (address != null && address.isNotEmpty) {
        await storage.setString(_kLastAddressKey, address);
      }
    } catch (_) {}
  }

  void _scheduleFallbackRetry() {
    if (_hasRealFix) return;
    const delays = [5, 15, 30];
    if (_fallbackRetryAttempt >= delays.length) return;
    final delaySec = delays[_fallbackRetryAttempt++];
    _fallbackRetryTimer?.cancel();
    _fallbackRetryTimer = Timer(Duration(seconds: delaySec), () {
      if (_hasRealFix) return;
      unawaited(evaluateLocationState(fetchIfReady: true));
      _scheduleFallbackRetry();
    });
  }

  /// Re-triggers non-blocking acquisition when app returns to foreground while using fallback.
  void onAppResumed() {
    if (isUsingFallbackLocation) {
      unawaited(evaluateLocationState(fetchIfReady: true));
    }
  }

  /// Re-triggers non-blocking acquisition when connectivity returns while using fallback.
  void onConnectivityRestored() {
    if (isUsingFallbackLocation) {
      unawaited(evaluateLocationState(fetchIfReady: true));
    }
  }

  double get latitude => _latitude;
  double get longitude => _longitude;
  double get heading => _heading;
  double get speed => _speed;
  double get currentSpeedKmh => _currentSpeedKmh;
  double? get accuracyMeters => _accuracyMeters;
  VehicleType get vehicleType => _vehicleType;
  VehicleMotionState get motionState => _motionState;
  bool get isAtRest => _motionState == VehicleMotionState.atRest;
  NetworkFusionReason get networkFusionReason => _networkFusionReason;
  bool get isNetworkFusionActive => _networkFusionReason != NetworkFusionReason.none;

  void setVehicleType(VehicleType type) {
    if (_vehicleType != type) {
      _vehicleType = type;
      notifyListeners();
    }
  }

  /// Processes an incoming [LocationUpdate] through the 4-signal motion classifier
  /// and demand-gated Network fusion state machine.
  void _processIncomingFix(LocationUpdate update) {
    final effectiveAccuracy =
        update.accuracy ?? (_diagnostics.isApproximateOnly ? 50.0 : null);
    final isNetworkProvider = update.provider?.toLowerCase() == 'network';
    final isHealthyGnss =
        !isNetworkProvider && (effectiveAccuracy == null || effectiveAccuracy <= 25.0);

    // 1. Track sliding window of last 4 fixes (~6 s)
    _recentFixes.add(update);
    if (_recentFixes.length > 4) {
      _recentFixes.removeAt(0);
    }

    // 2. Network Speed Guard: never compute non-zero speed from network or >25m accuracy
    double filteredKmh = (isNetworkProvider ||
            (effectiveAccuracy != null && effectiveAccuracy > 25.0))
        ? 0.0
        : computeFilteredSpeedKmh(
            speedMps: update.speed,
            accuracyMeters: effectiveAccuracy,
            prevLat: _prevLat,
            prevLng: _prevLng,
            prevTimestamp: _prevTimestamp,
            currentLat: update.latitude,
            currentLng: update.longitude,
            currentTimestamp: update.timestamp,
          );

    // 3. Vehicle-class thresholds
    final isBike = _vehicleType == VehicleType.bike;
    final clampFloorKmh = isBike ? 2.0 : 2.5;
    final moveThresholdKmh = isBike ? 2.5 : 3.5;
    final minWindowDisplacementM = isBike ? 5.0 : 8.0;

    if (filteredKmh < clampFloorKmh) {
      filteredKmh = 0.0;
    }

    // Sliding-window net displacement & bearing variance check
    var windowDisplacementM = 0.0;
    var bearingVarianceDeg = 0.0;
    if (_recentFixes.length >= 2) {
      final oldest = _recentFixes.first;
      windowDisplacementM = GeohashUtil.distanceKm(
            oldest.latitude,
            oldest.longitude,
            update.latitude,
            update.longitude,
          ) *
          1000.0;
      bearingVarianceDeg = _computeBearingSpreadDeg(_recentFixes);
    }

    // Reject stationary bounce if displacement is tiny or bearing swings wildly (>65 deg)
    final isStationaryBounce = _recentFixes.length >= 3 &&
        (windowDisplacementM < minWindowDisplacementM || bearingVarianceDeg > 65.0);

    if (isHealthyGnss && filteredKmh >= moveThresholdKmh && !isStationaryBounce) {
      _consecutiveMovingGnssFixes++;
    } else if (filteredKmh == 0.0 || isStationaryBounce) {
      _consecutiveMovingGnssFixes = 0;
    }

    // 4. 4-signal classification + inertial tie-breaker for borderline speeds (2.0-4.5 km/h)
    final isBorderlineMoving = filteredKmh >= 2.0 &&
        filteredKmh <= 4.5 &&
        update.isDeviceVibratingOrMoving &&
        !isStationaryBounce;

    if (filteredKmh == 0.0 || isStationaryBounce) {
      _motionState = VehicleMotionState.atRest;
      filteredKmh = 0.0;
    } else if (_consecutiveMovingGnssFixes >= 2 || isBorderlineMoving) {
      _motionState = filteredKmh >= 12.0
          ? VehicleMotionState.moving
          : VehicleMotionState.crawling;
      _lastMovedTimestamp = update.timestamp;
    } else {
      // Single noisy fix without 2-fix confirmation stays atRest
      _motionState = VehicleMotionState.atRest;
      filteredKmh = 0.0;
    }

    // 5. Demand-Gated Network Fusion State Machine
    if (isHealthyGnss) {
      _lastValidGnssTimestamp = update.timestamp;
    }

    if (_lastValidGnssTimestamp == null) {
      _networkFusionReason = NetworkFusionReason.coldStart;
    } else if (_motionState == VehicleMotionState.atRest) {
      final restDuration = _lastMovedTimestamp != null
          ? update.timestamp.difference(_lastMovedTimestamp!)
          : Duration.zero;
      _networkFusionReason = restDuration.inSeconds > 45
          ? NetworkFusionReason.atRestBatterySaver
          : NetworkFusionReason.none;
    } else {
      final gnssAgeMs =
          update.timestamp.difference(_lastValidGnssTimestamp!).inMilliseconds;
      _networkFusionReason = gnssAgeMs > 5000
          ? NetworkFusionReason.urbanCanyonDropout
          : NetworkFusionReason.none;
    }

    // Freeze map marker rotation while atRest
    if (_motionState != VehicleMotionState.atRest) {
      _heading = update.heading;
    }

    _prevLat = update.latitude;
    _prevLng = update.longitude;
    _prevTimestamp = update.timestamp;
    _latitude = update.latitude;
    _longitude = update.longitude;
    _speed = update.speed;
    _accuracyMeters = effectiveAccuracy;
    _currentSpeedKmh = filteredKmh;
  }

  static double _computeBearingSpreadDeg(List<LocationUpdate> fixes) {
    if (fixes.length < 2) return 0.0;
    var minH = 360.0;
    var maxH = 0.0;
    for (final f in fixes) {
      final h = ((f.heading % 360.0) + 360.0) % 360.0;
      if (h < minH) minH = h;
      if (h > maxH) maxH = h;
    }
    final diff = maxH - minH;
    return diff > 180.0 ? 360.0 - diff : diff;
  }

  /// Computes filtered vehicle speed in km/h from live GNSS Doppler speed (`m/s`),
  /// falling back to timestamped Haversine displacement only when `speedMps < 0`.
  /// Applies a stationary deadband (`< 1.5 km/h` or `accuracy > 25m` -> `0.0`).
  static double computeFilteredSpeedKmh({
    required double speedMps,
    double? accuracyMeters,
    double? prevLat,
    double? prevLng,
    DateTime? prevTimestamp,
    double? currentLat,
    double? currentLng,
    DateTime? currentTimestamp,
  }) {
    if (accuracyMeters != null && accuracyMeters > 25.0) {
      return 0.0;
    }

    var speedKmh = 0.0;
    if (speedMps >= 0.0 && !speedMps.isNaN && !speedMps.isInfinite) {
      speedKmh = speedMps * 3.6;
    } else if (prevLat != null &&
        prevLng != null &&
        prevTimestamp != null &&
        currentLat != null &&
        currentLng != null &&
        currentTimestamp != null) {
      final dtSeconds =
          currentTimestamp.difference(prevTimestamp).inMilliseconds / 1000.0;
      if (dtSeconds >= 0.5 && dtSeconds <= 30.0) {
        final distMeters =
            GeohashUtil.distanceKm(prevLat, prevLng, currentLat, currentLng) *
                1000.0;
        speedKmh = (distMeters / dtSeconds) * 3.6;
      }
    }

    if (speedKmh < 1.5 || speedKmh.isNaN || speedKmh.isInfinite) {
      return 0.0;
    }
    return speedKmh.clamp(0.0, 180.0);
  }

  @visibleForTesting
  void setTelemetryForTesting({
    required double speedMps,
    double? accuracyMeters,
    double? latitude,
    double? longitude,
    double heading = 0.0,
    String? provider = 'gps',
    bool isDeviceVibratingOrMoving = false,
    DateTime? timestamp,
    bool useFullPipeline = false,
  }) {
    final now = timestamp ?? DateTime.now();
    final lat = latitude ?? _latitude;
    final lng = longitude ?? _longitude;
    if (useFullPipeline) {
      _processIncomingFix(
        LocationUpdate(
          latitude: lat,
          longitude: lng,
          heading: heading,
          speed: speedMps,
          accuracy: accuracyMeters,
          provider: provider,
          isDeviceVibratingOrMoving: isDeviceVibratingOrMoving,
          geohash: '',
          timestamp: now,
        ),
      );
      notifyListeners();
      return;
    }
    _currentSpeedKmh = computeFilteredSpeedKmh(
      speedMps: speedMps,
      accuracyMeters: accuracyMeters,
      prevLat: _prevLat,
      prevLng: _prevLng,
      prevTimestamp: _prevTimestamp,
      currentLat: lat,
      currentLng: lng,
      currentTimestamp: now,
    );
    _prevLat = lat;
    _prevLng = lng;
    _prevTimestamp = now;
    _latitude = lat;
    _longitude = lng;
    _speed = speedMps;
    _accuracyMeters = accuracyMeters;
    notifyListeners();
  }
  bool get isBroadcasting => _isBroadcasting;
  bool get hasRealFix => _hasRealFix;
  String get address => _address;
  NativeGeocodedAddress? get detailedAddress => _detailedAddress;
  OemLocationDiagnostics get diagnostics => _diagnostics;
  bool get isApproximateOnly => _diagnostics.isApproximateOnly;
  bool get isGpsStalled => _isGpsStalled;
  LocationIssueType get issueType => _issueType;
  String get issueTitle => _issueTitle;
  String get issueMessage => _issueMessage;
  int get issueVersion => _issueVersion;
  bool get hasResolvedRealLocation => _hasRealFix;
  LocationIssue get currentIssue => LocationIssue(
        type: _issueType,
        title: _issueTitle,
        message: _issueMessage,
      );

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

  /// Maps a [LocationIssueType] to its user-facing title and message and
  /// notifies listeners.
  void setLocationIssue(LocationIssueType type, {String? customMessage}) {
    if (type != LocationIssueType.none && type != _issueType) {
      AppDiagnosticLogService.instance.logWarning(
        tag: DiagnosticTag.gps,
        code: type.name,
        shortMessage: customMessage ?? 'Location issue: ${type.name}',
      );
    }
    final nextTitle = switch (type) {
      LocationIssueType.none => '',
      LocationIssueType.serviceDisabled => 'Location is Turned Off',
      LocationIssueType.permissionDenied => 'Location Permission Needed',
      LocationIssueType.permissionPermanentlyDenied =>
        'Location Permission Blocked',
      LocationIssueType.approximateOnly => 'Precise Location Turned Off',
      LocationIssueType.hardwareOrTimeout => 'Location Unavailable',
    };
    final nextMessage = customMessage ??
        switch (type) {
          LocationIssueType.none => '',
          LocationIssueType.serviceDisabled =>
            'Location is turned off on your phone. Please turn on Location to detect your pickup spot automatically, or enter your location manually.',
          LocationIssueType.permissionDenied =>
            'Location permission is required to find your pickup point automatically.',
          LocationIssueType.permissionPermanentlyDenied =>
            'Location permission is blocked in your phone settings. Allow Location access in Settings or enter your location manually.',
          LocationIssueType.approximateOnly =>
            'Precise Location is turned off, so your pickup pin may be inaccurate.',
          LocationIssueType.hardwareOrTimeout =>
            'Location is not working on your phone right now (GPS signal could not be acquired). Please enter your location manually.',
        };

    final changed = _issueType != type ||
        _issueTitle != nextTitle ||
        _issueMessage != nextMessage;
    _issueType = type;
    _issueTitle = nextTitle;
    _issueMessage = nextMessage;
    if (type != LocationIssueType.none && changed) {
      _issueVersion++;
    }
    if (changed) {
      notifyListeners();
    }
  }

  void clearLocationIssue() {
    setLocationIssue(LocationIssueType.none);
  }

  static LocationIssueType mapFetchStatusToIssueType(LocationFetchStatus status) {
    return switch (status) {
      LocationFetchStatus.ok => LocationIssueType.none,
      LocationFetchStatus.serviceDisabled => LocationIssueType.serviceDisabled,
      LocationFetchStatus.permissionDenied => LocationIssueType.permissionDenied,
      LocationFetchStatus.permissionPermanentlyDenied =>
        LocationIssueType.permissionPermanentlyDenied,
      LocationFetchStatus.approximateOnly => LocationIssueType.approximateOnly,
      LocationFetchStatus.timeout ||
      LocationFetchStatus.error =>
        LocationIssueType.hardwareOrTimeout,
    };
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
      _fallbackRetryTimer?.cancel();
      _fallbackRetryAttempt = 0;
      _isoCountryCode =
          GlobalRegionRegistry.resolveFromCoordinates(fix.latitude, fix.longitude)?.isoCode ??
              _isoCountryCode;
      unawaited(_persistLastKnownLocation(fix.latitude, fix.longitude, iso: _isoCountryCode));
      if (_diagnostics.isApproximateOnly) {
        setLocationIssue(LocationIssueType.approximateOnly);
      } else {
        clearLocationIssue();
      }
      unawaited(refreshAddress(force: true));
      notifyListeners();
    } else {
      await evaluateLocationState(fetchIfReady: false, markTimeoutOnReady: true);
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

  Future<bool> openAppSettings() => _locationService.openAppSettings();

  Future<bool> openLocationSettings() =>
      _locationService.openLocationSettings();

  Future<bool> requestIgnoreBatteryOptimizations() =>
      _locationService.requestIgnoreBatteryOptimizations();

  Future<bool> openOemAutoStartSettings() =>
      _locationService.openOemAutoStartSettings();

  /// Evaluates permissions, device location services, and GPS acquisition
  /// status, updating [issueType] with the exact root cause if unavailable.
  Future<LocationIssueType> evaluateLocationState({
    bool fetchIfReady = true,
    bool markTimeoutOnReady = false,
  }) async {
    try {
      final permStatus = await _locationService.permissionStatus();
      if (permStatus == null) {
        // Headless unit test without native channel handler: do not emit
        // spurious platform errors unless already set.
        return _issueType;
      }

      final diag = await _locationService.getLocationDiagnostics();
      _diagnostics = diag;

      if (diag.isLocationCompletelyDisabled) {
        setLocationIssue(LocationIssueType.serviceDisabled);
        return _issueType;
      }

      if (diag.isPermissionPermanentlyDenied) {
        setLocationIssue(LocationIssueType.permissionPermanentlyDenied);
        return _issueType;
      }

      if (!permStatus) {
        setLocationIssue(LocationIssueType.permissionDenied);
        return _issueType;
      }

      if (diag.isApproximateOnly) {
        setLocationIssue(LocationIssueType.approximateOnly);
        return _issueType;
      }

      if (fetchIfReady) {
        final res = await _locationService.fetchCurrentPositionDetailed();
        if (res.isOk && res.point != null) {
          _hasRealFix = true;
          _latitude = res.point!.latitude;
          _longitude = res.point!.longitude;
          _heading = res.point!.heading;
          _speed = res.point!.speed;
          clearLocationIssue();
          unawaited(refreshAddress(force: true));
          notifyListeners();
          return LocationIssueType.none;
        } else {
          final mapped = mapFetchStatusToIssueType(res.status);
          setLocationIssue(mapped);
          return mapped;
        }
      }

      if (markTimeoutOnReady && !_hasRealFix) {
        setLocationIssue(LocationIssueType.hardwareOrTimeout);
        return _issueType;
      }

      if (_hasRealFix) {
        clearLocationIssue();
      }
      return _issueType;
    } catch (_) {
      setLocationIssue(LocationIssueType.hardwareOrTimeout);
      return _issueType;
    }
  }

  /// Retries GPS acquisition and returns the resulting [LocationFetchResult].
  Future<LocationFetchResult> retryLocationResolution() async {
    final issue = await evaluateLocationState(fetchIfReady: true);
    if (issue == LocationIssueType.none && _hasRealFix) {
      return LocationFetchResult(
        LocationFetchStatus.ok,
        NativeLocationPoint(
          latitude: _latitude,
          longitude: _longitude,
          heading: _heading,
          speed: _speed,
        ),
      );
    }
    return LocationFetchResult(
      switch (issue) {
        LocationIssueType.none => LocationFetchStatus.ok,
        LocationIssueType.serviceDisabled =>
          LocationFetchStatus.serviceDisabled,
        LocationIssueType.permissionDenied =>
          LocationFetchStatus.permissionDenied,
        LocationIssueType.permissionPermanentlyDenied =>
          LocationFetchStatus.permissionPermanentlyDenied,
        LocationIssueType.approximateOnly =>
          LocationFetchStatus.approximateOnly,
        LocationIssueType.hardwareOrTimeout => LocationFetchStatus.timeout,
      },
    );
  }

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
    _fallbackRetryTimer?.cancel();
    stopBroadcaster();
    _subscription?.cancel();
    _locationService.dispose();
    super.dispose();
  }
}