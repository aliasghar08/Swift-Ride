import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/constants/app_constants.dart';
import '../../core/utils/async_queues.dart';
import '../../core/utils/geohash_util.dart';
import '../../core/utils/route_dp_optimizer.dart';
import '../../services/native_map_service.dart';
import '../../core/utils/distance_calculator.dart';
import '../../domain/models/cargo_details_model.dart';
import '../../domain/models/location_point_model.dart';
import '../../domain/models/passenger_preferences_model.dart';
import '../../domain/models/ride_model.dart';
import '../../providers/ride_provider.dart';
import '../../providers/safety_provider.dart';
import '../../services/firestore/firestore_safety_service.dart';
import '../../services/map_service.dart';
import '../../services/native/native_audio_service.dart';
import '../../services/native/native_device_service.dart';
import '../../services/native/native_launcher_service.dart';
import '../../services/native/native_notification_service.dart';
import '../../services/native/native_safety_service.dart';
import '../../domain/models/payment_rail.dart';
import '../../domain/models/vehicle_type.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../services/fuel_price_service.dart';
import '../../services/pricing_ml_service.dart';
import '../../services/coordinate_parser.dart';

/// ViewModel managing Rider UI state, address search, pin-dropping,
/// route polylines, PKR fare negotiation, and native safety integrations.
class RiderViewModel extends ChangeNotifier {
  final NativeDeviceService _deviceService;
  final NativeSafetyService _safetyService;
  final NativeNotificationService _notificationService;
  final NativeAudioService _audioService;
  final NativeLauncherService _launcherService;
  final MapService _mapService = MapService();
  final FirestoreSafetyService _safetyEvents = FirestoreSafetyService();
  final PricingMLService _pricingMLService = PricingMLService();

  final TextEditingController pickupController = TextEditingController();
  final TextEditingController dropoffController = TextEditingController();
  final TextEditingController fareController = TextEditingController();

  double? _aiSuggestedSweetSpot;
  VehicleType _selectedVehicleType = VehicleType.car;
  Map<VehicleType, double> _vehicleFares = const {};
  int _bookedSeats = 1;

  bool _autoNegotiate = false;
  double? _maxAutoFare;

  double _estimatedDistanceKm = 0;
  double _estimatedDurationMin = 0;

  List<RouteOption> _routes = [];
  int _selectedRouteIndex = 0;

  LocationPoint? _pickupLocation;
  LocationPoint? _dropoffLocation;
  final List<LocationPoint> _transitStops = [];
  String? _autoPrivateNotice;
  List<LatLng> _routePolyline = [];
  List<TrafficInterval> _routeTraffic = [];

  Timer? _routeDebounce;
  Timer? _cloudPricingDebounce;
  TripEconomics? _latestCloudEconomics;
  int _routeRequestId = 0;
  bool _fareTouchedByUser = false;
  bool _routeIsEstimated = false;
  String? _routeError;
  bool _isLoadingRoute = false;

  bool _isPinMode = false;
  LocationPoint? _tempPinLocation;
  LocationPoint? get tempPinLocation => _tempPinLocation;
  bool _isResolvingPinAddress = false;
  bool get isResolvingPinAddress => _isResolvingPinAddress;
  bool _isPinningPickup = true;
  bool get isPinningPickup => _isPinningPickup;
  PaymentRail _selectedRail = PaymentRail.fallback;
  bool _isDisposed = false;

  /// True once a real GPS-backed pickup has been set (either from the platform
  /// fix or from the user's own pin/search). False means "we don't actually
  /// know where the rider is" and callers must handle that.
  bool _hasPickupFromGps = false;
  String _bookingType = 'ride';
  CargoDetails? _pendingCargoDetails;
  bool _isScheduled = false;
  DateTime? _scheduledAt;
  String? _corridorTag;
  String? _pickupNote;
  String? _prefilledCargoRecipientName;
  String? _prefilledCargoRecipientPhone;

  String get bookingType => _bookingType;
  bool get isCargoMode => _bookingType == 'cargo';
  CargoDetails? get pendingCargoDetails => _pendingCargoDetails;
  bool get isScheduled => _isScheduled;
  DateTime? get scheduledAt => _scheduledAt;
  String? get corridorTag => _corridorTag;
  String? get pickupNote => _pickupNote;
  String? get prefilledCargoRecipientName => _prefilledCargoRecipientName;
  String? get prefilledCargoRecipientPhone => _prefilledCargoRecipientPhone;

  /// Applies a [SavedPlace] as destination (or pickup if [asPickup] is true),
  /// pre-filling Cargo recipient details if present on the preset.
  Future<void> applySavedPlace(SavedPlace place, {bool asPickup = false}) async {
    _prefilledCargoRecipientName = place.defaultCargoRecipientName;
    _prefilledCargoRecipientPhone = place.defaultCargoRecipientPhone;
    final point = LocationPoint(
      latitude: place.lat,
      longitude: place.lng,
      address: place.address,
    );
    if (asPickup) {
      await setPickup(point);
    } else {
      await setDestination(point);
    }
  }

  void setPickupNote(String? note) {
    final trimmed = note?.trim();
    final next = (trimmed == null || trimmed.isEmpty)
        ? null
        : (trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed);
    if (_pickupNote == next) return;
    _pickupNote = next;
    notifyListeners();
  }

  void setSchedule({
    required bool isScheduled,
    DateTime? scheduledAt,
    String? corridorTag,
  }) {
    _isScheduled = isScheduled;
    _scheduledAt = isScheduled
        ? (scheduledAt ?? DateTime.now().add(const Duration(minutes: 45)))
        : null;
    _corridorTag = corridorTag;
    notifyListeners();
  }

  void setBookingType(String type) {
    final next = type == 'cargo' ? 'cargo' : 'ride';
    if (_bookingType == next) return;
    _bookingType = next;
    if (next == 'ride') {
      _pendingCargoDetails = null;
    }
    notifyListeners();
  }

