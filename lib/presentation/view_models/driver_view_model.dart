import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/native/native_channel_constants.dart';
import '../../domain/models/demand_hotspot_model.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/ride_status.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../../providers/auth_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/location_provider.dart';
import '../../providers/ride_provider.dart';
import '../../services/fuel_price_service.dart';
import '../../services/native/native_audio_service.dart';
import '../../services/native/native_device_service.dart';
import '../../services/native/native_launcher_service.dart';
import '../../services/native/native_notification_service.dart';
import '../../services/native/native_storage_service.dart';
import '../../services/pricing_ml_service.dart';
import '../../services/native_map_service.dart';
import '../../core/config/app_config.dart';
import '../../core/utils/id_generator.dart';
import '../../services/firestore/firestore_driver_service.dart';
import '../../services/map_service.dart';

enum AutoAcceptMode {
  off,
  currentRate, // Auto-accept at rider's offered rate immediately
  aiValuation, // Auto-accept bids within ±5% of AI value
}

/// Valuation assessment for an incoming rider bid compared to the on-device AI sweet spot.
class AiValuationAnalysis {
  final double aiValuation;
  final double differencePercent;
  final bool isLow;
  final bool isSignificantlyLow;
  final bool isFair;
  final bool isHigh;
  final String tagMessage;

  const AiValuationAnalysis({
    required this.aiValuation,
    required this.differencePercent,
    required this.isLow,
    required this.isSignificantlyLow,
    required this.isFair,
    required this.isHigh,
    required this.tagMessage,
  });
}

/// ViewModel managing Driver Cockpit UI state, PIN verification inputs,
/// counter-bidding, native hardware wake locks, and AI market valuations.
class DriverViewModel extends ChangeNotifier {
  final NativeDeviceService _deviceService;
  final FirestoreDriverService _driverService;
  final NativeNotificationService _notificationService;
  final NativeAudioService _audioService;
  final NativeLauncherService _launcherService;
  final PricingMLService _pricingMLService;
  final NativeStorageService _storage;

  final TextEditingController pinController = TextEditingController();
  final TextEditingController counterFareController = TextEditingController();

  String? _pinErrorMessage;
  bool _isProcessingPayout = false;
  bool _isBiddingBusy = false;
  String? _payoutIdempotencyKey;
  bool _isDisposed = false;

  final Map<String, double> _aiMarketValuations = {};
  AutoAcceptMode _autoAcceptMode = AutoAcceptMode.off;
  final Set<String> _autoAcceptedRideIds = {};

  // Live Demand Hotspots & Repositioning
  bool _showHotspots = true;
  List<DemandHotspot> _demandHotspots = [];
  String? _repositioningNudge;
  DemandHotspot? _targetHotspot;

  // En-Route Dynamic Seat Pooling
  Map<String, dynamic>? _enRoutePoolOffer;
  bool _isAcceptingPoolOffer = false;

  bool get showHotspots => _showHotspots;
  List<DemandHotspot> get demandHotspots => List.unmodifiable(_demandHotspots);
  String? get repositioningNudge => _repositioningNudge;
  DemandHotspot? get targetHotspot => _targetHotspot;
  Map<String, dynamic>? get enRoutePoolOffer => _enRoutePoolOffer;
  bool get isAcceptingPoolOffer => _isAcceptingPoolOffer;

  void toggleHotspots() {
    _showHotspots = !_showHotspots;
    _deviceService.triggerHaptic('selection');
    notifyListeners();
  }

  void setTargetHotspot(DemandHotspot? hotspot) {
    _targetHotspot = hotspot;
    if (hotspot != null) {
      _repositioningNudge =
          'Navigating to ${hotspot.zoneName} (${hotspot.activeRequests} requests)';
    } else {
      _repositioningNudge = null;
    }
    notifyListeners();
  }

  void setDemandHotspots(List<DemandHotspot> hotspots) {
    _demandHotspots = hotspots;
    notifyListeners();
  }