  void setCargoDetails(
    CargoDetails? details, {
    double? proposedFare,
    String? vehicleType,
  }) {
    _pendingCargoDetails = details;
    if (details != null) {
      _bookingType = 'cargo';
    }
    if (proposedFare != null && proposedFare >= 100) {
      fareController.text = proposedFare.toStringAsFixed(0);
      _fareTouchedByUser = true;
    }
    if (vehicleType != null && vehicleType.isNotEmpty) {
      _selectedVehicleType = VehicleTypeX.fromString(vehicleType);
    }
    notifyListeners();
  }

  RiderViewModel({
    NativeDeviceService? deviceService,
    NativeSafetyService? safetyService,
    NativeNotificationService? notificationService,
    NativeAudioService? audioService,
    NativeLauncherService? launcherService,
  })  : _deviceService = deviceService ?? NativeDeviceService(),
        _safetyService = safetyService ?? NativeSafetyService(),
        _notificationService = notificationService ?? NativeNotificationService(),
        _audioService = audioService ?? NativeAudioService(),
        _launcherService = launcherService ?? NativeLauncherService();

  bool get isPinMode => _isPinMode;
  bool get isLoadingRoute => _isLoadingRoute;
  LocationPoint? get destination => _dropoffLocation;
  LocationPoint? get pickup => _pickupLocation;
  PaymentRail get selectedRail => _selectedRail;
  String get selectedPaymentMethod => _selectedRail.label;
  double get estimatedDistanceKm => _estimatedDistanceKm;
  double get estimatedDurationMin => _estimatedDurationMin;
  List<LatLng> get routePolyline => _routePolyline;
  List<TrafficInterval> get routeTraffic => _routeTraffic;
  LocationPoint? get pickupLocation => _pickupLocation;
  LocationPoint? get dropoffLocation => _dropoffLocation;

  List<RouteOption> get routes => _routes;
  int get selectedRouteIndex => _selectedRouteIndex;
  RouteOption? get selectedRoute =>
      (_selectedRouteIndex >= 0 && _selectedRouteIndex < _routes.length)
          ? _routes[_selectedRouteIndex]
          : null;
  RouteEconomics? get selectedEconomics => selectedRoute?.economics;
  bool get fareTouchedByUser => _fareTouchedByUser;
  String? get routeError => _routeError;

  /// True once a genuine GPS (or explicit user-chosen) pickup exists.
  bool get hasPickupFromGps => _hasPickupFromGps;

  VehicleType get selectedVehicleType => _selectedVehicleType;
  Map<VehicleType, double> get vehicleFares => _vehicleFares;
  int get bookedSeats => _bookedSeats;

  bool _femaleDriverOnly = false;
  bool get femaleDriverOnly => _femaleDriverOnly;

  void setFemaleDriverOnly(bool value) {
    if (_femaleDriverOnly != value) {
      _femaleDriverOnly = value;
      _deviceService.triggerHaptic('selection');
      notifyListeners();
    }
  }

  String _seatPreference = 'Any';
  String get seatPreference => _seatPreference;

  List<String> _selectedSeatPositions = const ['Any Seat'];
  List<String> get selectedSeatPositions => List.unmodifiable(_selectedSeatPositions);

  /// Available seat positions in a standard 4-passenger vehicle.
  static const List<String> availableSeatPositions = [
    'Front Passenger',
    'Window Seat (Left)',
    'Window Seat (Right)',
    'Middle Seat',
    'Any Seat',
  ];

  void setSeatPreference(String pref) {
    if (_seatPreference != pref) {
      _seatPreference = pref;
      _selectedSeatPositions = [pref];
      _deviceService.triggerHaptic('selection');
      notifyListeners();
    }
  }