  void dismissRepositioningNudge() {
    _repositioningNudge = null;
    _targetHotspot = null;
    notifyListeners();
  }

  /// Evaluates whether driver is idle in a cold zone with nearby high-demand hotspots.
  void evaluateRepositioningNudge({
    required double currentLat,
    required double currentLng,
    required bool isOnline,
    required Duration idleDuration,
  }) {
    if (!isOnline || idleDuration < const Duration(minutes: 10)) {
      if (_repositioningNudge != null) dismissRepositioningNudge();
      return;
    }

    // Check local demand at current position
    final nearbyHotspots = _demandHotspots
        .where((h) => !h.isExpired && h.distanceToKm(currentLat, currentLng) <= 1.5)
        .toList();
    final localScore = nearbyHotspots.isEmpty
        ? 0.0
        : nearbyHotspots.map((h) => h.demandScore).reduce(math.max);

    // If local demand is not cold (>= 0.25), no need to reposition
    if (localScore >= 0.25) {
      if (_repositioningNudge != null) dismissRepositioningNudge();
      return;
    }

    // Look for high-demand clusters (demandScore >= 0.65) within 4.0 km
    final candidates = _demandHotspots
        .where((h) =>
            !h.isExpired &&
            h.demandScore >= 0.65 &&
            h.distanceToKm(currentLat, currentLng) <= 4.0)
        .toList();

    if (candidates.isEmpty) {
      if (_repositioningNudge != null) dismissRepositioningNudge();
      return;
    }

    // Choose candidate with highest demandScore (tie-break closest)
    candidates.sort((a, b) {
      final scoreComp = b.demandScore.compareTo(a.demandScore);
      if (scoreComp != 0) return scoreComp;
      return a.distanceToKm(currentLat, currentLng).compareTo(b.distanceToKm(currentLat, currentLng));
    });

    final best = candidates.first;
    final distKm = best.distanceToKm(currentLat, currentLng);
    _targetHotspot = best;
    _repositioningNudge =
        'High demand nearby (${distKm.toStringAsFixed(1)} km) • Estimated +40% faster bookings. Tap to navigate.';
    notifyListeners();
  }

  void setEnRoutePoolOffer(Map<String, dynamic>? offer) {
    _enRoutePoolOffer = offer;
    if (offer != null) {
      _deviceService.triggerHaptic('heavy');
      _audioService.playAlertTone('beep');
    }
    notifyListeners();
  }

  void clearEnRoutePoolOffer() {
    _enRoutePoolOffer = null;
    notifyListeners();
  }

  /// Accepts an incoming en-route pool offer, merging into the driver's active trip.
  Future<bool> acceptEnRoutePoolOffer({
    required RideProvider rideProv,
    required String rideId,
    required String parentRideId,
  }) async {
    if (_isAcceptingPoolOffer) return false;
    _isAcceptingPoolOffer = true;
    notifyListeners();

    try {
      final ok = await rideProv.acceptPoolOffer(
        rideId: rideId,
        parentRideId: parentRideId,
      );
      if (ok) {
        _enRoutePoolOffer = null;
        _deviceService.triggerHaptic('success');
        _audioService.playAlertTone('success');
        _audioService.speak('Co-rider accepted. Waypoint added to your route.');
      }
      return ok;
    } catch (e) {
      debugPrint('[DriverViewModel] acceptEnRoutePoolOffer error: $e');
      return false;
    } finally {
      _isAcceptingPoolOffer = false;
      notifyListeners();
    }
  }

  /// Waypoint progression: gets the active (first uncompleted) waypoint on a pooled ride.
  Map<String, dynamic>? getActiveWaypoint(RideModel? ride) {
    if (ride == null || ride.waypoints.isEmpty) return null;
    for (final w in ride.waypoints) {
      if (w['completed'] != true) {
        return w;
      }
    }
    return null;
  }

  int getActiveWaypointIndex(RideModel? ride) {
    if (ride == null || ride.waypoints.isEmpty) return -1;
    for (int i = 0; i < ride.waypoints.length; i++) {
      if (ride.waypoints[i]['completed'] != true) {
        return i;
      }
    }
    return -1;
  }

  /// Verifies waypoint PIN (for pickups) or completes waypoint (for dropoffs).
  Future<bool> verifyAndCompleteWaypoint({
    required RideProvider rideProv,
    required String enteredPin,
    required AuthProvider authProv,
    required DriverProvider driverProv,
  }) async {
    final ride = rideProv.currentRide;
    if (ride == null) return false;

    final index = getActiveWaypointIndex(ride);
    if (index < 0) return false;

    final waypoint = ride.waypoints[index];
    final isPickup = waypoint['type'] == 'pickup';

    if (isPickup) {
      final expectedPin = waypoint['pin']?.toString() ?? '1234';
      if (enteredPin.trim() != expectedPin.trim()) {
        _pinErrorMessage = 'Invalid PIN for co-rider pickup.';
        _deviceService.triggerHaptic('vibrate');
        _audioService.playAlertTone('beep');
        notifyListeners();
        return false;
      }
    }

    _pinErrorMessage = null;
    pinController.clear();
    await rideProv.completeWaypoint(index);
    _deviceService.triggerHaptic('success');
    _audioService.playAlertTone('success');

    // Check if all waypoints are now completed
    final remainingIncomplete = rideProv.currentRide?.waypoints
            .where((w) => w['completed'] != true)
            .toList() ??
        [];

    if (remainingIncomplete.isEmpty) {
      // Complete overall trip
      await completeActiveTrip(
        rideProv: rideProv,
        driverProv: driverProv,
        authProv: authProv,
      );
    } else {
      _audioService.speak(
        isPickup ? 'Co-rider picked up. Heading to next stop.' : 'Stop completed.',
      );
      notifyListeners();
    }
    return true;
  }

  DriverViewModel({
    NativeDeviceService? deviceService,
    FirestoreDriverService? driverService,
    NativeNotificationService? notificationService,
    NativeAudioService? audioService,
    NativeLauncherService? launcherService,
    PricingMLService? pricingMLService,
    NativeStorageService? storage,
  })  : _deviceService = deviceService ?? NativeDeviceService(),
        _driverService = driverService ?? FirestoreDriverService(),
        _notificationService = notificationService ?? NativeNotificationService(),
        _audioService = audioService ?? NativeAudioService(),
        _launcherService = launcherService ?? NativeLauncherService(),
        _pricingMLService = pricingMLService ?? PricingMLService(),
        _storage = storage ?? NativeStorageService();

  String? get pinErrorMessage => _pinErrorMessage;
  bool get isProcessingPayout => _isProcessingPayout;
  bool get isBiddingBusy => _isBiddingBusy;
  AutoAcceptMode get autoAcceptMode => _autoAcceptMode;

  /// Backward-compatible getter for AI valuation auto-accept.
  bool get autoAcceptAiValuedRides => _autoAcceptMode == AutoAcceptMode.aiValuation;

  /// Whether auto-acceptance at current offered rate is active.
  bool get autoAcceptCurrentRate => _autoAcceptMode == AutoAcceptMode.currentRate;

  void setAutoAcceptMode(AutoAcceptMode mode) {
    if (_autoAcceptMode != mode) {
      _autoAcceptMode = mode;
      _deviceService.triggerHaptic('selection');
      notifyListeners();
    }
  }

  void toggleAutoAcceptAiValuedRides(bool value) {
    _autoAcceptMode = value ? AutoAcceptMode.aiValuation : AutoAcceptMode.off;
    notifyListeners();
  }

  void toggleAutoAcceptCurrentRate(bool value) {
    _autoAcceptMode = value ? AutoAcceptMode.currentRate : AutoAcceptMode.off;
    notifyListeners();
  }

  /// Returns cached AI market valuation for a ride, if computed.
  double? getCachedAiValuation(String rideId) => _aiMarketValuations[rideId];