  /// Toggles selection of a specific seat position, allowing multi-seat selection
  /// up to [_bookedSeats] when multiple seats are booked (Cars and 7-Seater Vans).
  void toggleSeatPosition(String position) {
    final isMultiSeat = _selectedVehicleType == VehicleType.car || _selectedVehicleType == VehicleType.sevenSeater;
    if (!isMultiSeat) return;
    if (_bookedSeats == _selectedVehicleType.seats) return;

    final updated = List<String>.from(_selectedSeatPositions);

    if (position == 'Any Seat') {
      _selectedSeatPositions = const ['Any Seat'];
      _seatPreference = 'Any Seat';
    } else {
      updated.remove('Any Seat');
      updated.remove('Entire Car (All 4 Seats)');
      updated.remove('Entire Van (All 6 Seats)');

      if (updated.contains(position)) {
        if (updated.length > 1) {
          updated.remove(position);
        } else {
          updated.clear();
          updated.add('Any Seat');
        }
      } else {
        // Enforce maximum selection bounded by bookedSeats
        if (updated.length >= _bookedSeats) {
          updated.removeAt(0); // Rotate oldest selection
        }
        updated.add(position);
      }

      _selectedSeatPositions = updated;
      _seatPreference = updated.join(', ');
    }

    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  void setBookedSeats(int count) {
    final clamped = count.clamp(1, _selectedVehicleType.seats);
    if (_bookedSeats != clamped) {
      _bookedSeats = clamped;

      final isMultiSeat = _selectedVehicleType == VehicleType.car || _selectedVehicleType == VehicleType.sevenSeater;
      final entireLabel = _selectedVehicleType == VehicleType.sevenSeater
          ? 'Entire Van (All 6 Seats)'
          : 'Entire Car (All 4 Seats)';

      if (!isMultiSeat) {
        _selectedSeatPositions = const ['Any Seat'];
        _seatPreference = 'Any Seat';
      } else if (_bookedSeats == _selectedVehicleType.seats) {
        _selectedSeatPositions = [entireLabel];
        _seatPreference = entireLabel;
      } else {
        final current = List<String>.from(_selectedSeatPositions)
          ..remove('Entire Car (All 4 Seats)')
          ..remove('Entire Van (All 6 Seats)');
        if (current.isEmpty) {
          _selectedSeatPositions = const ['Any Seat'];
          _seatPreference = 'Any Seat';
        } else if (current.length > _bookedSeats) {
          _selectedSeatPositions = current.take(_bookedSeats).toList();
          _seatPreference = _selectedSeatPositions.join(', ');
        } else {
          _selectedSeatPositions = current;
          _seatPreference = current.join(', ');
        }
      }

      _recalculateRouteIfPossible();
      _deviceService.triggerHaptic('selection');
      notifyListeners();
    }
  }

  /// Rider's currently proposed/entered fare (sanitized with 50 PKR minimum).
  double get proposedFare {
    final parsed = double.tryParse(fareController.text);
    return (parsed == null || parsed < 50.0)
        ? (suggestedFare < 50.0 ? 50.0 : suggestedFare)
        : (parsed > 99999.0 ? 99999.0 : parsed);
  }

  bool get autoNegotiate => _autoNegotiate;
  bool get isAutoNegotiateEnabled => _autoNegotiate;
  double? get maxAutoFare => _maxAutoFare;
  double? get maxAutoAcceptFare => _maxAutoFare;

  void setAutoNegotiate(bool value, {double? maxFare}) {
    _autoNegotiate = value;
    if (!value) {
      _maxAutoFare = null;
    } else if (maxFare != null) {
      _maxAutoFare = math.min(maxFare, proposedFare);
    } else {
      _maxAutoFare = proposedFare;
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  void setMaxAutoFare(double maxFare) {
    _maxAutoFare = math.min(maxFare, proposedFare);
    notifyListeners();
  }

  /// Calculates real-time trip economics including fuel, mileage, maintenance, and driver profit.
  TripEconomics get currentTripEconomics {
    final parsed = double.tryParse(fareController.text);
    final fare = (parsed == null || parsed < 50.0 || parsed.isNaN || parsed.isInfinite)
        ? (suggestedFare < 50.0 ? 50.0 : suggestedFare)
        : (parsed > 99999.0 ? 99999.0 : parsed);
    final route = selectedRoute;
    final isCarOrVan = _selectedVehicleType == VehicleType.car || _selectedVehicleType == VehicleType.sevenSeater;
    return TripEconomics.calculate(
      distanceKm: route?.distanceKm ?? _estimatedDistanceKm,
      durationMin: route?.durationMin ?? _estimatedDurationMin,
      staticDurationMin: route?.staticDurationMin,
      trafficLevel: route?.trafficLevel,
      fare: fare,
      vehicleType: _selectedVehicleType,
      bookedSeats: _bookedSeats,
      isAiPredicted: true,
      acEnabled: isCarOrVan,
    );
  }

  TripEconomics? get latestCloudEconomics => _latestCloudEconomics;

  /// Immediately computes deterministic economics for zero-latency map-drag
  /// updates, then debounces the Gen 2 Cloud `predictTripEconomics` call by 500ms.
  TripEconomics predictEconomicsDebounced({
    int? overrideSeats,
    CarEngineTier? carEngineTier,
    bool? acEnabled,
    double? fuelPrice,
    int roadCondition = 1,
    VoidCallback? onCloudResolved,
  }) {
    final route = selectedRoute;
    final dist = route?.distanceKm ?? _estimatedDistanceKm;
    final dur = (route?.durationMin ?? _estimatedDurationMin).round();
    final seats = overrideSeats ?? _bookedSeats;
    final isCarOrVan = _selectedVehicleType == VehicleType.car ||
        _selectedVehicleType == VehicleType.sevenSeater;
    final effectiveAc = acEnabled ?? isCarOrVan;
    final price = fuelPrice ?? FuelPriceService().currentPrice.petrolPricePerL;

    final immediate = _pricingMLService.calculateDeterministicEconomics(
      distanceKm: dist,
      durationMin: dur,
      staticDurationMin: route?.staticDurationMin.round(),
      trafficLevel: route?.trafficLevel,
      vehicleType: _selectedVehicleType,
      bookedSeats: seats,
      fuelPrice: price,
      carEngineTier: carEngineTier,
      roadCondition: roadCondition,
      acEnabled: effectiveAc,
      stopCount: _transitStops.length,
    );
    _latestCloudEconomics = immediate;
    if (!_fareTouchedByUser) {
      fareController.text = immediate.totalFare.round().toString();
    }

    _cloudPricingDebounce?.cancel();
    _cloudPricingDebounce = Timer(const Duration(milliseconds: 500), () async {
      if (_isDisposed) return;
      final cloud = await predictTripEconomics(
        overrideSeats: overrideSeats,
        carEngineTier: carEngineTier,
        acEnabled: effectiveAc,
        fuelPrice: price,
        roadCondition: roadCondition,
      );
      if (_isDisposed) return;
      _latestCloudEconomics = cloud;
      if (!_fareTouchedByUser) {
        fareController.text = cloud.totalFare.round().toString();
      }
      onCloudResolved?.call();
      notifyListeners();
    });

    return immediate;
  }

  /// Asynchronously predicts trip economics using Gen 2 Cloud Function with pure-Dart fallback.
  Future<TripEconomics> predictTripEconomics({
    double? customFare,
    int? overrideSeats,
    CarEngineTier? carEngineTier,
    bool? acEnabled,
    double? fuelPrice,
    int roadCondition = 1,
  }) async {
    final route = selectedRoute;
    final dist = route?.distanceKm ?? _estimatedDistanceKm;
    final dur = (route?.durationMin ?? _estimatedDurationMin).round();
    final seats = overrideSeats ?? _bookedSeats;
    final isCarOrVan = _selectedVehicleType == VehicleType.car || _selectedVehicleType == VehicleType.sevenSeater;
    final effectiveAc = acEnabled ?? isCarOrVan;
    final livePrice = FuelPriceService().currentPrice;
    final price = fuelPrice ?? livePrice.petrolPricePerL;

    return await _pricingMLService.predictTripEconomics(
      distanceKm: dist,
      durationMin: dur,
      staticDurationMin: route?.staticDurationMin.round(),
      trafficLevel: route?.trafficLevel,
      vehicleType: _selectedVehicleType,
      bookedSeats: seats,
      fuelPrice: price,
      carEngineTier: carEngineTier,
      roadCondition: roadCondition,
      acEnabled: effectiveAc,
      pickupLat: _pickupLocation?.latitude,
      pickupLng: _pickupLocation?.longitude,
      stopCount: _transitStops.length,
    );
  }

  double get suggestedFare {
    if (_vehicleFares.containsKey(_selectedVehicleType)) {
      return _vehicleFares[_selectedVehicleType]!;
    }
    final baseFare = _aiSuggestedSweetSpot ??
        selectedEconomics?.riderFare ??
        DistanceCalculator.calculateSuggestedFare(_estimatedDistanceKm, _estimatedDurationMin);
    return _selectedVehicleType.calculateFare(baseFare);
  }

  double? get aiSuggestedSweetSpot => _aiSuggestedSweetSpot;

  void selectVehicleType(VehicleType type) {
    _selectedVehicleType = type;
    _bookedSeats = _bookedSeats.clamp(1, type.seats);
    final isMultiSeat = type == VehicleType.car || type == VehicleType.sevenSeater;
    if (!isMultiSeat) {
      _selectedSeatPositions = const ['Any Seat'];
      _seatPreference = 'Any';
    } else if (_bookedSeats == type.seats) {
      final entireLabel = type == VehicleType.sevenSeater
          ? 'Entire Van (All 6 Seats)'
          : 'Entire Car (All 4 Seats)';
      _selectedSeatPositions = [entireLabel];
      _seatPreference = entireLabel;
    } else if (_seatPreference.contains('Entire')) {
      _selectedSeatPositions = const ['Any Seat'];
      _seatPreference = 'Any';
    }
    final fare = _vehicleFares[type] ?? type.calculateFare(suggestedFare);
    fareController.text = fare.round().toString();
    _fareTouchedByUser = false;
    if (_autoNegotiate) {
      _maxAutoFare = proposedFare;
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  void applyAiSuggestedFare() {
    final fare = suggestedFare;
    fareController.text = fare.round().toString();
    _fareTouchedByUser = true;
    if (_autoNegotiate) {
      _maxAutoFare = proposedFare;
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  /// Sets the pickup address from a real device fix.
  ///
  /// Callers must pass actual coordinates obtained from
  /// `LocationProvider.waitForFirstFix()`. This method does NOT substitute
  /// invented coordinates — if the caller couldn't get a fix, it should not
  /// call this at all.
  Future<void> initializeFromCoordinates(double lat, double lng) async {
    // If the pickup is already set and is granular, do not overwrite unless moved significantly (> 50m)
    final currentPickup = _pickupLocation;
    final currentAddress = currentPickup?.address ?? '';
    final isAlreadyGranular = NativeMapService.isGranularAddress(currentAddress);

    if (currentPickup != null && isAlreadyGranular) {
      final dist = GeohashUtil.distanceKm(lat, lng, currentPickup.latitude, currentPickup.longitude);
      if (dist < 0.05) {
        return;
      }
    }

    _pickupLocation = LocationPoint(
      latitude: lat,
      longitude: lng,
      address: isAlreadyGranular ? currentAddress : 'Current Location',
    );
    _hasPickupFromGps = true;

    // Immediately populate the pickup input text so the user never sees a blank bar
    // while waiting for background geocoding.
    if (pickupController.text.trim().isEmpty ||
        pickupController.text == 'Current Location' ||
        !NativeMapService.isGranularAddress(pickupController.text)) {
      pickupController.text = isAlreadyGranular ? currentAddress : 'Current Location';
    }

    // Trigger route calculation immediately without waiting for reverse-geocoding
    _recalculateRouteIfPossible();
    notifyListeners();

    // Reverse geocode in the background; when it resolves, update the text to the precise address.
    try {
      final realAddress = await _mapService.reverseGeocode(lat, lng);
      if (_isDisposed) return;
      if (realAddress.isNotEmpty &&
          !realAddress.startsWith('Location (') &&
          !realAddress.startsWith('Pinned Spot')) {
        // Only accept if it is granular or if current pickup address is not granular
        if (NativeMapService.isGranularAddress(realAddress) ||
            !NativeMapService.isGranularAddress(_pickupLocation?.address)) {
          pickupController.text = realAddress;
          _pickupLocation = _pickupLocation!.copyWith(address: realAddress);
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('[RiderViewModel] reverseGeocode failed: $e');
    }
  }

  /// Updates the pickup address if the provided [newAddress] is granular and the current pickup is not.
  void updatePickupAddressIfBetter(String newAddress) {
    if (_isDisposed) return;
    final trimmed = newAddress.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('Location (') ||
        trimmed.startsWith('Pinned Spot') ||
        trimmed == 'Current Location') {
      return;
    }
    final currentAddr = _pickupLocation?.address ?? '';
    if (NativeMapService.isGranularAddress(trimmed) &&
        !NativeMapService.isGranularAddress(currentAddr)) {
      _pickupLocation = (_pickupLocation ?? LocationPoint(
        latitude: AppConstants.defaultLat,
        longitude: AppConstants.defaultLng,
        address: trimmed,
      )).copyWith(address: trimmed);
      pickupController.text = trimmed;
      notifyListeners();
    }
  }

  void startPinPicker({bool isPickup = true, LocationPoint? initialPoint}) {
    _isPinMode = true;
    _isPinningPickup = isPickup;
    _tempPinLocation = initialPoint ?? (isPickup ? _pickupLocation : _dropoffLocation);
    _deviceService.triggerHaptic('light');
    notifyListeners();
  }

  void cancelPinPicker() {
    _isPinMode = false;
    _tempPinLocation = null;
    _isResolvingPinAddress = false;
    _deviceService.triggerHaptic('light');
    notifyListeners();
  }

  void togglePinMode({bool isPickup = true}) {
    if (_isPinMode) {
      confirmPinLocation();
    } else {
      startPinPicker(isPickup: isPickup);
    }
  }

  int _geocodeRequestId = 0;

  Future<void> updatePinnedCoordinates(double lat, double lng) async {
    final reqId = ++_geocodeRequestId;
    _isResolvingPinAddress = true;
    _tempPinLocation = LocationPoint(
      latitude: lat,
      longitude: lng,
      address: _tempPinLocation?.address ?? 'Pinning location...',
    );
    notifyListeners();

    try {
      final panAddress = await _mapService.panReverseGeocode(lat, lng);
      if (_isDisposed || reqId != _geocodeRequestId) return;

      var resolvedAddress = panAddress;
      final needsRooftopUpgrade = resolvedAddress.isEmpty ||
          resolvedAddress.startsWith('Near ') ||
          RegExp(r'^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,5}')
              .hasMatch(resolvedAddress);

      if (needsRooftopUpgrade) {
        final fullAddress = await _mapService.reverseGeocode(lat, lng);
        if (_isDisposed || reqId != _geocodeRequestId) return;
        if (fullAddress.isNotEmpty &&
            !RegExp(r'^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,5}')
                .hasMatch(fullAddress)) {
          resolvedAddress = fullAddress;
        }
      }

      _tempPinLocation = LocationPoint(
        latitude: lat,
        longitude: lng,
        address: resolvedAddress.isNotEmpty
            ? resolvedAddress
            : CoordinateParser.formatOfflineGeotag(lat, lng),
      );
    } on ConflatedSupersededException {
      return;
    } catch (e) {
      debugPrint('[RiderViewModel] reverseGeocode failed: $e');
    } finally {
      if (!_isDisposed && reqId == _geocodeRequestId) {
        _isResolvingPinAddress = false;
        notifyListeners();
      }
    }
  }

  void confirmPinLocation() {
    final chosen = _tempPinLocation;
    if (chosen != null) {
      if (_isPinningPickup) {
        setPickup(chosen);
      } else {
        setDestination(chosen);
      }
    }
    _isPinMode = false;
    _tempPinLocation = null;
    _isResolvingPinAddress = false;
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  static const int _maxRouteUndoDepth = 5;
  final List<({LocationPoint? pickup, LocationPoint? dropoff, List<LocationPoint> stops})>
      _routeUndoStack = [];

  bool get canUndoRouteEdit => _routeUndoStack.isNotEmpty;

  void _pushRouteUndoSnapshot() {
    if (_routeUndoStack.length >= _maxRouteUndoDepth) {
      _routeUndoStack.removeAt(0);
    }
    _routeUndoStack.add((
      pickup: _pickupLocation,
      dropoff: _dropoffLocation,
      stops: List<LocationPoint>.from(_transitStops),
    ));
  }

  /// Restores the most recent pickup, drop-off, and transit stop snapshot
  /// from the LIFO undo stack.
  Future<bool> undoLastRouteEdit() async {
    if (_routeUndoStack.isEmpty) return false;
    final snap = _routeUndoStack.removeLast();
    _pickupLocation = snap.pickup;
    pickupController.text = snap.pickup?.address ?? '';
    _dropoffLocation = snap.dropoff;
    dropoffController.text = snap.dropoff?.address ?? '';
    _transitStops
      ..clear()
      ..addAll(snap.stops);
    if (_transitStops.isEmpty) {
      _autoPrivateNotice = null;
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
    if (_pickupLocation != null && _dropoffLocation != null) {
      await autoFetchRoute();
    }
    return true;
  }

  Future<void> setPickup(LocationPoint point) async {
    _pushRouteUndoSnapshot();
    _pickupLocation = point;
    pickupController.text = point.address;
    _hasPickupFromGps = true;
    notifyListeners();

    if (_dropoffLocation != null) {
      await autoFetchRoute();
    }
  }

  Future<void> setDestination(LocationPoint point) async {
    _pushRouteUndoSnapshot();
    _dropoffLocation = point;
    dropoffController.text = point.address;
    notifyListeners();

    if (_pickupLocation != null) {
      await autoFetchRoute();
    }
  }

  Future<void> setDropoff(LocationPoint point) async {
    await setDestination(point);
  }

  /// Preserves or restores pickup, destination, fare, and route state from a
  /// cancelled [ride] so cancelling a ride returns one step back to the route &
  /// fare proposal sheet instead of resetting to a blank home screen.
  Future<void> restoreFromCancelledRide(RideModel ride) async {
    _pickupLocation ??= ride.pickup;
    if (pickupController.text.trim().isEmpty) {
      pickupController.text = ride.pickup.address;
    }
    _dropoffLocation ??= ride.dropoff;
    if (dropoffController.text.trim().isEmpty) {
      dropoffController.text = ride.dropoff.address;
    }
    if (ride.distanceKm > 0 && _estimatedDistanceKm <= 0) {
      _estimatedDistanceKm = ride.distanceKm;
    }
    if (ride.durationMin > 0 && _estimatedDurationMin <= 0) {
      _estimatedDurationMin = ride.durationMin;
    }
    if (ride.offeredFare > 0) {
      fareController.text = ride.offeredFare.round().toString();
      _fareTouchedByUser = true;
    }
    notifyListeners();
    if (_routes.isEmpty && _pickupLocation != null && _dropoffLocation != null) {
      await autoFetchRoute();
    }
  }

  /// Restores the exact `Pickup -> [Stops] -> Drop-off` itinerary, vehicle type,
  /// and seat count from a historical [ride] and fetches a live route & AI fare.
  Future<void> repeatRideFromHistory(RideModel ride) async {
    _pushRouteUndoSnapshot();
    _pickupLocation = ride.pickup;
    pickupController.text = ride.pickup.address;
    _dropoffLocation = ride.dropoff;
    dropoffController.text = ride.dropoff.address;
    _transitStops
      ..clear()
      ..addAll(ride.stops.map((s) => s.location));
    _selectedVehicleType = VehicleTypeX.fromString(ride.vehicleType);
    _bookedSeats = ride.bookedSeats.clamp(1, _selectedVehicleType.seats);
    _pickupNote = ride.pickupNote;
    _hasPickupFromGps = false;
    _fareTouchedByUser = false;
    notifyListeners();
    await autoFetchRoute();
  }

  /// Swaps origin and destination (`Drop-off -> [Reversed Stops] -> Pickup`)
  /// from a historical [ride] and computes a fresh return route & AI fare.
  Future<void> bookReturnRideFromHistory(RideModel ride) async {
    _pushRouteUndoSnapshot();
    _pickupLocation = ride.dropoff;
    pickupController.text = ride.dropoff.address;
    _dropoffLocation = ride.pickup;
    dropoffController.text = ride.pickup.address;
    _transitStops
      ..clear()
      ..addAll(ride.stops.reversed.map((s) => s.location));
    _selectedVehicleType = VehicleTypeX.fromString(ride.vehicleType);
    _bookedSeats = ride.bookedSeats.clamp(1, _selectedVehicleType.seats);
    _pickupNote = ride.pickupNote;
    _hasPickupFromGps = false;
    _fareTouchedByUser = false;
    notifyListeners();
    await autoFetchRoute();
  }

  /// Automatically fetches the route polyline and calculates AI sweet-spot pricing.
  Future<void> fetchRoute() => autoFetchRoute();

  /// Ordered intermediate transit stops (max 3).
  List<LocationPoint> get transitStops => List.unmodifiable(_transitStops);
  bool get hasTransitStops => _transitStops.isNotEmpty;
  bool get canAddTransitStop => _transitStops.length < 3;
  String? get autoPrivateNotice => _autoPrivateNotice;

  void clearAutoPrivateNotice() {
    if (_autoPrivateNotice != null) {
      _autoPrivateNotice = null;
      notifyListeners();
    }
  }

  /// Adds an intermediate transit stop (max 3). Automatically switches Shared
  /// Seat Pooling to Private/Full-Vehicle on multi-seat vehicles.
  Future<bool> addTransitStop(LocationPoint point) async {
    if (_transitStops.length >= 3) return false;
    _pushRouteUndoSnapshot();
    _transitStops.add(point);
    final isMultiSeat = _selectedVehicleType == VehicleType.car ||
        _selectedVehicleType == VehicleType.sevenSeater;
    if (isMultiSeat && _bookedSeats < _selectedVehicleType.seats) {
      _bookedSeats = _selectedVehicleType.seats;
      _seatPreference = _selectedVehicleType == VehicleType.sevenSeater
          ? 'Entire Van (All 6 Seats)'
          : 'Entire Car (All 4 Seats)';
      _selectedSeatPositions = [_seatPreference];
      _autoPrivateNotice =
          'Switched to Private ${_selectedVehicleType.title} for multi-stop trip';
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
    await autoFetchRoute();
    return true;
  }

  Future<void> updateTransitStop(int index, LocationPoint point) async {
    if (index < 0 || index >= _transitStops.length) return;
    _pushRouteUndoSnapshot();
    _transitStops[index] = point;
    _deviceService.triggerHaptic('selection');
    notifyListeners();
    await autoFetchRoute();
  }

  Future<void> removeTransitStop(int index) async {
    if (index < 0 || index >= _transitStops.length) return;
    _pushRouteUndoSnapshot();
    _transitStops.removeAt(index);
    if (_transitStops.isEmpty) {
      _autoPrivateNotice = null;
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
    await autoFetchRoute();
  }

  Future<void> reorderTransitStops(int oldIndex, int newIndex) async {
    if (oldIndex < 0 ||
        oldIndex >= _transitStops.length ||
        newIndex < 0 ||
        newIndex > _transitStops.length) {
      return;
    }
    var targetIndex = newIndex;
    if (oldIndex < targetIndex) {
      targetIndex -= 1;
    }
    if (oldIndex == targetIndex) return;
    _pushRouteUndoSnapshot();
    final item = _transitStops.removeAt(oldIndex);
    _transitStops.insert(targetIndex, item);
    _deviceService.triggerHaptic('selection');
    notifyListeners();
    await autoFetchRoute();
  }

  Future<void> clearTransitStops() async {
    if (_transitStops.isEmpty) return;
    _pushRouteUndoSnapshot();
    _transitStops.clear();
    _autoPrivateNotice = null;
    notifyListeners();
    await autoFetchRoute();
  }

  /// Evaluates Held-Karp Bitmask DP over [_transitStops] between pickup and dropoff.
  TransitOptimizationResult? get transitStopOptimization {
    final pickup = _pickupLocation;
    final dropoff = _dropoffLocation;
    if (pickup == null || dropoff == null || _transitStops.length < 2) {
      return null;
    }
    return RouteDpOptimizer.optimizeTransitStops(
      pickup: pickup,
      dropoff: dropoff,
      stops: _transitStops,
    );
  }

  /// Applies the Bitmask DP optimal transit stop ordering in 1 tap and refreshes route.
  Future<void> applyOptimalTransitStopOrder() async {
    final opt = transitStopOptimization;
    if (opt == null || opt.isAlreadyOptimal) return;
    _transitStops
      ..clear()
      ..addAll(opt.optimizedStops);
    _deviceService.triggerHaptic('selection');
    notifyListeners();
    await autoFetchRoute();
  }

  /// Alias for route calculation and AI sweet-spot fare prediction.
  Future<void> getDirections() => autoFetchRoute();

  Future<void> autoFetchRoute() async {
    final pickup = _pickupLocation;
    final dropoff = _dropoffLocation;
    if (pickup == null || dropoff == null) return;

    _routeDebounce?.cancel();
    _isLoadingRoute = true;
    _routeError = null;
    notifyListeners();

    try {
      final success = await _loadRoute(
        LatLng(pickup.latitude, pickup.longitude),
        LatLng(dropoff.latitude, dropoff.longitude),
      );
      if (success) {
        await calculateAiSweetSpotBid();
      }
    } catch (e) {
      debugPrint('[RiderViewModel] Auto route fetch error: $e');
    } finally {
      if (!_isDisposed) {
        _isLoadingRoute = false;
        notifyListeners();
      }
    }
  }

  Future<void> calculateAiSweetSpotBid() async {
    final sel = selectedRoute;
    if (sel == null || _estimatedDistanceKm <= 0) return;

    try {
      _vehicleFares = await _pricingMLService.computeFaresForAllVehicles(
        distanceKm: _estimatedDistanceKm,
        trafficMultiplier: _routeTraffic.isNotEmpty ? 1.25 : 1.15,
      );
      _aiSuggestedSweetSpot = _vehicleFares[_selectedVehicleType];
      if (!_fareTouchedByUser) {
        final fareToUse = _aiSuggestedSweetSpot ?? sel.economics.riderFare;
        fareController.text = fareToUse.round().toString();
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[RiderViewModel] AI pricing prediction error: $e');
    }
  }

  void _recalculateRouteIfPossible() {
    _routeDebounce?.cancel();
    _routeDebounce = Timer(const Duration(milliseconds: 400), () {
      autoFetchRoute();
    });
  }

  void selectRoute(int index) {
    if (index == _selectedRouteIndex || index < 0 || index >= _routes.length) {
      return;
    }
    _selectedRouteIndex = index;
    final sel = _routes[index];
    _routePolyline = sel.polylinePoints;
    _routeTraffic = sel.trafficIntervals;
    _estimatedDistanceKm = double.parse(sel.distanceKm.toStringAsFixed(1));
    _estimatedDurationMin = double.parse(sel.durationMin.toStringAsFixed(0));

    _pricingMLService.computeFaresForAllVehicles(
      distanceKm: _estimatedDistanceKm,
      trafficMultiplier: _routeTraffic.isNotEmpty ? 1.25 : 1.15,
    ).then((fares) {
      if (_isDisposed) return;
      _vehicleFares = fares;
      _aiSuggestedSweetSpot = fares[_selectedVehicleType];
      if (!_fareTouchedByUser && _aiSuggestedSweetSpot != null) {
        fareController.text = _aiSuggestedSweetSpot!.round().toString();
      }
      notifyListeners();
    }).catchError((e) {
      debugPrint('[RiderViewModel] AI Pricing ML error on route select: $e');
    });

    if (!_fareTouchedByUser) {
      fareController.text = sel.economics.riderFare.round().toString();
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  @visibleForTesting
  void setTestRoutes(List<RouteOption> routes, {int defaultIndex = 0}) {
    _routeDebounce?.cancel();
    _routeRequestId++;
    _routes = routes;
    _selectedRouteIndex = defaultIndex;
    if (_routes.isNotEmpty && _selectedRouteIndex < _routes.length) {
      final sel = _routes[_selectedRouteIndex];
      _routePolyline = sel.polylinePoints;
      _routeTraffic = sel.trafficIntervals;
      _estimatedDistanceKm = sel.distanceKm;
      _estimatedDurationMin = sel.durationMin;
    }
    notifyListeners();
  }

  Future<bool> _loadRoute(LatLng origin, LatLng dest) async {
    _routeError = null;
    final requestId = ++_routeRequestId;

    RoutePlan? plan;
    try {
      final waypointCoords = _transitStops
          .map((s) => LatLng(s.latitude, s.longitude))
          .toList();
      plan = await _mapService.fetchRoute(
        origin,
        dest,
        waypoints: waypointCoords,
      );
    } catch (e) {
      debugPrint('[RiderViewModel] route fetch failed: $e');
    }

    if (requestId != _routeRequestId) return false;

    if (plan == null || plan.routes.isEmpty) {
      _routes = [];
      _selectedRouteIndex = 0;
      _routePolyline = [];
      _routeTraffic = [];
      _estimatedDistanceKm = 0;
      _estimatedDurationMin = 0;
      _aiSuggestedSweetSpot = null;
      _routeError = 'Could not compute a route. Check your connection.';
      notifyListeners();
      return true;
    }

    _routeIsEstimated = false;
    _routes = plan.routes;
    _selectedRouteIndex =
        (plan.defaultIndex >= 0 && plan.defaultIndex < _routes.length)
            ? plan.defaultIndex
            : 0;

    debugPrint('[MAP-DEBUG] routes=${_routes.length} '
        'selected=$_selectedRouteIndex '
        'polylinePoints=${_routes.isNotEmpty ? _routes[_selectedRouteIndex].polylinePoints.length : 0}');

    final sel = selectedRoute;
    if (sel != null) {
      _routePolyline = sel.polylinePoints;
      _routeTraffic = sel.trafficIntervals;
      _estimatedDistanceKm = double.parse(sel.distanceKm.toStringAsFixed(1));
      _estimatedDurationMin = double.parse(sel.durationMin.toStringAsFixed(0));

      try {
        _aiSuggestedSweetSpot = await _pricingMLService.predictSuggestedBid(
          distanceKm: _estimatedDistanceKm,
          trafficMultiplier: _routeTraffic.isNotEmpty ? 1.25 : 1.15,
        );
      } catch (e) {
        debugPrint('[RiderViewModel] AI pricing prediction error: $e');
      }

      if (_isDisposed || requestId != _routeRequestId) return false;

      if (!_fareTouchedByUser) {
        final fareToUse = _aiSuggestedSweetSpot ?? sel.economics.riderFare;
        fareController.text = fareToUse.round().toString();
      }
    } else {
      _routePolyline = [];
      _routeTraffic = [];
      _estimatedDistanceKm = 0;
      _estimatedDurationMin = 0;
      _aiSuggestedSweetSpot = null;
    }

    notifyListeners();
    return true;
  }

  void quickIncrementFare(double increment) {
    _fareTouchedByUser = true;
    final cur = double.tryParse(fareController.text) ?? suggestedFare;
    final next = (cur + increment).round();
    fareController.text = (next < 50 ? 50 : (next > 99999 ? 99999 : next)).toString();
    if (_autoNegotiate) {
      _maxAutoFare = proposedFare;
    }
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  void markFareEditedByUser() {
    _fareTouchedByUser = true;
  }

  bool get routeIsEstimated => _routeIsEstimated;

  void selectPaymentMethod(PaymentRail rail) {
    if (!rail.isConfigured) return;
    _selectedRail = rail;
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  Future<bool> submitRideRequest({
    required RideProvider rideProv,
    String? riderId,
    bool? femaleDriverOnly,
    String? riderGender,
    String? bookingType,
    CargoDetails? cargoDetails,
  }) async {
    final effectiveBookingType = bookingType ?? _bookingType;
    final effectiveCargo = cargoDetails ?? _pendingCargoDetails;
    final parsed = double.tryParse(fareController.text);
    final fare = (parsed == null || parsed < 50.0 || parsed.isNaN || parsed.isInfinite)
        ? (suggestedFare < 50.0 ? 50.0 : suggestedFare)
        : (parsed > 99999.0 ? 99999.0 : parsed);
    _deviceService.triggerHaptic('medium');

    final pickup = _pickupLocation;
    final dropoff = _dropoffLocation;
    if (pickup == null || dropoff == null) {
      _deviceService.triggerHaptic('vibrate');
      return false;
    }

    final effectiveFemaleDriverOnly = femaleDriverOnly ?? _femaleDriverOnly;

    final rideId = await rideProv.requestRide(
      pickup: pickup,
      dropoff: dropoff,
      offeredFare: fare,
      distanceKm: _estimatedDistanceKm,
      durationMin: _estimatedDurationMin,
      vehicleType: _selectedVehicleType.id,
      bookedSeats: _bookedSeats,
      seatPreference: _seatPreference,
      isAutoNegotiateEnabled: _autoNegotiate,
      maxAutoAcceptFare: _autoNegotiate ? (_maxAutoFare != null ? math.min(_maxAutoFare!, fare) : fare) : null,
      riderId: riderId,
      femaleDriverOnly: effectiveFemaleDriverOnly,
      riderGender: riderGender,
      stops: _transitStops
          .asMap()
          .entries
          .map((e) => RideStop(stopIndex: e.key, location: e.value))
          .toList(),
      bookingType: effectiveBookingType,
      cargoDetails: effectiveBookingType == 'cargo' ? effectiveCargo : null,
      isScheduled: _isScheduled,
      scheduledAt: _scheduledAt,
      isIntercity: _estimatedDistanceKm >= 35.0 || (_corridorTag?.isNotEmpty ?? false),
      corridorTag: _corridorTag,
      pickupNote: _pickupNote,
    );

    if (rideId == null) {
      _deviceService.triggerHaptic('vibrate');
      return false;
    }

    _notificationService.showNotification(
      id: 201,
      title: effectiveFemaleDriverOnly ? 'Searching Female Captains' : 'Searching Drivers',
      body: 'Offer sent: PKR ${fare.toInt()} (2% Commission)',
    );
    return true;
  }

  /// Alias for submitRideRequest
  Future<bool> requestRide({
    required RideProvider rideProv,
    String? riderId,
    bool? femaleDriverOnly,
    String? riderGender,
  }) =>
      submitRideRequest(
        rideProv: rideProv,
        riderId: riderId,
        femaleDriverOnly: femaleDriverOnly,
        riderGender: riderGender,
      );

  void acceptDriverOffer(RideProvider rideProv, String offerId) {
    _deviceService.triggerHaptic('heavy');
    rideProv.acceptOffer(offerId);

    _notificationService.showNotification(
      id: 202,
      title: 'Driver Confirmed!',
      body: 'Driver is en route to pickup. Safe travels!',
    );
    _audioService.speak('Driver confirmed your ride.');
  }

  Future<SosDispatchResult> dispatchSos({
    required SafetyProvider safetyProv,
    required String rideId,
    required String userId,
    required double latitude,
    required double longitude,
  }) async {
    await _safetyService.triggerEmergencyHaptics();
    await _audioService.playAlertTone('siren');
    await _notificationService.showNotification(
      id: 999,
      title: 'EMERGENCY SOS ACTIVE',
      body: 'Broadcasting your live location to your contacts and driver.',
      channelId: 'swiftride_emergency',
    );

    final result = await _safetyEvents.triggerSos(
      rideId: rideId,
      latitude: latitude,
      longitude: longitude,
      message: 'Rider initiated emergency alert',
    );

    safetyProv.triggerSos(
      rideId: rideId,
      userId: userId,
      latitude: latitude,
      longitude: longitude,
      message: result.message,
    );

    return result;
  }

  Future<bool> sendEmergencySms({
    required String recipientPhone,
    required String messageText,
  }) {
    return _safetyService.sendEmergencySms(
      recipientPhone: recipientPhone,
      messageText: messageText,
    );
  }

  Future<bool> callDriver(String phone) async {
    if (phone.trim().isEmpty) return false;
    return await _launcherService.launchDialer(phone);
  }

  Future<bool> sendDriverSms({
    required String phone,
    String? message,
  }) async {
    if (phone.trim().isEmpty) return false;
    return await _launcherService.launchSms(
      phone,
      message: message ?? 'Hello! I am your SwiftRide passenger at the pickup location.',
    );
  }

  Future<bool> callPolice() async {
    return await _launcherService.launchDialer('15');
  }

  Future<String?> generateShareLink({
    required SafetyProvider safetyProv,
    required RideProvider rideProv,
  }) async {
    final ride = rideProv.activeRide;
    if (ride == null) return null;

    final url = await _safetyEvents.createShareLink(ride.id);
    if (url == null) return null;

    final token = Uri.tryParse(url)?.queryParameters['token'];
    if (token != null) rideProv.attachShareToken(token);

    _deviceService.triggerHaptic('light');
    return url;
  }

  @override
  void notifyListeners() {
    if (_isDisposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _routeDebounce?.cancel();
    _cloudPricingDebounce?.cancel();
    pickupController.dispose();
    dropoffController.dispose();
    fareController.dispose();
    super.dispose();
  }
}