  /// Asynchronously evaluates or returns cached AI market valuation for a ride.
  Future<double> getOrCalculateAiValuation(
    RideModel ride, {
    String? vehicleModel,
    CarEngineTier? carEngineTier,
  }) async {
    if (_aiMarketValuations.containsKey(ride.id)) {
      return _aiMarketValuations[ride.id]!;
    }

    final distance = ride.distanceKm > 0.1 ? ride.distanceKm : 5.0;
    final fare = await _pricingMLService.predictSuggestedBid(
      distanceKm: distance,
      carModel: vehicleModel,
    );

    _aiMarketValuations[ride.id] = fare;
    if (!_isDisposed) {
      notifyListeners();
    }
    return fare;
  }

  /// Predicts comprehensive multi-output trip economics (fuel liters, maintenance wear, fair fare)
  /// using the driver's vehicle engine tier, AC status, and real-time fuel prices.
  Future<TripEconomics> predictTripEconomics({
    required RideModel ride,
    String? vehicleModel,
    CarEngineTier? carEngineTier,
    bool? acEnabled,
    double? fuelPrice,
    int roadCondition = 1,
    double? platformFeeRate,
  }) async {
    final vType = VehicleTypeX.fromString(ride.vehicleType);
    final tier = carEngineTier ??
        (vType == VehicleType.car ? CarEngineTierX.fromCarModel(vehicleModel) : null);
    final effectiveAc = acEnabled ?? (vType == VehicleType.car);
    final distance = ride.distanceKm > 0.1 ? ride.distanceKm : 5.0;
    final duration = ride.durationMin > 0 ? ride.durationMin.round() : (distance * 2.0).round();
    final price = fuelPrice ?? FuelPriceService().currentPrice.petrolPricePerL;

    return await _pricingMLService.predictTripEconomics(
      distanceKm: distance,
      durationMin: duration,
      vehicleType: vType,
      bookedSeats: ride.bookedSeats,
      fuelPrice: price,
      carModel: vehicleModel,
      carEngineTier: tier,
      roadCondition: roadCondition,
      acEnabled: effectiveAc,
      platformFeeRate: platformFeeRate,
    );
  }

  final Map<String, RoutePlan> _cachedRoutePlans = {};

  /// Returns cached RoutePlan for a ride if already loaded.
  RoutePlan? getCachedRoutePlan(String rideId) => _cachedRoutePlans[rideId];

  /// Asynchronously loads or returns cached RoutePlan for a ride.
  /// - Stage 1 (`accepted` / `driverArrived`): routes from driver's live GPS to `ride.pickup`.
  /// - Stage 2 (`inProgress`): routes from driver's live GPS to `ride.dropoff` (+ upcoming stops).
  Future<RoutePlan?> getOrFetchRoute(
    RideModel ride, {
    double? driverLat,
    double? driverLng,
    bool forceRefresh = false,
  }) async {
    final isStage1 = ride.status == RideStatus.accepted ||
        ride.status == RideStatus.driverArrived;
    final stageKey = isStage1 ? 'stage1' : 'stage2';
    final cacheKey = '${ride.id}_${stageKey}_stop_${ride.currentStopIndex}';
    if (!forceRefresh && _cachedRoutePlans.containsKey(cacheKey)) {
      return _cachedRoutePlans[cacheKey];
    }
    try {
      final hasDriverGps =
          driverLat != null && driverLng != null && (driverLat != 0.0 || driverLng != 0.0);
      final origin = hasDriverGps
          ? LatLng(driverLat, driverLng)
          : LatLng(ride.pickup.latitude, ride.pickup.longitude);
      final dest = isStage1
          ? LatLng(ride.pickup.latitude, ride.pickup.longitude)
          : LatLng(ride.dropoff.latitude, ride.dropoff.longitude);
      final waypoints = isStage1
          ? const <LatLng>[]
          : ride.upcomingStops
              .map((s) => LatLng(s.location.latitude, s.location.longitude))
              .toList();
      final plan = await MapService().fetchRoute(origin, dest, waypoints: waypoints);
      if (plan != null) {
        _cachedRoutePlans[cacheKey] = plan;
        _cachedRoutePlans[ride.id] = plan;
        if (!_isDisposed) notifyListeners();
      }
      return plan;
    } catch (e) {
      debugPrint('[DriverViewModel] getOrFetchRoute error: $e');
      return null;
    }
  }

  /// Analyzes a rider's offered bid relative to the AI sweet-spot market value.
  AiValuationAnalysis analyzeFare({
    required double offeredFare,
    required double aiValuation,
  }) {
    if (aiValuation <= 0) {
      return AiValuationAnalysis(
        aiValuation: aiValuation,
        differencePercent: 0,
        isLow: false,
        isSignificantlyLow: false,
        isFair: true,
        isHigh: false,
        tagMessage: 'AI Market Value: PKR ${aiValuation.toInt()}',
      );
    }

    final diff = offeredFare - aiValuation;
    final pct = (diff / aiValuation) * 100.0;
    final isLow = pct < -7.0;
    final isSignificantlyLow = pct <= -15.0;
    final isHigh = pct > 5.0;

    String tag;
    if (isSignificantlyLow) {
      tag = 'AI Market Value: PKR ${aiValuation.toInt()} (Rider bid is ${pct.abs().toStringAsFixed(0)}% low - Counter-offer recommended)';
    } else if (isLow) {
      tag = 'AI Market Value: PKR ${aiValuation.toInt()} (Rider bid is ${pct.abs().toStringAsFixed(0)}% below market)';
    } else if (isHigh) {
      tag = 'AI Market Value: PKR ${aiValuation.toInt()} (High Value Offer +${pct.toStringAsFixed(0)}%)';
    } else {
      tag = 'AI Market Value: PKR ${aiValuation.toInt()} (Fair Market Offer)';
    }

    return AiValuationAnalysis(
      aiValuation: aiValuation,
      differencePercent: pct,
      isLow: isLow,
      isSignificantlyLow: isSignificantlyLow,
      isFair: !isLow && !isHigh,
      isHigh: isHigh,
      tagMessage: tag,
    );
  }

  /// Checks if an incoming ride qualifies for auto-acceptance based on the active mode:
  /// - [AutoAcceptMode.currentRate]: auto-accepts any valid bid (>= costFloor, min PKR 50) at the rider's offered rate.
  /// - [AutoAcceptMode.aiValuation]: auto-accepts if offered fare is within ±5% or above the AI fair market value and >= costFloor.
  /// - [AutoAcceptMode.off]: manual acceptance only.
  bool shouldAutoAccept({
    required double offeredFare,
    required double aiValuation,
    double? costFloor,
  }) {
    if (_autoAcceptMode == AutoAcceptMode.off) return false;

    // Cost floor protection: never auto-accept a ride that operates at a loss
    if (costFloor != null && offeredFare < costFloor) {
      return false;
    }

    if (_autoAcceptMode == AutoAcceptMode.currentRate) {
      return offeredFare >= 50.0;
    }

    if (_autoAcceptMode == AutoAcceptMode.aiValuation) {
      if (aiValuation <= 0) return false;
      final diffRatio = (offeredFare - aiValuation) / aiValuation;
      // Auto-accept if offer is within -5% or above market value
      return diffRatio >= -0.05;
    }

    return false;
  }

  final Set<String> _autoAcceptingInFlight = <String>{};

  /// Automatically evaluates open requests and submits driver bids for any qualifying ride.
  Future<void> evaluateIncomingRidesForAutoAccept({
    required List<RideModel> requests,
    required RideProvider rideProv,
    required DriverProfile? driver,
    required String driverName,
  }) async {
    if (_autoAcceptMode == AutoAcceptMode.off || driver == null || _isBiddingBusy) return;

    for (final req in requests) {
      if (_autoAcceptedRideIds.contains(req.id) ||
          _autoAcceptingInFlight.contains(req.id)) {
        continue;
      }
      if (req.status != RideStatus.requested) continue;

      _autoAcceptingInFlight.add(req.id);
      try {
        final vType = VehicleTypeX.fromString(req.vehicleType);
        final econ = TripEconomics.calculate(
          vehicleType: vType,
          distanceKm: req.distanceKm,
          durationMin: req.durationMin,
          fare: req.offeredFare,
          bookedSeats: req.bookedSeats,
          isAiPredicted: true,
          platformFeeRate: driver.effectivePlatformFeeRate,
        );
        final costFloor = econ.costFloor;

        final aiFare = await getOrCalculateAiValuation(req);
        if (_isBiddingBusy || _autoAcceptedRideIds.contains(req.id)) continue;
        if (shouldAutoAccept(
          offeredFare: req.offeredFare,
          aiValuation: aiFare,
          costFloor: costFloor,
        )) {
          // Under downward competitive rules, auto-accept at req.offeredFare to win instantly
          final fareToOffer = req.offeredFare;

          final error = await submitCounterOffer(
            rideProv: rideProv,
            driver: driver,
            driverName: driverName,
            rideId: req.id,
            fare: fareToOffer,
          );
          if (error == null) {
            _autoAcceptedRideIds.add(req.id);
            _audioService.playAlertTone('success');
            _notificationService.showNotification(
              id: 305,
              title: 'Ride Auto-Accepted',
              body: 'Auto-accepted ride to ${req.dropoff.address} at PKR ${fareToOffer.toInt()}.',
            );
          }
        }
      } finally {
        _autoAcceptingInFlight.remove(req.id);
      }
    }
  }

  bool _isConfirmingCash = false;
  bool get isConfirmingCash => _isConfirmingCash;

  /// Records that the driver received cash for a completed trip.
  ///
  /// Returns an error message, or null on success.
  Future<String?> confirmCashPayment({
    required RideProvider rideProv,
    required String rideId,
  }) async {
    if (_isConfirmingCash) return null;

    _isConfirmingCash = true;
    notifyListeners();

    final error = await rideProv.confirmCashPayment(rideId);

    _isConfirmingCash = false;
    notifyListeners();
    return error;
  }

  /// Toggles driver online state and manages hardware screen wake lock.
  ///
  /// Returns an error message when the backend refused the change, so the UI can
  /// explain why instead of appearing to have gone online.
  Future<String?> toggleOnline({
    required DriverProvider driverProv,
    required LocationProvider locProv,
    required bool online,
  }) async {
    if (online) {
      final driver = driverProv.driverProfile;
      if (!driver.vehicle.isConfigured) {
        return 'Please enter your vehicle details to go online.';
      }
      if (kRequireCnicToGoOnline && !driverProv.isCnicVerified) {
        return 'Mandatory CNIC verification required before going online or bidding.';
      }
      if (driverProv.isLicenseGraceExpired) {
        return 'Your $kLicenseGraceMaxRides-ride / $kLicenseGraceMaxDays-day driving license grace period has ended. Please upload your Driving License to continue going online.';
      }
    }

    final error = await driverProv.toggleOnline(
      online,
      latitude: locProv.latitude,
      longitude: locProv.longitude,
    );

    if (error != null) {
      // Side effects (wake lock, broadcast, announcement) only run once the
      // backend confirms — otherwise the driver would be told they are online
      // while dispatch still cannot see them.
      return error;
    }

    // Persist whether driver explicitly toggled offline (defaulting to false / online by default)
    final uid = driverProv.driverProfile.userId;
    if (uid.isNotEmpty) {
      await _storage.setBool('driver_explicitly_offline_$uid', !online);
    }
    await _storage.setBool('driver_explicitly_offline', !online);

    // Sync state with native Android Location Service for swipe-kill survival & battery throttling
    try {
      await MethodChannel(NativeChannelConstants.locationChannel).invokeMethod(
        NativeChannelConstants.methodSetDriverOnlineState,
        {
          'isOnline': online,
          'driverUid': driverProv.driverProfile.id,
        },
      );
    } catch (_) {}

    if (online) {
      locProv.startBroadcaster();
      await _deviceService.setKeepScreenOn(true);
      await _deviceService.triggerHaptic('medium');
      _notificationService.showNotification(
        id: 301,
        title: 'SwiftRide Driver Online',
        body: 'Broadcasting live coordinates. Ready for ride requests.',
      );
      _audioService.speak('You are now online and ready for rides.');
    } else {
      locProv.stopBroadcaster();
      await _deviceService.setKeepScreenOn(false);
      await _deviceService.triggerHaptic('light');
      _audioService.speak('You are now offline.');
    }

    // driverProv.toggleOnline already notified its listeners.
    return null;
  }

  /// Automatically transitions verified drivers to Online unless explicitly toggled offline.
  Future<void> checkAndAutoGoOnline({
    required DriverProvider driverProv,
    required LocationProvider locProv,
  }) async {
    final driver = driverProv.driverProfile;
    if (!driverProv.isCnicVerified) {
      await driverProv.ensureProfileHydrated();
    }
    if (kRequireCnicToGoOnline && !driverProv.isCnicVerified) {
      return;
    }
    if (driverProv.isLicenseGraceExpired) return;
    if (!driver.vehicle.isConfigured) return;

    final uid = driver.userId;
    final perUidOffline = uid.isNotEmpty ? await _storage.getBool('driver_explicitly_offline_$uid') : null;
    final explicitlyOffline = perUidOffline ?? (await _storage.getBool('driver_explicitly_offline')) ?? false;
    if (explicitlyOffline) return;

    if (!driverProv.isOnline) {
      await toggleOnline(
        driverProv: driverProv,
        locProv: locProv,
        online: true,
      );
    }
  }

  /// Toggles Women Passengers Only mode for verified female captains.
  Future<String?> toggleFemalePassengersOnly({
    required DriverProvider driverProv,
    required bool enabled,
  }) async {
    final driver = driverProv.driverProfile;
    if (enabled) {
      final isFemale = driver.gender?.toLowerCase() == 'female';
      if (!isFemale) {
        return 'Women Passengers Only mode is exclusively available for verified female captains.';
      }
      if (!driver.isVerified || !driver.isGenderVerified) {
        return 'Please complete CNIC document verification first to unlock Women-Only mode.';
      }
    }

    final error = await driverProv.toggleFemalePassengersOnly(enabled);
    if (error == null) {
      await _deviceService.triggerHaptic('selection');
      if (enabled) {
        _audioService.speak('Women Passengers Only mode activated.');
      }
    }
    return error;
  }

  Future<String?> submitCounterOffer({
    required RideProvider rideProv,
    required DriverProfile driver,
    required String driverName,
    required String rideId,
    required double fare,
  }) async {
    if (_isBiddingBusy) return null;
    _isBiddingBusy = true;
    if (!_isDisposed) notifyListeners();
    try {
      final validFare = (fare.isNaN || fare.isInfinite || fare < 50.0)
          ? 50.0
          : (fare > 99999.0 ? 99999.0 : fare);
      _deviceService.triggerHaptic('selection');
      return await rideProv.submitDriverCounterOffer(
        rideId: rideId,
        driver: driver,
        driverName: driverName,
        counterFare: validFare,
      );
    } catch (e) {
      return e.toString();
    } finally {
      _isBiddingBusy = false;
      if (!_isDisposed) notifyListeners();
    }
  }

  void signalArrival(RideProvider rideProv) {
    _deviceService.triggerHaptic('heavy');
    rideProv.driverArrived();

    _notificationService.showNotification(
      id: 302,
      title: 'Arrived at Pickup',
      body: 'Waiting for rider to board. Please request 4-digit PIN.',
    );
    _audioService.speak('Arrived at pickup. Ask rider for verification PIN.');
  }

  Future<bool> verifyPinAndStartTrip(RideProvider rideProv) async {
    final pin = pinController.text.trim();
    final success = await rideProv.startTripWithPin(pin);

    if (success) {
      _pinErrorMessage = null;
      _deviceService.triggerHaptic('heavy');
      pinController.clear();
      _notificationService.showNotification(
        id: 303,
        title: 'Trip Started',
        body: 'Navigating to destination. 2% platform fee active (98% to driver).',
      );
      _audioService.speak('PIN verified. Starting trip to destination.');
      notifyListeners();
      return true;
    } else {
      _pinErrorMessage = 'Invalid verification PIN. Ask rider for 4-digit code.';
      _deviceService.triggerHaptic('vibrate');
      _audioService.playAlertTone('beep');
      notifyListeners();
      return false;
    }
  }

  Future<void> completeActiveTrip({
    required RideProvider rideProv,
    required DriverProvider driverProv,
    required AuthProvider authProv,
  }) async {
    final completed = await rideProv.completeTrip();
    if (completed != null) {
      final fare = completed.acceptedFare ?? completed.offeredFare;

      // Deliberately NOT credited locally. The driver has not been paid yet — on
      // a cash trip the money is still in the rider's pocket — and earnings are
      // the backend's figure. This used to add the fare to the local balance the
      // instant the trip ended, so the cockpit reported money that had not moved.
      unawaited(driverProv.loadForUser(authProv.currentUser.id));

      authProv.incrementRidesCount();
      _deviceService.triggerHaptic('heavy');

      _notificationService.showNotification(
        id: 304,
        title: 'Trip Completed',
        body: 'PKR ${fare.toStringAsFixed(0)} is due from the rider (2% commission).',
      );
      _audioService.playAlertTone('success');
      _audioService.speak(
        'Trip completed. PKR ${fare.toInt()} is due from the rider.',
      );
    }
  }

  /// Calls the rider via native phone dialer (replaces url_launcher)
  Future<bool> callRider(String phone) async {
    return await _launcherService.launchDialer(phone);
  }

  /// Dials the local emergency number (15 — Police, Pakistan).
  Future<bool> callEmergencyServices() async {
    return await _launcherService.launchDialer('15');
  }

  /// Opens turn-by-turn navigation in native Google/Apple Maps
  Future<bool> navigateExternally(double lat, double lng) async {
    return await _launcherService.launchMapsDirections(
      destinationLat: lat,
      destinationLng: lng,
    );
  }

  /// Requests a payout through the backend ledger.
  ///
  /// [rail] is one of jazzcash / easypaisa / raast / manual; [destination] is the
  /// mobile wallet number or IBAN. Nothing is credited locally — the balance and
  /// the ledger live on the server, which also enforces idempotency.
  Future<PayoutRequestResult> requestPayout({
    required double amount,
    required String rail,
    required String destination,
  }) async {
    if (_isProcessingPayout) {
      return const PayoutRequestResult.failed('A payout is already in progress.');
    }
    if (amount <= 0) {
      return const PayoutRequestResult.failed('You have no balance to withdraw yet.');
    }

    _isProcessingPayout = true;
    notifyListeners();

    // Reuse the key across retries of the same attempt so a double tap or a
    // network retry resolves to one payout, then clear it on success so the
    // driver's next withdrawal is a genuinely new payout.
    final key = _payoutIdempotencyKey ??= IdGenerator.generate('payout');

    PayoutRequestResult result;
    try {
      result = await _driverService.requestPayout(
        amount: amount,
        rail: rail,
        destination: destination,
        idempotencyKey: key,
      );
    } catch (e) {
      debugPrint('[DriverViewModel] payout failed: $e');
      result = const PayoutRequestResult.failed(
        'We could not start your payout. Your balance is unchanged.',
      );
    }

    if (result.accepted) {
      _payoutIdempotencyKey = null;
      await _deviceService.triggerHaptic('heavy');
    }

    _isProcessingPayout = false;
    notifyListeners();
    return result;
  }

  @override
  void notifyListeners() {
    if (_isDisposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _deviceService.setKeepScreenOn(false);
    pinController.dispose();
    counterFareController.dispose();
    super.dispose();
  }
}
