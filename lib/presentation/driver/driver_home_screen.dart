import 'dart:async';
import 'dart:math' as math;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/native/native_channel_constants.dart';
import '../../services/ride_dispatch_service.dart';
import 'widgets/ride_offer_countdown_badge.dart';
import '../../core/config/app_config.dart';
import '../../core/constants/app_constants.dart';
import '../../core/routing/app_router.dart';

import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../common/adaptive_ask_ai_button.dart';
import '../common/ai_consent_dialog.dart';
import '../common/collapsible_route_sheet.dart';
import '../common/confirm_action.dart';
import '../common/counterparty_presence_banner.dart';
import '../common/in_scaffold_error_log_banner.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../core/utils/binary_heap.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/navigation_math.dart';
import '../../core/utils/geohash_util.dart';
import '../../ai/ml/pricing_ml_service.dart';
import '../../domain/models/cargo_batch_model.dart';
import '../../domain/models/cargo_details_model.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/ride_status.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../widgets/trip_economics_sheet.dart';
import '../widgets/shared_trip_economics_sheet.dart';
import '../../providers/auth_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/location_provider.dart';
import '../../providers/ride_provider.dart';
import '../../services/ride_service.dart';
import '../../services/firestore/firestore_user_service.dart';

import '../auth/phone_auth_screen.dart';
import '../common/glass_container.dart';
import '../common/location_fallback_prompt.dart';
import '../common/prominent_disclosure_dialog.dart';
import '../common/google_map_view.dart';
import '../common/map_markers.dart';
import '../common/staggered_animation.dart';
import '../rider/route_preview_screen.dart';
import '../../services/auth_service.dart';
import '../../services/location_models.dart';
import '../../services/map_service.dart';
import '../view_models/driver_view_model.dart';
import '../view_models/responsive_layout_helper.dart';
import '../../services/driver_khata_service.dart';
import 'widgets/driver_khata_sheet.dart';
import 'widgets/captain_co_pilot_sheet.dart';
import 'widgets/captain_rewards_sheet.dart';
import '../common/exact_change_dialog.dart';
import '../../services/route_corridor_service.dart';
import 'widgets/driver_analytics_drawer.dart';
import 'widgets/driver_name_dialog.dart';
import 'widgets/driver_status_credibility_dialog.dart';
import 'widgets/cnic_required_dialog.dart';
import 'widgets/vehicle_garage_sheet.dart';
import 'driver_verification_screen.dart';
import '../../domain/models/demand_hotspot_model.dart';
import '../../services/firestore/firestore_ride_service.dart';
import '../../domain/models/user_role.dart';
import '../../services/ad_service.dart';
import '../../services/driver_voice_offer_service.dart';
import '../../services/native/native_storage_service.dart';
import '../../services/push_notification_service.dart';
import '../../services/ride_chat_service.dart';
import '../widgets/ride_chat_sheet.dart';

class DriverHomeScreen extends StatefulWidget {
  const DriverHomeScreen({super.key});

  @override
  State<DriverHomeScreen> createState() => _DriverHomeScreenState();
}

class _DriverHomeScreenState extends State<DriverHomeScreen>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _hasCheckedDriverName = false;
  bool _isWomenDriverPromoDismissed = false;
  bool _isCredibilityCardDismissed = false;
  late final DriverViewModel _viewModel;
  final RideService _rideService = RideService();

  LocationProvider? _locProv;
  RideProvider? _rideProv;
  DateTime _lastTelemetryPublish = DateTime.fromMillisecondsSinceEpoch(0);
  double _lastPublishedLat = 0.0;
  double _lastPublishedLng = 0.0;
  bool? _lastReportedHasActiveRide;
  GoogleMapController? _mapController;
  bool _isMapPanned = false;
  bool _is3DNavigationMode = true;
  bool _showTraffic = true;
  String _radarFilter = 'all'; // 'all' | 'rides' | 'cargo'
  DriverActiveCargoBatch? _activeCargoBatch;

  /// Phone number for the rider on the active trip, resolved from their profile.
  String? _riderPhone;
  String? _riderPhoneForRiderId;

  /// Native GPS arrives far more often than we need to write, so throttle.
  static const Duration _telemetryInterval = Duration(seconds: 4);
  bool _hasCheckedAutoOnline = false;
  StreamSubscription<List<DemandHotspot>>? _hotspotSub;
  DateTime _lastMovedTime = DateTime.now();
  double _lastStationaryLat = 0.0;
  double _lastStationaryLng = 0.0;
  double _bottomCardHeight = 0.0;
  bool _isBottomSheetMinimized = false;
  String? _lastOfferRideId;
  String? _interactingRideId;
  final Set<String> _seenRequestIds = <String>{};
  final Set<String> _recordedViewedRideIds = <String>{};
  String? _selectedRequestId;
  final Map<String, double> _sentOffersByRideId = <String, double>{};
  final Set<String> _sendingOfferRideIds = <String>{};
  final OffRouteTracker _offRouteTracker = OffRouteTracker();
  String? _lastNavRideStageKey;
  String? _lastNavEnteredStageKey;
  String? _autoArrivedNotifiedRideId;
  double _smoothedHeading = 0.0;
  final double _bottomAdHeight = 0.0;
  List<LatLng> _coPilotRoutePoints = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) MainShellScreen.isDriverCockpitVisible.value = true;
    });
    WidgetsBinding.instance.addObserver(this);
    _viewModel = DriverViewModel();
    NativeStorageService().getBool('promo_dismissed_women_driver_mode_v1').then((val) {
      if (mounted && val == true) {
        setState(() => _isWomenDriverPromoDismissed = true);
      }
    });
  }

  void _syncHotspotSubscription({
    required bool isOnline,
    required bool hasActiveRide,
  }) {
    final shouldListen = isOnline && !hasActiveRide;
    if (shouldListen && _hotspotSub == null) {
      _hotspotSub = FirestoreRideService().streamDemandHotspots().listen((hotspots) {
        if (mounted) {
          _viewModel.setDemandHotspots(hotspots);
          setState(() {});
        }
      });
    } else if (!shouldListen && _hotspotSub != null) {
      _hotspotSub?.cancel();
      _hotspotSub = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final loc = CustomChangeNotifierProvider.of<LocationProvider>(context);
    final ride = CustomChangeNotifierProvider.of<RideProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    _syncHotspotSubscription(
      isOnline: driverProv.isOnline,
      hasActiveRide: ride.currentRide != null,
    );

    if (!_hasCheckedDriverName) {
      _hasCheckedDriverName = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
        final user = auth.currentUser;
        final isDriverAccount = auth.activeRole == UserRole.driver &&
            (user.phone.isNotEmpty || auth.isAuthenticated);
        if (isDriverAccount && isDefaultDriverName(user.fullName)) {
          DriverNameDialog.show(
            context,
            currentName: user.fullName,
            barrierDismissible: false,
          );
        }
      });
    }

    if (!_hasCheckedAutoOnline) {
      _hasCheckedAutoOnline = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
        final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
        await _ensureDriverAutoOnline(driverProv, locProv);
      });
    }

    if (identical(loc, _locProv) && identical(ride, _rideProv)) return;

    _locProv?.onLocationUpdate = null;
    _locProv = loc;
    _rideProv = ride;
    loc.onLocationUpdate = _publishTelemetry;

    // Drivers must see incoming requests: watch stream for matching
    ride.watchAvailableRides();
  }

  /// Automatically transitions verified drivers to Online unless explicitly toggled offline.
  Future<void> _ensureDriverAutoOnline(
    DriverProvider driverProv,
    LocationProvider locProv,
  ) async {
    final driver = driverProv.driverProfile;
    if ((AppConstants.kRequireDriverVerification || kRequireCnicToGoOnline) &&
        !driverProv.isCnicVerified) {
      return;
    }
    if (!driver.vehicle.isConfigured) return;

    final storage = NativeStorageService();
    final explicitlyOffline = await storage.getBool('driver_explicitly_offline') ?? false;
    if (explicitlyOffline) return;

    if (!driverProv.isOnline) {
      final hasForeground = await locProv.permissionStatus();
      if (hasForeground != true) {
        if (!mounted) return;
        final granted = await PermissionDisclosures.ensureForegroundLocation(
          context,
          asDriver: true,
        );
        if (!granted && mounted && await locProv.permissionStatus() == false) {
          return;
        }
      }

      if (mounted) {
        await PermissionDisclosures.ensureBackgroundLocation(context);
      }

      if (!mounted) return;
      await _viewModel.toggleOnline(
        driverProv: driverProv,
        locProv: locProv,
        online: true,
      );

      // Request notification permission (if needed) & sync FCM token
      await PushNotificationService.instance.ensurePermissionAndSyncToken();
    }
  }

  /// Sends the driver's real position to the backend while a trip is active
  /// and smoothly follows the vehicle in 3D perspective mode.
  /// Throttled by both distance (>= 10m) and time (>= 4s) to avoid redundant radio wakeups.
  void _publishTelemetry(double latitude, double longitude, double heading) {
    final activeRide = _rideProv?.activeRide;
    final hasActiveRide = activeRide != null;
    if (_lastReportedHasActiveRide != hasActiveRide) {
      _lastReportedHasActiveRide = hasActiveRide;
      MethodChannel(NativeChannelConstants.locationChannel).invokeMethod(
        NativeChannelConstants.methodSetHasActiveRide,
        {'hasActiveRide': hasActiveRide},
      ).catchError((_) => null);
    }

    if (activeRide != null) {
      final now = DateTime.now();
      final distMeters = _lastPublishedLat == 0.0
          ? 999.0
          : GeohashUtil.distanceKm(_lastPublishedLat, _lastPublishedLng, latitude, longitude) * 1000.0;
      final timeElapsed = now.difference(_lastTelemetryPublish) >= _telemetryInterval;

      // Throttle: upload if driver moved >= 10 meters OR if >= 4s elapsed AND moved >= 2m
      if ((distMeters >= 10.0 && now.difference(_lastTelemetryPublish) >= const Duration(seconds: 2)) ||
          (timeElapsed && distMeters >= 2.0)) {
        _lastTelemetryPublish = now;
        _lastPublishedLat = latitude;
        _lastPublishedLng = longitude;
        _rideService.publishDriverLocation(
          latitude: latitude,
          longitude: longitude,
          heading: heading,
          activeRideId: activeRide.id,
        );
      }
    } else {
      // Track stationary duration and evaluate repositioning nudges when waiting
      final now = DateTime.now();
      final distFromStationary = _lastStationaryLat == 0.0
          ? 0.0
          : GeohashUtil.distanceKm(_lastStationaryLat, _lastStationaryLng, latitude, longitude) * 1000.0;
      if (distFromStationary >= 20.0 || _lastStationaryLat == 0.0) {
        _lastStationaryLat = latitude;
        _lastStationaryLng = longitude;
        _lastMovedTime = now;
      }
      final idleDuration = now.difference(_lastMovedTime);
      final driverProv = CustomChangeNotifierProvider.maybeOf<DriverProvider>(context);
      if (driverProv != null) {
        _viewModel.evaluateRepositioningNudge(
          currentLat: latitude,
          currentLng: longitude,
          isOnline: driverProv.isOnline,
          idleDuration: idleDuration,
        );
      }
    }

    // Dynamic 3D camera navigation follow with road-snapping & stationary bearing smoothing
    final activePlan = activeRide != null ? _viewModel.getCachedRoutePlan(activeRide.id) : null;
    final poly = activePlan?.routes.firstOrNull?.polylinePoints;
    final snappedPoint = (poly != null && poly.length >= 2)
        ? snapToRoutePolyline(
            LatLng(latitude, longitude),
            poly,
            maxSnapMeters: 22.0,
          )
        : LatLng(latitude, longitude);
    _smoothedHeading = smoothBearing(
      _smoothedHeading,
      heading,
      ((_locProv?.speed ?? 0.0) * 3.6).clamp(0.0, 200.0),
      _locProv?.accuracyMeters ?? 10.0,
    );

    if (!_isMapPanned && _mapController != null) {
      if (activeRide != null && _is3DNavigationMode) {
        _enterDrivingModeCamera(
          locProv: _locProv,
          lat: snappedPoint.latitude,
          lng: snappedPoint.longitude,
          activeRide: activeRide,
        );
      } else {
        _mapController?.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: snappedPoint,
              zoom: activeRide != null ? 16.5 : 15.0,
              bearing: _is3DNavigationMode ? _smoothedHeading : 0.0,
              tilt: (_is3DNavigationMode && activeRide != null) ? 45.0 : 0.0,
            ),
          ),
        );
      }
    }
  }

  double _resolveDrivingBearing({
    LocationProvider? locProv,
    RideModel? activeRide,
  }) {
    final speedKmh = ((locProv?.speed ?? 0.0) * 3.6).clamp(0.0, 200.0);
    if (speedKmh >= 4.0) return _smoothedHeading;
    if (activeRide != null && locProv != null) {
      final pts = _viewModel
          .getCachedRoutePlan(activeRide.id)
          ?.routes
          .firstOrNull
          ?.polylinePoints;
      if (pts != null && pts.isNotEmpty) {
        final lookAhead = NativeMapController.computeLookAheadBearing(
          LatLng(locProv.latitude, locProv.longitude),
          pts,
        );
        if (lookAhead != null) {
          _smoothedHeading = lookAhead;
          return lookAhead;
        }
      }
    }
    return _smoothedHeading != 0.0
        ? _smoothedHeading
        : (locProv?.heading ?? 0.0);
  }

  void _enterDrivingModeCamera({
    LocationProvider? locProv,
    double? lat,
    double? lng,
    RideModel? activeRide,
    bool force = false,
  }) {
    final targetLat = lat ?? locProv?.latitude ?? 0.0;
    final targetLng = lng ?? locProv?.longitude ?? 0.0;
    if (targetLat == 0.0 && targetLng == 0.0) return;
    final tierCfg =
        NativeMapController.navigationCameraConfig(RuntimeDeviceProfiler.instance.tier);
    final drivingTilt = math.max(30.0, tierCfg.tilt);
    final speedKmh = ((locProv?.speed ?? 0.0) * 3.6).clamp(0.0, 200.0);
    final drivingZoom = speedKmh > 60.0 ? 16.5 : 17.5;
    final bottomPad = _bottomCardHeight > 0 ? _bottomCardHeight + 16.0 : 120.0;
    final screenHeight = mounted ? MediaQuery.sizeOf(context).height : 800.0;
    final topPad = NativeMapController.computeDrivingTopPadding(
      screenHeight: screenHeight,
      bottomPadding: bottomPad,
    );
    _mapController?.followNavigation(
      target: LatLng(targetLat, targetLng),
      bearing: _resolveDrivingBearing(locProv: locProv, activeRide: activeRide),
      zoom: drivingZoom,
      tilt: drivingTilt,
      topPadding: topPad,
      bottomPadding: bottomPad,
      force: force,
    );
  }

  /// Loads (once per rider) the phone number to dial for the active trip.
  void _ensureRiderPhone(String? riderId) {
    if (riderId == null || riderId == _riderPhoneForRiderId) return;
    _riderPhoneForRiderId = riderId;
    _riderPhone = null;

    FirestoreUserService()
        .getUser(riderId)
        .then((user) {
          if (!mounted || _riderPhoneForRiderId != riderId) return;
          setState(() => _riderPhone = user?.phone);
        })
        .catchError((Object e) {
          debugPrint('[DriverHome] rider phone lookup failed: $e');
        });
  }

  Widget _buildCnicWarningBanner(
    BuildContext context,
    DriverProfile driver,
    DriverProvider driverProv,
  ) {
    final status = driverProv.isCnicVerified ? 'verified' : driver.cnicStatus;
    final isRejected = status == 'rejected';
    final isPending = status == 'pending';
    final frontOnly =
        driverProv.isCnicFrontVerified && !driverProv.isCnicBackVerified;
    final backOnly =
        !driverProv.isCnicFrontVerified && driverProv.isCnicBackVerified;
    final Color accent = isRejected
        ? Colors.redAccent
        : (isPending || frontOnly || backOnly)
            ? Colors.lightBlueAccent
            : Colors.amber;

    final String message = isRejected
        ? 'CNIC Verification Rejected: ${driver.cnicRejectionReason ?? "Please re-upload clear CNIC photos."}'
        : frontOnly
            ? 'CNIC Front Verified (1/2) — Verify CNIC Back to Go Online.'
            : backOnly
                ? 'CNIC Back Verified (1/2) — Verify CNIC Front to Go Online.'
                : isPending
                    ? 'CNIC Verification In Progress — You will be notified once cleared to drive.'
                    : 'Mandatory CNIC Verification Required — Verify your Pakistani CNIC to go online and accept rides.';

    final String ctaLabel = isRejected
        ? 'Re-Upload CNIC'
        : isPending
            ? 'Check Status'
            : 'Verify CNIC Now';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.55)),
      ),
      child: Row(
        children: [
          Icon(
            isRejected
                ? Icons.gpp_bad_rounded
                : isPending
                    ? Icons.hourglass_top_rounded
                    : Icons.warning_amber_rounded,
            color: accent,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const DriverVerificationScreen()),
              );
            },
            style: TextButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Text(
              ctaLabel,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openDirectionsForRide(RideModel ride) async {
    var plan = _viewModel.getCachedRoutePlan(ride.id);
    plan ??= await _viewModel.getOrFetchRoute(ride);
    final routeOption = plan?.routes.firstOrNull ??
        RouteOption(
          id: 'ride_${ride.id}',
          polylinePoints: [
            LatLng(ride.pickup.latitude, ride.pickup.longitude),
            LatLng(ride.dropoff.latitude, ride.dropoff.longitude),
          ],
          distanceKm: ride.distanceKm,
          durationMin: (ride.distanceKm * 2.0).clamp(5.0, 999.0),
          staticDurationMin: (ride.distanceKm * 2.0).clamp(5.0, 999.0),
          summary: '${ride.pickup.address} to ${ride.dropoff.address}',
          labels: const ['FASTEST'],
          trafficLevel: 'NORMAL',
          trafficIntervals: const [],
          steps: const [],
          economics: const RouteEconomics(
            fuelCost: 0,
            maintenanceCost: 0,
            tollCost: 0,
            driverCost: 0,
            riderFare: 0,
            commission: 0,
            driverProfit: 0,
            profitPerMin: 0,
          ),
        );

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RoutePreviewScreen(
          explicitPickup: ride.pickup,
          explicitDropoff: ride.dropoff,
          explicitRoutes: [routeOption],
        ),
      ),
    );
  }

  void _toggleBottomSheetMinimized() {
    HapticFeedback.selectionClick();
    setState(() => _isBottomSheetMinimized = !_isBottomSheetMinimized);
  }

  void _showVehicleSetupRequiredDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        icon: const Icon(
          Icons.directions_car_filled_rounded,
          size: 40,
          color: AppTheme.amberWarning,
        ),
        title: const Text(
          'Add Vehicle Details to Go Online',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        content: const Text(
          'Please provide your vehicle details (category, make/model, number plate, and color) to start receiving ride requests. Document verification is optional and can be completed anytime.',
          style: TextStyle(fontSize: 13.5, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Later'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const DriverVerificationScreen(),
                ),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryBlue,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text('Add Vehicle Details'),
          ),
        ],
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      final locProv = _locProv;
      if (locProv != null && locProv.issueType != LocationIssueType.none) {
        locProv.evaluateLocationState();
      }
      if (mounted) {
        _rideProv?.flushOfflineMilestones();
        CustomChangeNotifierProvider.of<DriverProvider>(context).reconcileNativeOnlineStateOnResume();
      }
    }
  }

  IconData _vehicleIconForType(String? rawType) {
    switch ((rawType ?? '').trim().toLowerCase()) {
      case 'bike':
      case 'motorcycle':
      case 'motorbike':
        return Icons.two_wheeler_rounded;
      case 'rikshaw':
      case 'rickshaw':
      case 'auto':
        return Icons.electric_rickshaw_rounded;
      case 'sevenseater':
      case 'seven_seater':
      case '7seater':
      case 'van':
      case 'suv':
        return Icons.airport_shuttle_rounded;
      default:
        return Icons.directions_car_rounded;
    }
  }

  String _coPilotPillLabel(double lat, double lng) {
    final active = _viewModel.demandHotspots.where((h) => !h.isExpired).toList();
    if (active.isEmpty) return 'AI Co-Pilot • Where to Go';
    active.sort((a, b) => b.demandScore.compareTo(a.demandScore));
    final distKm = active.first.distanceToKm(lat, lng);
    return 'AI Co-Pilot • ${distKm.toStringAsFixed(1)} km';
  }

  Future<void> _navigateToCoPilotZone(
    CoPilotRecommendedZone zone,
    double driverLat,
    double driverLng,
  ) async {
    final origin = LatLng(driverLat, driverLng);
    final dest = LatLng(zone.lat, zone.lng);
    try {
      final plan = await MapService().fetchRoute(origin, dest);
      final pts = plan?.routes.firstOrNull?.polylinePoints;
      if (mounted) {
        setState(() {
          _coPilotRoutePoints =
              (pts != null && pts.isNotEmpty) ? pts : [origin, dest];
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _coPilotRoutePoints = [origin, dest]);
      }
    }
    if (!mounted) return;
    _mapController?.animateCamera(
      CameraUpdate.newLatLngZoom(dest, 15.0),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      MainShellScreen.isDriverCockpitVisible.value = false;
    });
    WidgetsBinding.instance.removeObserver(this);
    _hotspotSub?.cancel();
    _locProv?.onLocationUpdate = null;
    _mapController?.dispose();
    _mapController = null;
    _viewModel.dispose();
    super.dispose();
  }

  Widget _buildPickupCuePill(String? pickupNote, ResponsiveLayoutHelper layout) {
    final clean = pickupNote?.trim() ?? '';
    if (clean.isEmpty) return const SizedBox.shrink();
    const cueColor = Color(0xFFF59E0B);
    return Container(
      margin: const EdgeInsets.only(top: 6, bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cueColor.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cueColor.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.flag_rounded, size: 14, color: cueColor),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              'Pickup Cue: $clean',
              style: TextStyle(
                fontSize: layout.fontSize(11.5),
                fontWeight: FontWeight.w800,
                color: cueColor,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openSignInAndRefresh() async {
    final authProv = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const PhoneAuthScreen()),
    );
    if (!mounted) return;
    authProv.markRequiresReauth(false);
    final uid = authProv.currentUser.id;
    if (uid.isNotEmpty) {
      await driverProv.loadForUser(uid);
    }
  }

  Future<void> _acceptRideAtomicallyWithFeedback({
    required RideProvider rideProv,
    required DriverProfile driver,
    required String driverName,
    required String rideId,
    required double fare,
  }) async {
    if (_sendingOfferRideIds.contains(rideId)) return;

    final authProv = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    var hasFirebaseUser = false;
    if (Firebase.apps.isNotEmpty) {
      try {
        await AuthService.ensureAuthenticatedUser(
          phoneNumber: authProv.currentUser.phone,
          expectedUid: authProv.currentUser.id,
          actionLabel: 'accept rides',
          onRequiresReauth: authProv.markRequiresReauth,
        );
        hasFirebaseUser = true;
      } on AuthSessionRequiredException {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: const Text('Sign in required to accept rides.'),
            backgroundColor: AppTheme.sunsetCoral,
            action: SnackBarAction(
              label: 'Sign In',
              textColor: Colors.white,
              onPressed: _openSignInAndRefresh,
            ),
          ),
        );
        return;
      }
    }
    if (!mounted) return;
    if (hasFirebaseUser && !driverProv.isCnicVerified) {
      await driverProv.ensureProfileHydrated();
      if (!mounted) return;
    }
    if (hasFirebaseUser &&
        !driverProv.isCnicVerified &&
        driver.cnicStatus.toLowerCase() != 'verified') {
      await CnicRequiredDialog.show(
        context,
        cnicStatus: driver.cnicStatus,
        cnicFrontVerified: driverProv.isCnicFrontVerified,
        cnicBackVerified: driverProv.isCnicBackVerified,
        rejectionReason: driver.cnicRejectionReason,
        onVerifyNow: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => const DriverVerificationScreen(),
            ),
          );
        },
      );
      return;
    }

    if (mounted) {
      setState(() => _sendingOfferRideIds.add(rideId));
    }

    RideAcceptOutcome outcome = RideAcceptOutcome.error;
    try {
      outcome = await rideProv.acceptRideAtomically(
        rideId: rideId,
        driver: driver,
        driverName: driverName,
        acceptedFare: fare,
        expectedPhone: authProv.currentUser.phone,
        onRequiresReauth: authProv.markRequiresReauth,
      );
    } finally {
      if (mounted) {
        setState(() => _sendingOfferRideIds.remove(rideId));
      }
    }

    if (!mounted) return;
    if (outcome == RideAcceptOutcome.error) {
      // Detailed error is surfaced in the persistent in-Scaffold InScaffoldErrorLogBanner.
      return;
    }
    final (String msg, Color bg) = switch (outcome) {
      RideAcceptOutcome.accepted => (
          'Ride accepted at ${CurrencyFormatter.format(fare)}!',
          AppTheme.emeraldGreen,
        ),
      RideAcceptOutcome.expired => (
          'Ride request expired',
          Colors.orange.shade700,
        ),
      RideAcceptOutcome.alreadyCancelled => (
          'Passenger cancelled this request.',
          AppTheme.sunsetCoral,
        ),
      RideAcceptOutcome.alreadyTaken => (
          'Ride was already accepted by another driver.',
          Colors.orange.shade700,
        ),
      RideAcceptOutcome.unauthenticated => (
          'Sign in required to accept rides.',
          AppTheme.sunsetCoral,
        ),
      RideAcceptOutcome.error => (
          'Could not accept ride.',
          AppTheme.sunsetCoral,
        ),
    };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(msg),
        backgroundColor: bg,
        action: outcome == RideAcceptOutcome.unauthenticated
            ? SnackBarAction(
                label: 'Sign In',
                textColor: Colors.white,
                onPressed: _openSignInAndRefresh,
              )
            : null,
      ),
    );
  }

  Future<void> _declineIncomingRideWithFeedback({
    required RideProvider rideProv,
    required DriverProfile driver,
    required String rideId,
  }) async {
    await rideProv.declineIncomingRide(
      rideId,
      fallbackDemoDriverId: driver.userId.isNotEmpty ? driver.userId : 'demo_driver_01',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text('Ride request declined'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _showCancelActiveRideSheet({
    required RideProvider rideProv,
    required DriverProfile driver,
    required String rideId,
  }) async {
    const reasons = [
      'Passenger unreachable',
      'Vehicle issue',
      'Traffic blocked',
      'Other reason',
    ];
    final selected = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'Cancel Active Ride',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
            for (final reason in reasons)
              ListTile(
                leading: const Icon(Icons.cancel_outlined, color: AppTheme.sunsetCoral),
                title: Text(reason),
                onTap: () => Navigator.of(ctx).pop(reason),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await rideProv.cancelActiveDriverRide(
      rideId,
      fallbackDemoDriverId: driver.userId.isNotEmpty ? driver.userId : 'demo_driver_01',
      reason: selected,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text('Ride cancelled ($selected)'),
        backgroundColor: AppTheme.sunsetCoral,
      ),
    );
  }

  Future<void> _submitBidWithFeedback({
    required RideProvider rideProv,
    required DriverProfile driver,
    required String driverName,
    required String rideId,
    required double fare,
  }) async {
    final authProv = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    if (Firebase.apps.isNotEmpty) {
      try {
        await AuthService.ensureAuthenticatedUser(
          phoneNumber: authProv.currentUser.phone,
          expectedUid: authProv.currentUser.id,
          actionLabel: 'accept rides',
          onRequiresReauth: authProv.markRequiresReauth,
        );
      } on AuthSessionRequiredException {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: const Text('Sign in required to accept rides.'),
            backgroundColor: AppTheme.sunsetCoral,
            action: SnackBarAction(
              label: 'Sign In',
              textColor: Colors.white,
              onPressed: _openSignInAndRefresh,
            ),
          ),
        );
        return;
      }
      if (!mounted) return;
    }
    if (!driverProv.isCnicVerified) {
      await driverProv.ensureProfileHydrated();
      if (!mounted) return;
    }
    if (!driverProv.isCnicVerified && driver.cnicStatus.toLowerCase() != 'verified') {
      await CnicRequiredDialog.show(
        context,
        cnicStatus: driver.cnicStatus,
        cnicFrontVerified: driverProv.isCnicFrontVerified,
        cnicBackVerified: driverProv.isCnicBackVerified,
        rejectionReason: driver.cnicRejectionReason,
        onVerifyNow: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => const DriverVerificationScreen(),
            ),
          );
        },
      );
      return;
    }

    if (mounted) {
      setState(() => _sendingOfferRideIds.add(rideId));
    }
    final String? error;
    try {
      error = await _viewModel.submitCounterOffer(
        rideProv: rideProv,
        driver: driver,
        driverName: driverName,
        rideId: rideId,
        fare: fare,
      );
    } finally {
      if (mounted) {
        setState(() => _sendingOfferRideIds.remove(rideId));
      }
    }
    if (!mounted) return;
    if (error == null) {
      setState(() => _sentOffersByRideId[rideId] = fare);
    }
    final isCnicErr = error != null &&
        (error.toUpperCase().contains('CNIC') ||
            error.toUpperCase().contains('VERIFICATION'));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          error ?? 'Offer of ${CurrencyFormatter.format(fare)} sent to passenger.',
        ),
        backgroundColor: error != null ? AppTheme.sunsetCoral : AppTheme.emeraldGreen,
        action: isCnicErr
            ? SnackBarAction(
                label: 'Verify CNIC',
                textColor: Colors.white,
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const DriverVerificationScreen(),
                    ),
                  );
                },
              )
            : null,
      ),
    );
  }

  void _showDriverCustomFareSheet({
    required BuildContext context,
    required RideProvider rideProv,
    required DriverProfile driver,
    required String driverName,
    required String rideId,
    required double initialFare,
    double? passengerFare,
    double? costFloor,
  }) {
    // Check race condition upfront
    final isStillAvailable = rideProv.incomingRequests.any((r) => r.id == rideId) ||
        rideProv.activeRide?.id == rideId;
    if (!isStillAvailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('This ride request is no longer available.'),
          backgroundColor: AppTheme.sunsetCoral,
        ),
      );
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final initialClamped = initialFare.clamp(50.0, 50000.0).round();
    final controller = TextEditingController(text: initialClamped.toString());
    var isSubmitting = false;
    String? inlineError;

    if (mounted) {
      setState(() => _interactingRideId = rideId);
    }
    unawaited(rideProv.touchRideActivity(rideId, asDriver: true));
    showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final c = AppColors.of(ctx);
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        return StatefulBuilder(
          builder: (modalCtx, setModalState) {
            final rawText = controller.text.trim();
            final parsedFare = (double.tryParse(rawText) ?? initialFare).clamp(50.0, 50000.0);
            final commission = (parsedFare * 0.02).round();
            final netEarnings = (parsedFare * 0.98).round();

            void adjust(double delta) {
              final cur = double.tryParse(controller.text) ?? initialFare;
              final next = (cur + delta).round().clamp(50, 50000);
              controller.text = next.toString();
              setModalState(() {});
            }

            return Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                border: Border.all(color: c.border),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
                    top: 20,
                    left: 20,
                    right: 20,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Your Custom Counter-Offer',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: isDark ? Colors.white : AppTheme.primaryNavy,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => Navigator.of(ctx).pop(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'You have full control over your fare. Type any amount (PKR 50 - 50,000) or use quick steppers.',
                        style: TextStyle(fontSize: 13, color: c.textSecondary),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Container(
                            height: 52,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: c.surfaceRaised,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              'PKR',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: isDark ? Colors.white : AppTheme.primaryNavy,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: controller,
                              autofocus: true,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(5),
                              ],
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                                color: isDark ? Colors.white : AppTheme.primaryNavy,
                              ),
                              onChanged: (val) {
                                if (val.length > 1 && val.startsWith('0')) {
                                  final stripped = val.replaceFirst(RegExp(r'^0+'), '');
                                  controller.value = TextEditingValue(
                                    text: stripped,
                                    selection: TextSelection.collapsed(offset: stripped.length),
                                  );
                                }
                                setModalState(() {});
                              },
                              decoration: InputDecoration(
                                hintText: 'Enter fare (50 - 50,000)',
                                filled: true,
                                fillColor: c.surfaceRaised,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          OutlinedButton(
                            onPressed: () => adjust(-50),
                            child: const Text('-50'),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton(
                            onPressed: () => adjust(-20),
                            child: const Text('-20'),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton(
                            onPressed: () => adjust(20),
                            child: const Text('+20'),
                          ),
                          const SizedBox(width: 6),
                          OutlinedButton(
                            onPressed: () => adjust(50),
                            child: const Text('+50'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: c.surfaceRaised,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '2% Platform Fee',
                                  style: TextStyle(fontSize: 12, color: c.textSecondary),
                                ),
                                Text(
                                  'PKR $commission',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                                ),
                              ],
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  'Your Net Take-Home (98%)',
                                  style: TextStyle(fontSize: 12, color: AppTheme.emeraldGreen),
                                ),
                                Text(
                                  'PKR $netEarnings',
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    color: AppTheme.emeraldGreen,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (costFloor != null && parsedFare < costFloor) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.amber.shade700),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.warning_amber_rounded, size: 16, color: Colors.amber.shade700),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Below cost floor of PKR ${costFloor.toInt()} (Fuel + Wear + 18%). You may operate at a loss.',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: isDark ? Colors.amber.shade300 : Colors.amber.shade900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (inlineError != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: AppTheme.sunsetCoral.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: AppTheme.sunsetCoral.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                size: 16,
                                color: AppTheme.sunsetCoral,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  inlineError!,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.sunsetCoral,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      SizedBox(
                        width: double.infinity,
                        height: 50,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: (passengerFare != null && parsedFare <= passengerFare)
                                ? AppTheme.emeraldGreen
                                : AppTheme.accentCyan,
                            foregroundColor: (passengerFare != null && parsedFare <= passengerFare)
                                ? Colors.white
                                : AppTheme.primaryNavy,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: isSubmitting
                              ? null
                              : () async {
                                  final stillPending = rideProv.incomingRequests
                                          .any((r) => r.id == rideId) ||
                                      rideProv.activeRide?.id == rideId;
                                  if (!stillPending) {
                                    Navigator.of(ctx).pop();
                                    messenger.showSnackBar(
                                      const SnackBar(
                                        behavior: SnackBarBehavior.floating,
                                        content: Text(
                                          'Ride request was cancelled or accepted by another driver.',
                                        ),
                                        backgroundColor: AppTheme.sunsetCoral,
                                      ),
                                    );
                                    return;
                                  }

                                  final val =
                                      double.tryParse(controller.text) ?? initialFare;
                                  final sanitizedFare = val.clamp(50.0, 50000.0);

                                  if (passengerFare != null && sanitizedFare <= passengerFare) {
                                    Navigator.of(ctx).pop();
                                    await _acceptRideAtomicallyWithFeedback(
                                      rideProv: rideProv,
                                      driver: driver,
                                      driverName: driverName,
                                      rideId: rideId,
                                      fare: passengerFare,
                                    );
                                    return;
                                  }

                                  setModalState(() {
                                    isSubmitting = true;
                                    inlineError = null;
                                  });

                                  final error = await _viewModel.submitCounterOffer(
                                    rideProv: rideProv,
                                    driver: driver,
                                    driverName: driverName,
                                    rideId: rideId,
                                    fare: sanitizedFare,
                                  );

                                  if (error != null) {
                                    if (modalCtx.mounted) {
                                      setModalState(() {
                                        isSubmitting = false;
                                        inlineError = error;
                                      });
                                    } else {
                                      messenger.showSnackBar(
                                        SnackBar(
                                          behavior: SnackBarBehavior.floating,
                                          content: Text(error),
                                          backgroundColor: AppTheme.sunsetCoral,
                                        ),
                                      );
                                    }
                                    return;
                                  }

                                  if (mounted) {
                                    setState(() => _sentOffersByRideId[rideId] = sanitizedFare);
                                  }
                                  if (ctx.mounted) {
                                    Navigator.of(ctx).pop();
                                  }
                                  messenger.showSnackBar(
                                    SnackBar(
                                      behavior: SnackBarBehavior.floating,
                                      content: Text(
                                        'Offer of ${CurrencyFormatter.format(sanitizedFare)} sent to passenger.',
                                      ),
                                      backgroundColor: AppTheme.emeraldGreen,
                                    ),
                                  );
                                },
                          child: isSubmitting
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: AppTheme.primaryNavy,
                                  ),
                                )
                              : Text(
                                  (passengerFare != null && parsedFare <= passengerFare)
                                      ? 'Accept PKR ${passengerFare.round()}'
                                      : 'Send PKR ${parsedFare.round()}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                  ),
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      if (mounted && _interactingRideId == rideId) {
        setState(() => _interactingRideId = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final c = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final rideProv = CustomChangeNotifierProvider.of<RideProvider>(context);
    final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
    final authProv = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final currentRide = rideProv.currentRide;
    final takenBanner = rideProv.takenByOtherBanner;
    if (takenBanner != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        rideProv.clearTakenByOtherBanner();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(takenBanner),
            backgroundColor: Colors.orange.shade700,
          ),
        );
      });
    }
    final driver = driverProv.driverProfile;

    _ensureRiderPhone(currentRide?.riderId);

    if (currentRide == null) {
      _lastNavRideStageKey = null;
      _offRouteTracker.reset();
    } else if (currentRide.status == RideStatus.accepted ||
        currentRide.status == RideStatus.driverArrived ||
        currentRide.status == RideStatus.inProgress) {
      final stageKey =
          '${currentRide.id}_${currentRide.status.name}_stop_${currentRide.currentStopIndex}';
      if (_lastNavRideStageKey != stageKey) {
        final wasAcceptedTransition = currentRide.status == RideStatus.accepted &&
            (_lastNavRideStageKey == null ||
                !_lastNavRideStageKey!.startsWith('${currentRide.id}_accepted'));
        _lastNavRideStageKey = stageKey;
        _offRouteTracker.reset();
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          if (wasAcceptedTransition) {
            Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Ride Accepted! Starting turn-by-turn navigation...'),
                backgroundColor: AppTheme.emeraldGreen,
                duration: Duration(seconds: 2),
              ),
            );
          }
          if (!_isMapPanned && _is3DNavigationMode) {
            _enterDrivingModeCamera(
              locProv: locProv,
              activeRide: currentRide,
              force: true,
            );
          }
          await _viewModel.getOrFetchRoute(
            currentRide,
            driverLat: locProv.latitude,
            driverLng: locProv.longitude,
          );
          if (mounted && !_isMapPanned && _is3DNavigationMode) {
            _enterDrivingModeCamera(
              locProv: locProv,
              activeRide: currentRide,
              force: true,
            );
          }
        });
      } else {
        if (!_isMapPanned &&
            _is3DNavigationMode &&
            _lastNavEnteredStageKey != stageKey &&
            _mapController != null) {
          _lastNavEnteredStageKey = stageKey;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _isMapPanned || !_is3DNavigationMode) return;
            _enterDrivingModeCamera(
              locProv: locProv,
              activeRide: currentRide,
              force: true,
            );
          });
        }
        final activePts =
            _viewModel.getCachedRoutePlan(currentRide.id)?.routes.firstOrNull?.polylinePoints;
        if (activePts != null &&
            (locProv.latitude != 0.0 || locProv.longitude != 0.0) &&
            _offRouteTracker.shouldReroute(
              LatLng(locProv.latitude, locProv.longitude),
              activePts,
            )) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            unawaited(
              _viewModel.getOrFetchRoute(
                currentRide,
                driverLat: locProv.latitude,
                driverLng: locProv.longitude,
                forceRefresh: true,
              ),
            );
          });
        }
        if (currentRide.status == RideStatus.accepted &&
            _autoArrivedNotifiedRideId != currentRide.id &&
            (locProv.latitude != 0.0 || locProv.longitude != 0.0) &&
            isWithinArrivalRadius(
              LatLng(locProv.latitude, locProv.longitude),
              LatLng(currentRide.pickup.latitude, currentRide.pickup.longitude),
            )) {
          _autoArrivedNotifiedRideId = currentRide.id;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _viewModel.signalArrival(rideProv);
          });
        }
      }
    }

    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) {
        final screenHeight = MediaQuery.sizeOf(context).height;
        final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
        final isNavigating = currentRide != null;

        return Scaffold(
          key: _scaffoldKey,
          drawer: const DriverAnalyticsDrawer(),
          backgroundColor: c.canvas,
          body: Stack(
            children: [
              // 1. Dark Mode Real Google Maps View with Live Navigation
              GoogleMapView(
                  initialCenter: LatLng(locProv.latitude, locProv.longitude),
                  initialZoom: 15,
                  mode: currentRide != null
                      ? MapMode.navigation
                      : MapMode.viewOnly,
                  mapPadding: EdgeInsets.only(
                    top: currentRide != null
                        ? NativeMapController.computeDrivingTopPadding(
                            screenHeight: screenHeight,
                            bottomPadding:
                                _bottomCardHeight > 0 ? _bottomCardHeight + 16 : 120.0,
                          )
                        : 0.0,
                    bottom: _bottomCardHeight > 0 ? _bottomCardHeight + 16 : 0,
                  ),
                  onCameraMoveStarted: (isGesture) {
                    if (isGesture && !_isMapPanned) {
                      setState(() => _isMapPanned = true);
                    }
                  },
                  semanticsLabel: currentRide == null
                      ? 'Map of your area. You are online and awaiting requests.'
                      : 'Navigation map. Trip status: ${currentRide.status.displayName}.',
                  darkMode: true,
                  showTraffic: _showTraffic,
                  circles: _buildDemandCircles(),
                  onControllerCreated: (controller) {
                    _mapController = controller;
                  },
                  markers: {
                    MapMarkers.driver(
                      driverId: 'self',
                      pos: LatLng(locProv.latitude, locProv.longitude),
                      heading: locProv.heading,
                      zIndexInt: 100,
                    ),
                    if (currentRide != null) ...[
                      MapMarkers.pickup(
                        LatLng(
                          currentRide.pickup.latitude,
                          currentRide.pickup.longitude,
                        ),
                        id: 'driver_ride_pickup',
                        zIndexInt: 80,
                      ),
                      for (var i = 0; i < currentRide.stops.length; i++)
                        MapMarkers.transitStop(
                          LatLng(
                            currentRide.stops[i].location.latitude,
                            currentRide.stops[i].location.longitude,
                          ),
                          stopNumber: i + 1,
                          id: 'driver_ride_stop_$i',
                          address: currentRide.stops[i].location.address,
                          completed: currentRide.stops[i].isCompleted ||
                              currentRide.stops[i].isSkipped,
                          zIndexInt: 75,
                        ),
                      MapMarkers.dropoff(
                        LatLng(
                          currentRide.dropoff.latitude,
                          currentRide.dropoff.longitude,
                        ),
                        id: 'driver_ride_dropoff',
                        zIndexInt: 80,
                      ),
                      ...currentRide.waypoints
                          .where((w) => w['completed'] != true && w['lat'] != null && w['lng'] != null)
                          .map((w) {
                        final isPickup = w['type'] == 'pickup';
                        final lat = (w['lat'] as num).toDouble();
                        final lng = (w['lng'] as num).toDouble();
                        final wId = 'waypoint_${w['rideId']}_${w['type']}';
                        return isPickup
                            ? MapMarkers.pickup(LatLng(lat, lng), id: wId, zIndexInt: 80)
                            : MapMarkers.dropoff(LatLng(lat, lng), id: wId, zIndexInt: 80);
                      }),
                    ],
                  },
                  polylines: {
                    if (currentRide == null && _coPilotRoutePoints.length >= 2)
                      Polyline(
                        polylineId: const PolylineId('driver_copilot_route'),
                        points: _coPilotRoutePoints,
                        color: AppTheme.accentCyan,
                        width: 5,
                      ),
                    if (currentRide != null) ...[
                      ...() {
                        final cachedPlan =
                            _viewModel.getCachedRoutePlan(currentRide.id);
                        if (cachedPlan == null) {
                          _viewModel.getOrFetchRoute(currentRide);
                        }
                        final route = cachedPlan?.routes.firstOrNull;
                        final routePoints = route?.polylinePoints;
                        final points = (routePoints != null &&
                                routePoints.isNotEmpty)
                            ? routePoints
                            : [
                                LatLng(locProv.latitude, locProv.longitude),
                                LatLng(
                                  currentRide.pickup.latitude,
                                  currentRide.pickup.longitude,
                                ),
                                LatLng(
                                  currentRide.dropoff.latitude,
                                  currentRide.dropoff.longitude,
                                ),
                              ];

                        final intervals =
                            route?.trafficIntervals ?? const <TrafficInterval>[];

                        return [
                          Polyline(
                            polylineId: const PolylineId('driver_route_casing'),
                            points: points,
                            color: AppTheme.primaryNavy,
                            width: 14,
                            jointType: JointType.round,
                            startCap: Cap.roundCap,
                            endCap: Cap.roundCap,
                            geodesic: false,
                            zIndex: 0,
                          ),
                          Polyline(
                            polylineId: const PolylineId('driver_route_fill'),
                            points: points,
                            color: AppTheme.accentCyan,
                            width: 9,
                            jointType: JointType.round,
                            startCap: Cap.roundCap,
                            endCap: Cap.roundCap,
                            geodesic: false,
                            zIndex: 1,
                          ),
                          if (_showTraffic && intervals.isNotEmpty)
                            ...TrafficInterval.segment(points, intervals)
                                .asMap()
                                .entries
                                .map((entry) {
                              final interval = entry.value.interval;
                              final isJam = interval?.isJam == true;
                              final isSlow = interval?.isSlow == true;
                              final color = isJam
                                  ? AppTheme.sunsetCoral
                                  : (isSlow
                                      ? AppTheme.amberWarning
                                      : AppTheme.emeraldGreen);
                              return Polyline(
                                polylineId: PolylineId(
                                  'driver_route_traffic_${entry.key}',
                                ),
                                points: entry.value.points,
                                color: color,
                                width: 9,
                                jointType: JointType.round,
                                startCap: Cap.roundCap,
                                endCap: Cap.roundCap,
                                geodesic: false,
                                zIndex: 2,
                              );
                            }),
                        ];
                      }(),
                    ],
                  },
                ),

              // 1b. Active emergency alert banner
              if (rideProv.activeSos != null)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: SafeArea(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: layout.horizontalPadding,
                        vertical: layout.scale(8),
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: layout.maxCardWidth,
                        ),
                        child: _buildSosBanner(layout, rideProv, locProv),
                      ),
                    ),
                  ),
                ),

              // 2. Live Navigation HUD when actively driving, or Top Header Bar
              if (currentRide != null &&
                  currentRide.status != RideStatus.requested) ...[
                () {
                  final cachedPlan =
                      _viewModel.getCachedRoutePlan(currentRide.id);
                  final route = cachedPlan?.routes.firstOrNull;
                  final isEnRouteToDropoff =
                      currentRide.status == RideStatus.inProgress;
                  final activeStop = currentRide.activeStop;
                  final targetName = isEnRouteToDropoff
                      ? (activeStop != null
                          ? 'Stop ${activeStop.stopIndex + 1}: ${activeStop.location.address}'
                          : currentRide.dropoff.address)
                      : currentRide.pickup.address;

                  return RepaintBoundary(
                    child: LiveNavigationHud(
                    isDriver: true,
                    activeRoute: route,
                    currentVehicleLocation:
                        LatLng(locProv.latitude, locProv.longitude),
                    currentSpeedKmh: locProv.currentSpeedKmh,
                    accuracyMeters: locProv.accuracyMeters,
                    heading: locProv.heading,
                    destinationAddress: targetName,
                    remainingDistanceKm: route?.distanceKm ?? 2.5,
                    remainingDurationMin: route?.durationMin ?? 6.0,
                    isMapPanned: _isMapPanned,
                    is3DMode: _is3DNavigationMode,
                    isTrafficLayerActive: _showTraffic,
                    bottomControlsOffset: _bottomCardHeight + 12.0,
                    onRecenter: () {
                      setState(() => _isMapPanned = false);
                      if (_is3DNavigationMode) {
                        _enterDrivingModeCamera(
                          locProv: locProv,
                          activeRide: currentRide,
                          force: true,
                        );
                      } else {
                        _mapController?.animateCamera(
                          CameraUpdate.newCameraPosition(
                            CameraPosition(
                              target:
                                  LatLng(locProv.latitude, locProv.longitude),
                              zoom: 16.5,
                              bearing: 0.0,
                              tilt: 0.0,
                            ),
                          ),
                        );
                      }
                    },
                    onToggle3D: (is3D) {
                      setState(() => _is3DNavigationMode = is3D);
                      if (_is3DNavigationMode) {
                        _enterDrivingModeCamera(
                          locProv: locProv,
                          activeRide: currentRide,
                          force: true,
                        );
                      } else {
                        _mapController?.animateCamera(
                          CameraUpdate.newCameraPosition(
                            CameraPosition(
                              target:
                                  LatLng(locProv.latitude, locProv.longitude),
                              zoom: 16.5,
                              bearing: 0.0,
                              tilt: 0.0,
                            ),
                          ),
                        );
                      }
                    },
                    onToggleTraffic: (trafficActive) {
                      setState(() => _showTraffic = trafficActive);
                    },
                  ),
                  );
                }(),
              ] else
                SafeArea(
                  child: Align(
                    alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: layout.maxCardWidth),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: layout.horizontalPadding,
                        vertical: layout.scale(8),
                      ),
                      child: StaggeredEntryWidget(
                        index: 0,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_shouldShowWomenDriverPromo(driver))
                              _buildWomenDriverPromoBanner(
                                layout: layout,
                                driver: driver,
                                driverProv: driverProv,
                                isDark: isDark,
                              ),
                            if (_shouldShowCredibilityCard(driver, driverProv))
                              _buildCredibilityCard(
                                layout: layout,
                                c: c,
                                isDark: isDark,
                              ),
                            GlassContainer(
                              borderRadius: 18,
                              blur: 20,
                              padding: EdgeInsets.symmetric(
                                horizontal: layout.scale(12),
                                vertical: layout.isHeightCompact ? 8 : layout.scale(10),
                              ),
                              shadows: driverProv.isOnline
                                  ? AppTheme.glowShadow(
                                      AppTheme.emeraldGreen,
                                      opacity: 0.25,
                                      blur: 16,
                                    )
                                  : (isDark ? AppTheme.darkElevation : AppTheme.subtleElevation),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                              Row(
                                children: [
                                  InkWell(
                                    onTap: () => _scaffoldKey.currentState?.openDrawer(),
                                    borderRadius: BorderRadius.circular(10),
                                    child: Container(
                                      padding: const EdgeInsets.all(6),
                                      margin: const EdgeInsets.only(right: 8),
                                      decoration: BoxDecoration(
                                        color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: const Icon(
                                        Icons.menu_rounded,
                                        color: AppTheme.emeraldGreen,
                                        size: 17,
                                      ),
                                    ),
                                  ),
                                  driverProv.isOnline
                                      ? PulsingGlowWidget(
                                          glowColor: AppTheme.emeraldGreen,
                                          child: CircleAvatar(
                                            radius: layout.isHeightCompact ? 14 : 16,
                                            backgroundColor: AppTheme.emeraldGreen,
                                            child: Icon(
                                              _vehicleIconForType(driver.vehicle.type),
                                              color: Colors.white,
                                              size: 16,
                                            ),
                                          ),
                                        )
                                      : CircleAvatar(
                                          radius: layout.isHeightCompact ? 14 : 16,
                                          backgroundColor: Colors.grey.withValues(
                                            alpha: 0.2,
                                          ),
                                          child: Icon(
                                            _vehicleIconForType(driver.vehicle.type),
                                            color: Colors.grey,
                                            size: 16,
                                          ),
                                        ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          driverProv.isOnline
                                              ? (driverProv.isSyncingOnlineState
                                                  ? 'ONLINE • Syncing…'
                                                  : 'ONLINE • Live GPS')
                                              : 'OFFLINE',
                                          style: TextStyle(
                                            color: driverProv.isOnline
                                                ? AppTheme.emeraldGreen
                                                : Colors.grey,
                                            fontWeight: FontWeight.w800,
                                            fontSize: layout.fontSize(12),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        Text(
                                          'Earnings: ${CurrencyFormatter.format(driver.totalEarnings)} • 2% Fee',
                                          style: TextStyle(
                                            color: isDark ? Colors.white70 : c.textMuted,
                                            fontSize: layout.fontSize(11),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Transform.scale(
                                    scale: 0.85,
                                    child: Switch(
                                      value: driverProv.isOnline,
                                      activeThumbColor: AppTheme.accentCyan,
                                      onChanged: (val) async {
                                        if (!val) {
                                          // Switching OFF: show credibility & status confirmation first
                                          final confirmed = await DriverStatusCredibilityDialog.show(
                                            context,
                                            isGoingOnline: false,
                                          );
                                          if (confirmed != true || !context.mounted) {
                                            return;
                                          }
                                        } else {
                                          if (!driverProv.isCnicVerified) {
                                            await driverProv.ensureProfileHydrated();
                                            if (!context.mounted) return;
                                          }
                                          if ((AppConstants.kRequireDriverVerification ||
                                                  kRequireCnicToGoOnline) &&
                                              !driverProv.isCnicVerified) {
                                            await CnicRequiredDialog.show(
                                              context,
                                              cnicStatus: driver.cnicStatus,
                                              cnicFrontVerified:
                                                  driverProv.isCnicFrontVerified,
                                              cnicBackVerified:
                                                  driverProv.isCnicBackVerified,
                                              rejectionReason: driver.cnicRejectionReason,
                                              onVerifyNow: () {
                                                Navigator.of(context).push(
                                                  MaterialPageRoute(
                                                    builder: (_) => const DriverVerificationScreen(),
                                                  ),
                                                );
                                              },
                                              onAutoVerifiedProceed: () {
                                                if (!mounted) return;
                                                unawaited(
                                                  _viewModel.toggleOnline(
                                                    driverProv: driverProv,
                                                    locProv: locProv,
                                                    online: true,
                                                  ),
                                                );
                                              },
                                            );
                                            return;
                                          }
                                          if (!driver.vehicle.isConfigured) {
                                            _showVehicleSetupRequiredDialog(context);
                                            return;
                                          }
                                          if (kEnableLicenseGracePeriod && driverProv.isLicenseGraceExpired) {
                                            await showDialog<void>(
                                              context: context,
                                              builder: (ctx) => AlertDialog(
                                                title: const Text('Driving License Required'),
                                                content: const Text(
                                                  'Your 15-ride / 14-day Driving License grace period has ended. Upload your valid Driving License to go online.',
                                                ),
                                                actions: [
                                                  TextButton(
                                                    onPressed: () => Navigator.of(ctx).pop(),
                                                    child: const Text('Cancel'),
                                                  ),
                                                  ElevatedButton(
                                                    onPressed: () {
                                                      Navigator.of(ctx).pop();
                                                      Navigator.of(context).push(
                                                        MaterialPageRoute(
                                                          builder: (_) => const DriverVerificationScreen(),
                                                        ),
                                                      );
                                                    },
                                                    child: const Text('Upload License'),
                                                  ),
                                                ],
                                              ),
                                            );
                                            return;
                                          }

                                          // 1. Foreground Location Prominent Disclosure -> OS runtime prompt
                                          final granted = await PermissionDisclosures
                                              .ensureForegroundLocation(
                                            context,
                                            asDriver: true,
                                          );
                                          if (!context.mounted) return;
                                          if (!granted &&
                                              await locProv.permissionStatus() ==
                                                  false) {
                                            if (!context.mounted) return;
                                            await locProv.evaluateLocationState(
                                              fetchIfReady: false,
                                            );
                                            if (!context.mounted) return;
                                            if (locProv.issueType !=
                                                LocationIssueType.none) {
                                              await LocationFallbackPrompt.show(
                                                context,
                                                locationProvider: locProv,
                                                showManualFallback: false,
                                              );
                                            } else {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                const SnackBar(
                                                  content: Text(
                                                    'Location access is required to go online. You can enable it in your device Settings.',
                                                  ),
                                                ),
                                              );
                                            }
                                            return;
                                          }

                                          // 2. Background Location Prominent Disclosure -> OS runtime prompt ("Allow all the time")
                                          if (!context.mounted) return;
                                          await PermissionDisclosures
                                              .ensureBackgroundLocation(context);
                                          if (!context.mounted) return;
                                          final issue = await locProv
                                              .evaluateLocationState(
                                            fetchIfReady: false,
                                          );
                                          if (context.mounted &&
                                              issue != LocationIssueType.none) {
                                            await LocationFallbackPrompt.show(
                                              context,
                                              locationProvider: locProv,
                                              showManualFallback: false,
                                            );
                                          }
                                        }
                                        final error = await _viewModel.toggleOnline(
                                          driverProv: driverProv,
                                          locProv: locProv,
                                          online: val,
                                        );
                                        if (error != null && context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(
                                              content: Text(error),
                                              backgroundColor: AppTheme.sunsetCoral,
                                              action: !driver.vehicle.isConfigured
                                                  ? SnackBarAction(
                                                      label: 'Setup Vehicle',
                                                      textColor: Colors.white,
                                                      onPressed: () {
                                                        Navigator.of(context).push(
                                                          MaterialPageRoute(
                                                            builder: (_) => const DriverVerificationScreen(),
                                                          ),
                                                        );
                                                      },
                                                    )
                                                  : null,
                                            ),
                                          );
                                        } else if (error == null &&
                                            val &&
                                            context.mounted) {
                                          await PermissionDisclosures
                                              .ensureNotifications(context);
                                          if (context.mounted) {
                                            DriverStatusCredibilityDialog.show(
                                              context,
                                              isGoingOnline: true,
                                            );
                                            locProv.checkAndPromptOemFixIfNeeded(
                                              context,
                                              isDriverOnline: true,
                                            );
                                          }
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                              SizedBox(height: layout.isHeightCompact ? 6 : 8),
                              if (!driverProv.isCnicVerified)
                                _buildCnicWarningBanner(context, driver, driverProv),
                              // Streamlined Horizontal Quick Actions Row
                              SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                physics: const BouncingScrollPhysics(),
                                child: Row(
                                  children: [
                                    // Hands-Free Roman Urdu Voice Alerts Pill
                                    InkWell(
                                      key: const Key('voice_alerts_pill'),
                                      onTap: () async {
                                        final next = !DriverVoiceOfferService.instance.isEnabled;
                                        await DriverVoiceOfferService.instance.setEnabled(next);
                                        if (mounted) setState(() {});
                                      },
                                      borderRadius: BorderRadius.circular(16),
                                      child: Container(
                                        margin: const EdgeInsets.only(right: 8),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: DriverVoiceOfferService.instance.isEnabled
                                              ? AppTheme.emeraldGreen.withValues(alpha: 0.16)
                                              : c.surfaceRaised,
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: DriverVoiceOfferService.instance.isEnabled
                                                ? AppTheme.emeraldGreen.withValues(alpha: 0.5)
                                                : c.border,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              DriverVoiceOfferService.instance.isEnabled
                                                  ? Icons.volume_up_rounded
                                                  : Icons.volume_off_rounded,
                                              size: 15,
                                              color: DriverVoiceOfferService.instance.isEnabled
                                                  ? AppTheme.emeraldGreen
                                                  : c.textMuted,
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              'Voice Alerts',
                                              style: TextStyle(
                                                fontSize: layout.fontSize(11.5),
                                                fontWeight: FontWeight.w700,
                                                color: DriverVoiceOfferService.instance.isEnabled
                                                    ? AppTheme.emeraldGreen
                                                    : c.textMuted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    // Active Vehicle Switcher Pill (My Garage)
                                    InkWell(
                                      onTap: () => VehicleGarageSheet.show(
                                        context,
                                        driverId: driver.userId,
                                        hasActiveRide: _rideProv?.activeRide != null,
                                        isOnline: driverProv.isOnline,
                                      ),
                                      borderRadius: BorderRadius.circular(16),
                                      child: Container(
                                        margin: const EdgeInsets.only(right: 8),
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF10B981).withValues(alpha: 0.14),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: const Color(0xFF10B981).withValues(alpha: 0.5),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              _vehicleIconForType(driver.vehicle.type),
                                              size: 14,
                                              color: const Color(0xFF10B981),
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              driver.vehicle.isConfigured
                                                  ? '${driver.vehicle.make} ${driver.vehicle.model} • ${driver.vehicle.plate} • Switch ▾'
                                                  : 'My Garage • Add Vehicle ▾',
                                              style: TextStyle(
                                                fontSize: layout.fontSize(10),
                                                fontWeight: FontWeight.w700,
                                                color: const Color(0xFF10B981),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    // Women Only Toggle Pill
                                    InkWell(
                                      onTap: () async {
                                        final error = await _viewModel.toggleFemalePassengersOnly(
                                          driverProv: driverProv,
                                          enabled: !driverProv.femalePassengersOnly,
                                        );
                                        if (error != null && context.mounted) {
                                          _showWomenOnlyDriverGatingDialog(context, error, driver);
                                        }
                                      },
                                      borderRadius: BorderRadius.circular(16),
                                      child: AnimatedContainer(
                                        duration: const Duration(milliseconds: 180),
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                                        decoration: BoxDecoration(
                                          color: driverProv.femalePassengersOnly
                                              ? const Color(0xFFE91E63).withValues(alpha: 0.16)
                                              : (isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04)),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: driverProv.femalePassengersOnly
                                                ? const Color(0xFFE91E63)
                                                : (isDark ? Colors.white24 : Colors.black12),
                                            width: driverProv.femalePassengersOnly ? 1.3 : 1.0,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.female_rounded,
                                              size: 14,
                                              color: driverProv.femalePassengersOnly
                                                  ? const Color(0xFFE91E63)
                                                  : (isDark ? Colors.white70 : Colors.black54),
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              'Women Only',
                                              style: TextStyle(
                                                fontSize: layout.fontSize(10),
                                                fontWeight: driverProv.femalePassengersOnly ? FontWeight.w800 : FontWeight.w600,
                                                color: driverProv.femalePassengersOnly
                                                    ? const Color(0xFFE91E63)
                                                    : (isDark ? Colors.white70 : Colors.black87),
                                              ),
                                            ),
                                            if (driverProv.femalePassengersOnly) ...[
                                              const SizedBox(width: 4),
                                              Container(
                                                width: 5,
                                                height: 5,
                                                decoration: const BoxDecoration(
                                                  color: Color(0xFFE91E63),
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                    if (driver.vehicle.type == 'sevenSeater') ...[
                                      const SizedBox(width: 6),
                                      // 7-Seater Driver: Also Accept 4-Seat Car Rides Toggle Pill
                                      InkWell(
                                        onTap: () async {
                                          await driverProv.setAcceptsStandardCarRides(
                                            !driverProv.acceptsStandardCarRides,
                                          );
                                        },
                                        borderRadius: BorderRadius.circular(16),
                                        child: AnimatedContainer(
                                          duration: const Duration(milliseconds: 180),
                                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                                          decoration: BoxDecoration(
                                            color: driverProv.acceptsStandardCarRides
                                                ? AppTheme.primaryBlue.withValues(alpha: 0.16)
                                                : (isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.04)),
                                            borderRadius: BorderRadius.circular(16),
                                            border: Border.all(
                                              color: driverProv.acceptsStandardCarRides
                                                  ? AppTheme.primaryBlue
                                                  : (isDark ? Colors.white24 : Colors.black12),
                                              width: driverProv.acceptsStandardCarRides ? 1.3 : 1.0,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.directions_car_rounded,
                                                size: 14,
                                                color: driverProv.acceptsStandardCarRides
                                                  ? AppTheme.primaryBlue
                                                  : (isDark ? Colors.white70 : Colors.black54),
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                '+ Car Rides',
                                                style: TextStyle(
                                                  fontSize: layout.fontSize(10),
                                                  fontWeight: driverProv.acceptsStandardCarRides ? FontWeight.w800 : FontWeight.w600,
                                                  color: driverProv.acceptsStandardCarRides
                                                      ? AppTheme.primaryBlue
                                                      : (isDark ? Colors.white70 : Colors.black87),
                                                ),
                                              ),
                                              if (driverProv.acceptsStandardCarRides) ...[
                                                const SizedBox(width: 4),
                                                Container(
                                                  width: 5,
                                                  height: 5,
                                                  decoration: const BoxDecoration(
                                                    color: AppTheme.primaryBlue,
                                                    shape: BoxShape.circle,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                    const SizedBox(width: 6),
                                    // Khata Quick Pill
                                    InkWell(
                                      onTap: () => DriverKhataSheet.show(context),
                                      borderRadius: BorderRadius.circular(16),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                                        decoration: BoxDecoration(
                                          color: AppTheme.emeraldGreen.withValues(alpha: 0.13),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.account_balance_wallet_rounded,
                                              color: AppTheme.emeraldGreen,
                                              size: 13,
                                            ),
                                            const SizedBox(width: 4),
                                            ListenableBuilder(
                                              listenable: DriverKhataService(),
                                              builder: (ctx, _) {
                                                final khata = DriverKhataService().todayKhata;
                                                return Text(
                                                  'Khata: PKR ${khata.netCashProfit.toInt()}',
                                                  style: TextStyle(
                                                    color: AppTheme.emeraldGreen,
                                                    fontWeight: FontWeight.w800,
                                                    fontSize: layout.fontSize(10),
                                                  ),
                                                );
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    ValueListenableBuilder<int>(
                                      valueListenable: rideProv.milestoneQueue.pendingCountNotifier,
                                      builder: (context, pendingCount, _) {
                                        if (pendingCount <= 0) {
                                          return const SizedBox.shrink();
                                        }
                                        return ValueListenableBuilder<bool>(
                                          valueListenable: rideProv.milestoneQueue.isSyncingNotifier,
                                          builder: (context, isSyncing, _) {
                                            return Container(
                                              margin: const EdgeInsets.only(right: 6),
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 9,
                                                vertical: 4.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: AppTheme.amberWarning.withValues(alpha: 0.16),
                                                borderRadius: BorderRadius.circular(16),
                                                border: Border.all(
                                                  color: AppTheme.amberWarning.withValues(alpha: 0.45),
                                                ),
                                              ),
                                              child: Text(
                                                isSyncing
                                                    ? 'Syncing trip updates...'
                                                    : 'Offline Mode • $pendingCount queued',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                  color: AppTheme.amberWarning,
                                                ),
                                              ),
                                            );
                                          },
                                        );
                                      },
                                    ),
                                    // Captain Rewards & 0% Fee Pill
                                    InkWell(
                                      onTap: () => CaptainRewardsSheet.show(context, driverProv),
                                      borderRadius: BorderRadius.circular(16),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                                        decoration: BoxDecoration(
                                          color: driverProv.isFeeWaiverActive
                                              ? AppTheme.emeraldGreen.withValues(alpha: 0.18)
                                              : (driverProv.isFoundingCaptain
                                                  ? const Color(0xFFFFD700).withValues(alpha: 0.18)
                                                  : c.surfaceRaised),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: driverProv.isFeeWaiverActive
                                                ? AppTheme.emeraldGreen.withValues(alpha: 0.45)
                                                : (driverProv.isFoundingCaptain
                                                    ? const Color(0xFFFFD700).withValues(alpha: 0.5)
                                                    : c.border.withValues(alpha: 0.4)),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              driverProv.isFoundingCaptain
                                                  ? Icons.military_tech_rounded
                                                  : (driverProv.isFeeWaiverActive
                                                      ? Icons.verified_rounded
                                                      : Icons.card_giftcard_rounded),
                                              color: driverProv.isFoundingCaptain
                                                  ? const Color(0xFFFFD700)
                                                  : (driverProv.isFeeWaiverActive
                                                      ? AppTheme.emeraldGreen
                                                      : AppTheme.accentCyan),
                                              size: 13,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              driverProv.isFeeWaiverActive
                                                  ? '0% Fee Active • ${driverProv.driverProfile.waiverDaysRemaining}d'
                                                  : (driverProv.isFoundingCaptain
                                                      ? 'Founding Captain'
                                                      : '2% Fee • ${driverProv.driverProfile.verifiedReferralsCount}/5'),
                                              style: TextStyle(
                                                color: driverProv.isFoundingCaptain
                                                    ? const Color(0xFFFFD700)
                                                    : (driverProv.isFeeWaiverActive
                                                        ? AppTheme.emeraldGreen
                                                        : c.textPrimary),
                                                fontWeight: FontWeight.w800,
                                                fontSize: layout.fontSize(10),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    // AI Co-Pilot • Where to Go Quick Pill
                                    InkWell(
                                      key: const Key('driver_ai_copilot_pill'),
                                      onTap: () {
                                        CaptainCoPilotSheet.show(
                                          context,
                                          viewModel: _viewModel,
                                          driverProvider: driverProv,
                                          driverLat: locProv.latitude,
                                          driverLng: locProv.longitude,
                                          isOnline: driverProv.isOnline,
                                          onNavigateToZone: (zone) async {
                                            await _navigateToCoPilotZone(
                                              zone,
                                              locProv.latitude,
                                              locProv.longitude,
                                            );
                                          },
                                        );
                                      },
                                      borderRadius: BorderRadius.circular(16),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                                        decoration: BoxDecoration(
                                          color: AppTheme.accentTeal.withValues(alpha: 0.14),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: AppTheme.accentTeal.withValues(alpha: 0.35),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.psychology,
                                              size: 13,
                                              color: AppTheme.accentTeal,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              _coPilotPillLabel(locProv.latitude, locProv.longitude),
                                              style: TextStyle(
                                                fontSize: layout.fontSize(10),
                                                fontWeight: FontWeight.w700,
                                                color: AppTheme.accentTeal,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    if (driver.isVerified || driverProv.hasPassedAiVerification)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                                        decoration: BoxDecoration(
                                          color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: AppTheme.emeraldGreen.withValues(alpha: 0.4),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.verified_user_rounded,
                                              color: AppTheme.emeraldGreen,
                                              size: 13,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              'Verified Captain',
                                              style: TextStyle(
                                                color: AppTheme.emeraldGreen,
                                                fontSize: layout.fontSize(10),
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    else
                                      InkWell(
                                        onTap: () {
                                          Navigator.of(context).push(
                                            MaterialPageRoute(
                                              builder: (_) => const DriverVerificationScreen(),
                                            ),
                                          );
                                        },
                                        borderRadius: BorderRadius.circular(16),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? AppTheme.accentCyan.withValues(alpha: 0.12)
                                                : AppTheme.primaryBlue.withValues(alpha: 0.08),
                                            borderRadius: BorderRadius.circular(16),
                                            border: Border.all(
                                              color: isDark
                                                  ? AppTheme.accentCyan.withValues(alpha: 0.3)
                                                  : AppTheme.primaryBlue.withValues(alpha: 0.25),
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.shield_outlined,
                                                color: isDark ? AppTheme.accentCyan : AppTheme.primaryBlue,
                                                size: 13,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                'Standard • Boost Credibility',
                                                style: TextStyle(
                                                  color: isDark ? AppTheme.accentCyan : AppTheme.primaryBlue,
                                                  fontSize: layout.fontSize(10),
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                    ),
                  ),
                ),
              ),

              // 2b. En-Route Incoming Pool Request Card
              if (_viewModel.enRoutePoolOffer != null && currentRide != null)
                _buildEnRoutePoolOfferCard(layout, rideProv, isDark),

              // 2c. Live Demand Repositioning Nudge Banner
              if (_viewModel.repositioningNudge != null && currentRide == null)
                _buildRepositioningNudgeBanner(layout, isDark),

              // 3. Bottom Cockpit Card
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Builder(
                  builder: (context) {
                    if (currentRide != null && currentRide.id != _lastOfferRideId) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && _lastOfferRideId != currentRide.id) {
                          setState(() {
                            _lastOfferRideId = currentRide.id;
                            _isBottomSheetMinimized = false;
                          });
                        }
                      });
                    }
                    if (currentRide == null && !driverProv.isOnline) {
                      if (_bottomCardHeight != 0.0) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && _bottomCardHeight != 0.0) {
                            setState(() => _bottomCardHeight = 0.0);
                          }
                        });
                      }
                      return const SizedBox.shrink();
                    }
                    if (currentRide != null) {
                      final displayFare =
                          currentRide.acceptedFare ?? currentRide.offeredFare;
                      final activeStop = currentRide.activeStop;
                      final targetAddr =
                          currentRide.status == RideStatus.inProgress
                              ? (activeStop != null
                                  ? 'Stop ${activeStop.stopIndex + 1}: ${activeStop.location.address}'
                                  : currentRide.dropoff.address)
                              : currentRide.pickup.address;

                      Widget? compactAction;
                      if (currentRide.status == RideStatus.requested) {
                        final isBusy = _sendingOfferRideIds.contains(currentRide.id) ||
                            _viewModel.isBiddingBusy;
                        compactAction = Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: isBusy
                                  ? null
                                  : () => _declineIncomingRideWithFeedback(
                                        rideProv: rideProv,
                                        driver: driverProv.driverProfile,
                                        rideId: currentRide.id,
                                      ),
                              style: TextButton.styleFrom(
                                foregroundColor: AppTheme.sunsetCoral,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: const Size(0, 36),
                              ),
                              child: const Text(
                                'Decline',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            ElevatedButton(
                              onPressed: isBusy
                                  ? null
                                  : () => _acceptRideAtomicallyWithFeedback(
                                        rideProv: rideProv,
                                        driver: driverProv.driverProfile,
                                        driverName: authProv.currentUser.fullName,
                                        rideId: currentRide.id,
                                        fare: currentRide.offeredFare,
                                      ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppTheme.emeraldGreen,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                minimumSize: const Size(0, 36),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: Text(
                                _sendingOfferRideIds.contains(currentRide.id)
                                    ? 'Accepting...'
                                    : 'Accept',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        );
                      } else if (currentRide.status == RideStatus.accepted) {
                        compactAction = Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Cancel Ride',
                              onPressed: () => _showCancelActiveRideSheet(
                                rideProv: rideProv,
                                driver: driverProv.driverProfile,
                                rideId: currentRide.id,
                              ),
                              icon: const Icon(
                                Icons.cancel_outlined,
                                color: AppTheme.sunsetCoral,
                                size: 20,
                              ),
                            ),
                            ElevatedButton(
                              onPressed: () => _viewModel.signalArrival(rideProv),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppTheme.accentCyan,
                                foregroundColor: AppTheme.primaryNavy,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                minimumSize: const Size(0, 36),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: const Text(
                                'Arrived',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        );
                      } else if (currentRide.status == RideStatus.driverArrived) {
                        compactAction = ElevatedButton(
                          onPressed: () async {
                            final ok = await _viewModel.verifyPinAndStartTrip(rideProv);
                            if (!ok && mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    _viewModel.pinErrorMessage ??
                                        'Drag up to enter 4-digit boarding PIN.',
                                  ),
                                  backgroundColor: AppTheme.sunsetCoral,
                                ),
                              );
                            }
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.emeraldGreen,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: const Text(
                            'Verify PIN',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        );
                      } else if (currentRide.status == RideStatus.inProgress) {
                        compactAction = ElevatedButton(
                          onPressed: () => _viewModel.completeActiveTrip(
                            rideProv: rideProv,
                            driverProv: driverProv,
                            authProv: authProv,
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.emeraldGreen,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: const Text(
                            'Complete',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        );
                      }

                      final cachedPlan =
                          _viewModel.getCachedRoutePlan(currentRide.id);
                      final route = cachedPlan?.routes.firstOrNull;
                      final etaMin =
                          (route?.durationMin ?? currentRide.durationMin)
                              .round()
                              .clamp(1, 999);
                      final distKm =
                          route?.distanceKm ?? currentRide.distanceKm;
                      final isOffer =
                          currentRide.status == RideStatus.requested;

                      return CollapsibleRouteSheet(
                        resetKey:
                            'active_${currentRide.id}_${currentRide.status.name}',
                        initialExpanded: false,
                        dragUpCue: isOffer
                            ? 'Drag up to see route details'
                            : 'Drag up for steps',
                        maxWidth: layout.maxCardWidth,
                        horizontalPadding: layout.horizontalPadding,
                        compactTitle: isOffer
                            ? 'Incoming Request • ${CurrencyFormatter.format(displayFare)}'
                            : '${currentRide.status.displayName} • $etaMin min',
                        compactSubtitle: isOffer
                            ? '${distKm.toStringAsFixed(1)} km • ${currentRide.dropoff.address} • Drag up'
                            : '$targetAddr • Drag up for steps',
                        compactAction: compactAction,
                        onHeightChanged: (h) {
                          if ((_bottomCardHeight - h).abs() > 1.0 && mounted) {
                            setState(() => _bottomCardHeight = h);
                          }
                        },
                        expandedChild: _buildActiveDriverRideCard(
                          layout,
                          currentRide,
                          rideProv,
                          driverProv,
                          authProv,
                        ),
                      );
                    }

                    final requests = rideProv
                        .eligibleAvailableRidesFor(
                          driverProv.driverProfile,
                          filter: _radarFilter,
                        )
                        .where((r) => r.riderId != authProv.currentUser.id)
                        .toList();
                    final unseenIds = requests
                        .map((r) => r.id)
                        .where((id) => !_seenRequestIds.contains(id))
                        .toList();
                    if (unseenIds.isNotEmpty) {
                      _seenRequestIds.addAll(unseenIds);
                      HapticFeedback.mediumImpact();
                    }
                    final unrecordedViewIds = requests
                        .where(
                          (r) =>
                              r.status == RideStatus.requested &&
                              r.riderId != authProv.currentUser.id &&
                              !_recordedViewedRideIds.contains(r.id),
                        )
                        .map((r) => r.id)
                        .toList();
                    if (unrecordedViewIds.isNotEmpty) {
                      _recordedViewedRideIds.addAll(unrecordedViewIds);
                      final drvId = driverProv.driverProfile.userId;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted) return;
                        for (final id in unrecordedViewIds) {
                          rideProv.recordRideViewed(id, driverId: drvId);
                        }
                      });
                    }
                    final firstReq = requests.isNotEmpty
                        ? requests.firstWhere(
                            (r) => r.id == _selectedRequestId,
                            orElse: () => requests.first,
                          )
                        : null;
                    return CollapsibleRouteSheet(
                      resetKey: firstReq != null
                          ? 'offer_${firstReq.id}'
                          : 'waiting_online',
                      initialExpanded: false,
                      dragUpCue: 'Drag up for ride details',
                      maxWidth: layout.maxCardWidth,
                      horizontalPadding: layout.horizontalPadding,
                      compactTitle: firstReq != null
                          ? 'Incoming Request • ${CurrencyFormatter.format(firstReq.offeredFare)}'
                          : 'Online • Waiting for rides',
                      compactSubtitle: firstReq != null
                          ? '${firstReq.distanceKm.toStringAsFixed(1)} km • ${firstReq.dropoff.address} • Drag up'
                          : 'Auto-accept: ${_viewModel.autoAcceptMode.name}',
                      compactAction: firstReq != null
                          ? ElevatedButton(
                              onPressed: (_viewModel.isBiddingBusy ||
                                      _sendingOfferRideIds.contains(firstReq.id))
                                  ? null
                                  : () => _acceptRideAtomicallyWithFeedback(
                                        rideProv: rideProv,
                                        driver: driverProv.driverProfile,
                                        driverName: authProv.currentUser.fullName,
                                        rideId: firstReq.id,
                                        fare: firstReq.offeredFare,
                                      ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppTheme.emeraldGreen,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                minimumSize: const Size(0, 36),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: const Text(
                                'Accept',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            )
                          : null,
                      onHeightChanged: (h) {
                        if ((_bottomCardHeight - h).abs() > 1.0 && mounted) {
                          setState(() => _bottomCardHeight = h);
                        }
                      },
                      expandedChild: _buildWaitingOrEarningsCard(
                        layout,
                        driver,
                        driverProv,
                        rideProv,
                        authProv,
                      ),
                    );
                  },
                ),
              ),
              if (rideProv.errorLogs.isEmpty)
                AdaptiveAskAiButton(
                  screenHeight: screenHeight,
                  topHeaderHeight: kToolbarHeight,
                  bottomCardHeight: _bottomCardHeight,
                  bottomAdInset: _bottomAdHeight,
                  keyboardInset: keyboardInset,
                  safeTop: MediaQuery.paddingOf(context).top,
                  safeBottom: MediaQuery.paddingOf(context).bottom,
                  rightStackReservedHeight: currentRide == null ? 132.0 : 0.0,
                  isPinningOnMap: false,
                  isNavigating: isNavigating,
                  onPressed: () async {
                    final allowed = await AiConsentDialog.ensureConsent(context);
                    if (!allowed || !context.mounted) return;
                    Navigator.of(context).pushNamed('/ai-chat');
                  },
                ),

              // Persistent In-Scaffold Copyable Error Log Panel (top z-index above Ask AI)
              Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        layout.horizontalPadding,
                        layout.scale(74),
                        layout.horizontalPadding,
                        0,
                      ),
                      child: InScaffoldErrorLogBanner(
                        entries: rideProv.errorLogs,
                        listenToGlobalDiagnostics: true,
                        onClear: rideProv.clearErrorLogs,
                        onOpenGarage: () async {
                          await VehicleGarageSheet.show(
                            context,
                            driverId: driver.userId,
                            hasActiveRide: _rideProv?.activeRide != null,
                            isOnline: driverProv.isOnline,
                          );
                          if (!context.mounted) return;
                          await driverProv.loadForUser(driver.userId);
                          if (driverProv.driverProfile.vehicle.isConfigured &&
                              (driverProv.driverProfile.activeVehicleId?.isNotEmpty ?? false)) {
                            rideProv.clearErrorLogs();
                          }
                        },
                      ),
                    ),
                  ),
                ),
            ],
          ),
          floatingActionButton: currentRide != null
              ? null
              : Padding(
                  padding: EdgeInsets.only(
                    bottom: _bottomCardHeight + (layout.isHeightCompact ? 8 : 12),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      FloatingActionButton.small(
                        heroTag: 'driver_hotspots_btn',
                        tooltip: _viewModel.showHotspots ? 'Hide Demand Hotspots' : 'Show Demand Hotspots',
                        backgroundColor: _viewModel.showHotspots ? AppTheme.amberWarning : AppTheme.primaryNavy,
                        foregroundColor: _viewModel.showHotspots ? Colors.black : Colors.white,
                        child: Icon(_viewModel.showHotspots ? Icons.local_fire_department : Icons.local_fire_department_outlined, size: 20),
                        onPressed: () => setState(() => _viewModel.toggleHotspots()),
                      ),
                      const SizedBox(height: 8),
                      FloatingActionButton.small(
                        heroTag: 'driver_history_btn',
                        tooltip: 'Trip History',
                        backgroundColor: AppTheme.primaryNavy,
                        foregroundColor: AppTheme.accentCyan,
                        child: const Icon(Icons.history_rounded, size: 20),
                        onPressed: () => Navigator.of(context).pushNamed('/history'),
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }

  Widget _buildSosBanner(
    ResponsiveLayoutHelper layout,
    RideProvider rideProv,
    LocationProvider locProv,
  ) {
    final sos = rideProv.activeSos!;
    final age = DateTime.now().difference(sos.createdAt);
    final ageLabel = age.inMinutes < 1
        ? 'just now'
        : '${age.inMinutes} min ago';

    return Semantics(
      liveRegion: true,
      label: 'Emergency alert active. The rider triggered SOS $ageLabel.',
      child: Container(
        padding: EdgeInsets.all(layout.scale(14)),
        decoration: BoxDecoration(
          color: AppTheme.sunsetCoral,
          borderRadius: BorderRadius.circular(16),
          boxShadow: AppTheme.glowShadow(
            AppTheme.sunsetCoral,
            opacity: 0.5,
            blur: 18,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(Icons.emergency, color: Colors.white, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'EMERGENCY SOS',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        'The rider raised an alert $ageLabel.',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: layout.touchTarget(44),
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: AppTheme.sunsetCoral,
                      ),
                      icon: const Icon(Icons.phone, size: 16),
                      label: const Text(
                        'Call rider',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      onPressed: _riderPhone == null
                          ? null
                          : () => _viewModel.callRider(_riderPhone!),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: layout.touchTarget(44),
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white70),
                      ),
                      icon: const Icon(Icons.local_police, size: 16),
                      label: const Text(
                        'Call 15',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      onPressed: () => _viewModel.callEmergencyServices(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: layout.touchTarget(40),
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                icon: const Icon(Icons.check_circle_outline, size: 16),
                label: const Text(
                  'Rider is safe — close alert',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                onPressed: () => _closeSos(rideProv),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _closeSos(RideProvider rideProv) async {
    final confirmed = await confirmAction(
      context,
      title: 'Close this alert?',
      message:
          'This marks the emergency as resolved for everyone on the trip. Only do '
          'this if the rider has told you they are safe. The incident is still logged.',
      confirmLabel: 'Close alert',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    final error = await rideProv.resolveActiveSos(note: 'Closed by driver');

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error ?? 'Alert closed. Thank you for confirming.'),
        backgroundColor: error == null
            ? AppTheme.emeraldGreen
            : AppTheme.sunsetCoral,
      ),
    );
  }

  Widget _buildWaitingOrEarningsCard(
    ResponsiveLayoutHelper layout,
    DriverProfile driver,
    DriverProvider driverProv,
    RideProvider rideProv,
    AuthProvider authProv,
  ) {
    final c = AppColors.of(layout.context);
    final isDark = Theme.of(layout.context).brightness == Brightness.dark;
    final allRequests = driverProv.isOnline
        ? rideProv.eligibleAvailableRidesFor(driver, filter: _radarFilter)
        : const <RideModel>[];
    final requests = allRequests
        .where((r) => r.riderId != authProv.currentUser.id)
        .toList();
    final hasOwnTestRide = allRequests.any(
      (r) => r.riderId == authProv.currentUser.id && authProv.currentUser.id.isNotEmpty,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: isDark ? Colors.white24 : Colors.black26,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        SizedBox(height: layout.scale(12)),

        if (driverProv.isOnline) ...[
          // Auto-Acceptance Settings Card
          Container(
            margin: EdgeInsets.only(bottom: layout.isHeightCompact ? 6 : 8),
            padding: EdgeInsets.symmetric(
              horizontal: layout.scale(10),
              vertical: layout.isHeightCompact ? 6 : layout.scale(8),
            ),
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _viewModel.autoAcceptMode != AutoAcceptMode.off
                    ? AppTheme.accentCyan.withValues(alpha: 0.5)
                    : c.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      _viewModel.autoAcceptMode == AutoAcceptMode.currentRate
                          ? Icons.flash_on_rounded
                          : (_viewModel.autoAcceptMode == AutoAcceptMode.aiValuation
                              ? Icons.auto_awesome
                              : Icons.touch_app_rounded),
                      size: layout.scale(16),
                      color: _viewModel.autoAcceptMode != AutoAcceptMode.off
                          ? AppTheme.accentCyan
                          : c.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Auto-Accept Incoming Rides',
                        style: TextStyle(
                          color: isDark ? Colors.white : c.textPrimary,
                          fontSize: layout.fontSize(11.5),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (_viewModel.autoAcceptMode != AutoAcceptMode.off)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppTheme.accentCyan.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          _viewModel.autoAcceptMode == AutoAcceptMode.currentRate
                              ? 'CURRENT RATE'
                              : 'AI VALUE (±5%)',
                          style: TextStyle(
                            fontSize: layout.fontSize(9),
                            fontWeight: FontWeight.w800,
                            color: AppTheme.accentCyan,
                          ),
                        ),
                      ),
                  ],
                ),
                SizedBox(height: layout.isHeightCompact ? 4 : 6),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _viewModel.setAutoAcceptMode(AutoAcceptMode.off),
                        borderRadius: BorderRadius.circular(8),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: EdgeInsets.symmetric(vertical: layout.isHeightCompact ? 4.5 : 5.5),
                          decoration: BoxDecoration(
                            color: _viewModel.autoAcceptMode == AutoAcceptMode.off
                                ? AppTheme.slateMuted.withValues(alpha: 0.2)
                                : c.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: _viewModel.autoAcceptMode == AutoAcceptMode.off
                                  ? AppTheme.slateMuted
                                  : c.border,
                              width: _viewModel.autoAcceptMode == AutoAcceptMode.off ? 1.5 : 1.0,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              'Manual',
                              style: TextStyle(
                                fontSize: layout.fontSize(10),
                                fontWeight: _viewModel.autoAcceptMode == AutoAcceptMode.off
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _viewModel.autoAcceptMode == AutoAcceptMode.off
                                    ? (isDark ? Colors.white : AppTheme.primaryNavy)
                                    : c.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: InkWell(
                        onTap: () => _viewModel.setAutoAcceptMode(AutoAcceptMode.currentRate),
                        borderRadius: BorderRadius.circular(8),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: EdgeInsets.symmetric(vertical: layout.isHeightCompact ? 4.5 : 5.5),
                          decoration: BoxDecoration(
                            color: _viewModel.autoAcceptMode == AutoAcceptMode.currentRate
                                ? AppTheme.emeraldGreen.withValues(alpha: 0.2)
                                : c.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: _viewModel.autoAcceptMode == AutoAcceptMode.currentRate
                                  ? AppTheme.emeraldGreen
                                  : c.border,
                              width: _viewModel.autoAcceptMode == AutoAcceptMode.currentRate ? 1.5 : 1.0,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              'Current Rate',
                              style: TextStyle(
                                fontSize: layout.fontSize(10),
                                fontWeight: _viewModel.autoAcceptMode == AutoAcceptMode.currentRate
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _viewModel.autoAcceptMode == AutoAcceptMode.currentRate
                                    ? AppTheme.emeraldGreen
                                    : c.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: InkWell(
                        onTap: () => _viewModel.setAutoAcceptMode(AutoAcceptMode.aiValuation),
                        borderRadius: BorderRadius.circular(8),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: EdgeInsets.symmetric(vertical: layout.isHeightCompact ? 4.5 : 5.5),
                          decoration: BoxDecoration(
                            color: _viewModel.autoAcceptMode == AutoAcceptMode.aiValuation
                                ? AppTheme.accentCyan.withValues(alpha: 0.2)
                                : c.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: _viewModel.autoAcceptMode == AutoAcceptMode.aiValuation
                                  ? AppTheme.accentCyan
                                  : c.border,
                              width: _viewModel.autoAcceptMode == AutoAcceptMode.aiValuation ? 1.5 : 1.0,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              'AI Value (±5%)',
                              style: TextStyle(
                                fontSize: layout.fontSize(10),
                                fontWeight: _viewModel.autoAcceptMode == AutoAcceptMode.aiValuation
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _viewModel.autoAcceptMode == AutoAcceptMode.aiValuation
                                    ? AppTheme.accentCyan
                                    : c.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: layout.isHeightCompact ? 4 : 5),
                Text(
                  _viewModel.autoAcceptMode == AutoAcceptMode.currentRate
                      ? 'Instant auto-acceptance at rider\'s offered fare (>= PKR 50).'
                      : (_viewModel.autoAcceptMode == AutoAcceptMode.aiValuation
                          ? 'Auto-accepts bids within ±5% or above AI fair sweet spot.'
                          : 'Manual review: you decide on each incoming bid.'),
                  style: TextStyle(
                    color: c.textMuted,
                    fontSize: layout.fontSize(9.5),
                  ),
                ),
              ],
            ),
          ),

          // Trigger automated acceptance if requests arrive while active
          Builder(
            builder: (ctx) {
              if (requests.isNotEmpty) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  final first = requests.first;
                  final vType = VehicleTypeX.fromString(driver.vehicle.type);
                  final econ = TripEconomics.calculate(
                    distanceKm: first.distanceKm,
                    durationMin: first.durationMin,
                    fare: first.offeredFare,
                    vehicleType: vType,
                    carModel: driver.vehicle.model,
                    platformFeeRate: driverProv.effectivePlatformFeeRate,
                  );
                  final activeRegion =
                      CustomChangeNotifierProvider.maybeOf<LocationProvider>(
                              context)
                          ?.activeRegion;
                  DriverVoiceOfferService.instance.announceOfferIfEligible(
                    first,
                    netProfitPkr: econ.driverNetProfit,
                    region: activeRegion,
                  );
                  if (_viewModel.autoAcceptMode != AutoAcceptMode.off) {
                    _viewModel.evaluateIncomingRidesForAutoAccept(
                      requests: requests,
                      rideProv: rideProv,
                      driver: driverProv.driverProfile,
                      driverName: authProv.currentUser.fullName,
                    );
                  }
                });
              }
              return const SizedBox.shrink();
            },
          ),

          if (hasOwnTestRide)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.amberWarning.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: AppTheme.amberWarning.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: AppTheme.amberWarning,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Your own passenger test ride is hidden (use a 2nd account to accept).',
                      style: TextStyle(
                        color: c.textPrimary,
                        fontSize: layout.fontSize(11),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          Padding(
            key: const Key('driver_radar_filter_row'),
            padding: const EdgeInsets.only(bottom: 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final entry in const [
                    ('all', 'All'),
                    ('rides', 'Rides'),
                    ('cargo', 'Cargo ≤ 20kg'),
                    ('scheduled', 'Scheduled'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(
                          entry.$2,
                          style: TextStyle(
                            fontSize: layout.fontSize(11),
                            fontWeight: FontWeight.w700,
                            color: _radarFilter == entry.$1
                                ? Colors.black
                                : c.textSecondary,
                          ),
                        ),
                        selected: _radarFilter == entry.$1,
                        selectedColor: entry.$1 == 'cargo'
                            ? AppTheme.amberWarning
                            : AppTheme.accentCyan,
                        backgroundColor: c.surfaceRaised,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _radarFilter = entry.$1),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (requests.isEmpty)
            Container(
              padding: EdgeInsets.all(layout.scale(12)),
              decoration: BoxDecoration(
                color: c.surfaceRaised,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.accentCyan,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      label: 'Waiting for ride requests nearby',
                      child: Text(
                        'Waiting for ride requests nearby…',
                        style: TextStyle(
                          color: c.textMuted,
                          fontSize: layout.fontSize(12),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          else ...[
            if (requests.length > 1)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SizedBox(
                  height: 32,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: requests.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (context, idx) {
                      final req = requests[idx];
                      final isSelected = (_selectedRequestId ?? requests.first.id) == req.id;
                      return ChoiceChip(
                        selected: isSelected,
                        onSelected: (_) {
                          HapticFeedback.selectionClick();
                          setState(() => _selectedRequestId = req.id);
                        },
                        label: Text(
                          '#${idx + 1} • ${CurrencyFormatter.format(req.offeredFare)} • ${req.distanceKm.toStringAsFixed(1)} km',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: isSelected
                                ? AppTheme.primaryNavy
                                : (isDark ? Colors.white : c.textPrimary),
                          ),
                        ),
                        selectedColor: AppTheme.accentCyan,
                        backgroundColor: c.surfaceRaised,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      );
                    },
                  ),
                ),
              ),
            for (final request in (requests.length > 1
                ? [
                    requests.firstWhere(
                      (r) => r.id == _selectedRequestId,
                      orElse: () => requests.first,
                    )
                  ]
                : requests))
              Builder(
                builder: (context) {
                  final sentOfferFare = _sentOffersByRideId[request.id];
                  final cachedAiFare = _viewModel.getCachedAiValuation(request.id);
                  if (cachedAiFare == null) {
                    _viewModel.getOrCalculateAiValuation(request);
                  }
                  final aiFare = cachedAiFare ?? request.offeredFare;
                  final analysis = _viewModel.analyzeFare(
                    offeredFare: request.offeredFare,
                    aiValuation: aiFare,
                  );

                  // Highlight card border & background if rider's bid is significantly low or fair
                  final cardBorderColor = analysis.isLow
                      ? Colors.amber.withValues(alpha: 0.6)
                      : AppTheme.accentCyan.withValues(alpha: 0.35);
                  final cardBgColor = analysis.isLow
                      ? Colors.amber.withValues(alpha: 0.08)
                      : AppTheme.accentCyan.withValues(alpha: 0.10);

                  return StaggeredCardReveal(
                    index: 0,
                    replayKey: ValueKey(request.id),
                    child: GlassContainer(
                      elevationLevel: SwiftElevationLevel.elevated,
                      glowColor: analysis.isLow ? Colors.amber : AppTheme.accentCyan,
                      borderRadius: 14,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: EdgeInsets.all(layout.scale(12)),
                      backgroundColor: cardBgColor,
                      borderColor: cardBorderColor,
                      blur: 10,
                      child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (sentOfferFare != null) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: AppTheme.emeraldGreen.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: AppTheme.emeraldGreen.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.check_circle_outline_rounded,
                                  size: 14,
                                  color: AppTheme.emeraldGreen,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Counter-Offer Sent: ${CurrencyFormatter.format(sentOfferFare)} • Waiting for Passenger',
                                    style: TextStyle(
                                      fontSize: layout.fontSize(11),
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.emeraldGreen,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (request.isScheduled) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppTheme.accentCyan.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'SCHEDULED${request.isIntercity ? " • INTERCITY" : ""}${request.corridorTag != null ? " (${request.corridorTag})" : ""} • ${request.emptySeats}/${request.totalSeats} seats open',
                              style: TextStyle(
                                color: AppTheme.accentCyan,
                                fontSize: layout.fontSize(11),
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                        if (request.isCargo && request.cargoDetails != null) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.amberWarning.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: AppTheme.amberWarning.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.local_shipping_rounded,
                                  size: 14,
                                  color: AppTheme.amberWarning,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'CARGO • ${request.cargoDetails!.weightKg.toStringAsFixed(1)} kg • ${request.cargoDetails!.category}${request.cargoDetails!.isFragile ? " • FRAGILE" : ""}',
                                  style: TextStyle(
                                    color: AppTheme.amberWarning,
                                    fontSize: layout.fontSize(11),
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        Row(
                          children: [
                            Builder(
                              builder: (_) {
                                final vType = VehicleTypeX.fromString(request.vehicleType);
                                return Icon(
                                  vType.icon,
                                  color: analysis.isLow ? Colors.amber : AppTheme.accentCyan,
                                  size: 16,
                                );
                              },
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Semantics(
                                liveRegion: true,
                                label:
                                    'New ${VehicleTypeX.fromString(request.vehicleType).title} request for ${CurrencyFormatter.format(request.offeredFare)}',
                                child: Text(
                                  '${VehicleTypeX.fromString(request.vehicleType).title} • ${CurrencyFormatter.format(request.offeredFare)}',
                                  style: TextStyle(
                                    color: isDark ? Colors.white : c.textPrimary,
                                    fontWeight: FontWeight.w700,
                                    fontSize: layout.fontSize(13),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            Wrap(
                              spacing: 4,
                              runSpacing: 2,
                              alignment: WrapAlignment.end,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                RideOfferCountdownBadge(
                                  ride: request,
                                  clockOffsetMs: rideProv.clockOffsetMs,
                                  isPaused:
                                      _sendingOfferRideIds.contains(request.id) ||
                                          _interactingRideId == request.id,
                                  onExpired: () {
                                    rideProv.declineIncomingRide(
                                      request.id,
                                      fallbackDemoDriverId: driver.userId,
                                      reason: 'offer_timeout',
                                    );
                                    if (mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          behavior: SnackBarBehavior.floating,
                                          content: const Text('Ride request expired'),
                                          backgroundColor: Colors.orange.shade700,
                                          duration: const Duration(seconds: 2),
                                        ),
                                      );
                                    }
                                  },
                                ),
                                if (request.riderGender?.toLowerCase() == 'female')
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFE91E63).withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: const Color(0xFFE91E63).withValues(alpha: 0.4),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.female_rounded,
                                          size: 11,
                                          color: Color(0xFFE91E63),
                                        ),
                                        const SizedBox(width: 3),
                                        Text(
                                          'Female Passenger • Verified',
                                          style: TextStyle(
                                            fontSize: layout.fontSize(9.5),
                                            fontWeight: FontWeight.w800,
                                            color: const Color(0xFFE91E63),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                InkWell(
                                  onTap: _sendingOfferRideIds.contains(request.id)
                                      ? null
                                      : () => _declineIncomingRideWithFeedback(
                                            rideProv: rideProv,
                                            driver: driver,
                                            rideId: request.id,
                                          ),
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: AppTheme.sunsetCoral.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: AppTheme.sunsetCoral.withValues(alpha: 0.4),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.close_rounded, size: 12, color: AppTheme.sunsetCoral),
                                        const SizedBox(width: 2),
                                        Text(
                                          'Skip',
                                          style: TextStyle(
                                            fontSize: layout.fontSize(10.5),
                                            fontWeight: FontWeight.w700,
                                            color: AppTheme.sunsetCoral,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: AppTheme.primaryBlue.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    VehicleTypeX.fromString(request.vehicleType).name.toUpperCase(),
                                    style: TextStyle(
                                      fontSize: layout.fontSize(9.5),
                                      fontWeight: FontWeight.w800,
                                      color: AppTheme.primaryBlue,
                                    ),
                                  ),
                                ),
                                if (VehicleTypeX.fromString(request.vehicleType) == VehicleType.car)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.people_alt_rounded, size: 10, color: AppTheme.emeraldGreen),
                                        const SizedBox(width: 3),
                                        Text(
                                          request.bookedSeats > 1
                                              ? '${request.bookedSeats}/${VehicleTypeX.fromString(request.vehicleType).seats} Seats'
                                              : '1 Seat',
                                          style: TextStyle(
                                            fontSize: layout.fontSize(9.5),
                                            fontWeight: FontWeight.w800,
                                            color: AppTheme.emeraldGreen,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          request.pickup.address.isEmpty
                              ? '${request.distanceKm.toStringAsFixed(1)} km trip'
                              : request.pickup.address,
                          style: TextStyle(
                            color: c.textMuted,
                            fontSize: layout.fontSize(11),
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 6),
                        // AI Market Valuation guidance tag
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: analysis.isLow
                                ? Colors.amber.withValues(alpha: 0.15)
                                : AppTheme.emeraldGreen.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: analysis.isLow
                                  ? Colors.amber.withValues(alpha: 0.4)
                                  : AppTheme.emeraldGreen.withValues(alpha: 0.3),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                analysis.isLow ? Icons.warning_amber_rounded : Icons.auto_awesome,
                                size: 13,
                                color: analysis.isLow ? Colors.amber.shade700 : AppTheme.emeraldGreen,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  analysis.isLow
                                      ? 'AI Est: PKR ${aiFare.toInt()} • Bid is ${((1 - request.offeredFare / aiFare) * 100).round().abs()}% low'
                                      : analysis.tagMessage,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: layout.fontSize(10.5),
                                    fontWeight: FontWeight.w700,
                                    color: analysis.isLow
                                        ? (isDark ? Colors.amber.shade300 : Colors.amber.shade900)
                                        : (isDark ? AppTheme.emeraldGreen : Colors.green.shade800),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        // Live Trip Economics Preview & Downward Competitive Bidding
                        Builder(
                          builder: (ctx) {
                            final vType = VehicleTypeX.fromString(request.vehicleType);
                            final driverCarModel = driver.vehicle.model;
                            final carEngineTier = vType == VehicleType.car
                                ? CarEngineTierX.fromCarModel(driverCarModel)
                                : null;
                            final isCar = vType == VehicleType.car;
                            final econ = TripEconomics.calculate(
                              vehicleType: vType,
                              distanceKm: request.distanceKm,
                              durationMin: request.durationMin,
                              fare: request.offeredFare,
                              bookedSeats: request.bookedSeats,
                              isAiPredicted: true,
                              carModel: driverCarModel,
                              carEngineTier: carEngineTier,
                              acEnabled: isCar,
                              platformFeeRate: driver.effectivePlatformFeeRate,
                            );
                            final costFloor = econ.costFloor;

                            final sentFare = _sentOffersByRideId[request.id];
                            final floor = math.max(50.0, costFloor);
                            final showSmartAiBid = aiFare > request.offeredFare * 1.05;
                            final showMinusTwenty = !showSmartAiBid && (request.offeredFare - 20.0) >= floor;

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: () {
                                      unawaited(rideProv.touchRideActivity(
                                          request.id,
                                          asDriver: true));
                                      TripEconomicsSheet.show(
                                        context,
                                        economics: econ,
                                        isDriverView: true,
                                        carEngineTier: carEngineTier,
                                        acEnabled: isCar,
                                      );
                                    },
                                    child: Container(
                                      margin: const EdgeInsets.only(top: 6),
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: analysis.isLow
                                            ? AppTheme.amberWarning.withValues(alpha: 0.12)
                                            : (isDark ? const Color(0xFF161F30) : const Color(0xFFF1F5F9)),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: (analysis.isLow
                                                  ? AppTheme.amberWarning
                                                  : AppTheme.emeraldGreen)
                                              .withValues(alpha: 0.3),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.account_balance_wallet_rounded,
                                            size: 13,
                                            color: analysis.isLow ? AppTheme.amberWarning : AppTheme.emeraldGreen,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              'Net PKR ${econ.driverNetProfit.round()} • Fuel PKR ${econ.fuelCost.round()} • AI PKR ${aiFare.round()} ›',
                                              style: TextStyle(
                                                fontSize: layout.fontSize(11),
                                                color: analysis.isLow
                                                    ? AppTheme.amberWarning
                                                    : AppTheme.emeraldGreen,
                                                fontWeight: FontWeight.w700,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                _buildPickupCuePill(request.pickupNote, layout),
                                const SizedBox(height: 8),
                                if (sentFare != null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: AppTheme.accentCyan.withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: AppTheme.accentCyan.withValues(alpha: 0.35),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            'Sent PKR ${sentFare.round()} • Waiting',
                                            style: TextStyle(
                                              fontSize: layout.fontSize(12),
                                              fontWeight: FontWeight.w800,
                                              color: isDark ? AppTheme.accentCyan : AppTheme.primaryNavy,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        SizedBox(
                                          height: layout.touchTarget(40),
                                          child: OutlinedButton(
                                            style: OutlinedButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(horizontal: 10),
                                              minimumSize: Size.zero,
                                            ),
                                            onPressed: _viewModel.isBiddingBusy
                                                ? null
                                                : () => _showDriverCustomFareSheet(
                                                      context: context,
                                                      rideProv: rideProv,
                                                      driver: driver,
                                                      driverName: authProv.currentUser.fullName,
                                                      rideId: request.id,
                                                      initialFare: sentFare,
                                                      passengerFare: request.offeredFare,
                                                      costFloor: costFloor,
                                                    ),
                                            child: const Text('Edit', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        SizedBox(
                                          height: layout.touchTarget(40),
                                          child: ElevatedButton(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: AppTheme.emeraldGreen,
                                              foregroundColor: Colors.white,
                                              padding: const EdgeInsets.symmetric(horizontal: 10),
                                              minimumSize: Size.zero,
                                            ),
                                            onPressed: (_viewModel.isBiddingBusy ||
                                                    _sendingOfferRideIds.contains(request.id))
                                                ? null
                                                : () => _acceptRideAtomicallyWithFeedback(
                                                      rideProv: rideProv,
                                                      driver: driver,
                                                      driverName: authProv.currentUser.fullName,
                                                      rideId: request.id,
                                                      fare: request.offeredFare,
                                                    ),
                                            child: Text(
                                              _sendingOfferRideIds.contains(request.id)
                                                  ? 'Matching…'
                                                  : 'Accept PKR ${request.offeredFare.round()}',
                                              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  Row(
                                    children: [
                                      Expanded(
                                        flex: 3,
                                        child: SizedBox(
                                          height: layout.touchTarget(52),
                                          child: ElevatedButton(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: AppTheme.emeraldGreen,
                                              foregroundColor: Colors.white,
                                              padding: const EdgeInsets.symmetric(horizontal: 8),
                                            ),
                                            onPressed: (_viewModel.isBiddingBusy ||
                                                    _sendingOfferRideIds.contains(request.id))
                                                ? null
                                                : () => _acceptRideAtomicallyWithFeedback(
                                                      rideProv: rideProv,
                                                      driver: driver,
                                                      driverName: authProv.currentUser.fullName,
                                                      rideId: request.id,
                                                      fare: request.offeredFare,
                                                    ),
                                            child: Text(
                                              _sendingOfferRideIds.contains(request.id)
                                                  ? 'Matching…'
                                                  : 'Accept PKR ${request.offeredFare.round()}',
                                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (showSmartAiBid || showMinusTwenty) ...[
                                        const SizedBox(width: 6),
                                        Expanded(
                                          flex: 2,
                                          child: SizedBox(
                                            height: layout.touchTarget(52),
                                            child: OutlinedButton(
                                              style: OutlinedButton.styleFrom(
                                                foregroundColor: showSmartAiBid
                                                    ? AppTheme.amberWarning
                                                    : AppTheme.accentCyan,
                                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                                minimumSize: Size.zero,
                                              ),
                                              onPressed: _viewModel.isBiddingBusy
                                                  ? null
                                                  : () => _submitBidWithFeedback(
                                                        rideProv: rideProv,
                                                        driver: driver,
                                                        driverName: authProv.currentUser.fullName,
                                                        rideId: request.id,
                                                        fare: showSmartAiBid
                                                            ? math.max(floor, aiFare.roundToDouble())
                                                            : (request.offeredFare - 20.0).clamp(floor, 50000.0),
                                                      ),
                                              child: Text(
                                                showSmartAiBid
                                                    ? 'Bid PKR ${aiFare.round()}'
                                                    : '-Rs 20',
                                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(width: 6),
                                      Expanded(
                                        flex: 2,
                                        child: SizedBox(
                                          height: layout.touchTarget(52),
                                          child: OutlinedButton(
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: AppTheme.accentCyan,
                                              padding: const EdgeInsets.symmetric(horizontal: 6),
                                              minimumSize: Size.zero,
                                            ),
                                            onPressed: _viewModel.isBiddingBusy
                                                ? null
                                                : () => _showDriverCustomFareSheet(
                                                      context: context,
                                                      rideProv: rideProv,
                                                      driver: driver,
                                                      driverName: authProv.currentUser.fullName,
                                                      rideId: request.id,
                                                      initialFare: aiFare > 0 ? aiFare : request.offeredFare,
                                                      passengerFare: request.offeredFare,
                                                      costFloor: costFloor,
                                                    ),
                                            child: const Text(
                                              'Custom',
                                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                    ),
                  );
                },
              ),
          ],
        ],
      ],
    );
  }

  Widget _buildActiveDriverRideCard(
    ResponsiveLayoutHelper layout,
    RideModel ride,
    RideProvider rideProv,
    DriverProvider driverProv,
    AuthProvider authProv,
  ) {
    final c = AppColors.of(layout.context);
    final isDark = Theme.of(layout.context).brightness == Brightness.dark;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragEnd: (details) {
            if ((details.primaryVelocity ?? 0) > 180) {
              _toggleBottomSheetMinimized();
            }
          },
          child: Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            child: Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: isDark ? Colors.white24 : Colors.black26,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),

        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: AppTheme.accentCyan.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Semantics(
                      liveRegion: true,
                      label:
                          'Trip status: ${ride.status == RideStatus.requested ? 'Incoming Request' : ride.status.displayName}',
                      child: Text(
                        ride.status == RideStatus.requested
                            ? 'Incoming Request'
                            : ride.status.displayName,
                        style: TextStyle(
                          color: AppTheme.accentCyan,
                          fontWeight: FontWeight.w700,
                          fontSize: layout.fontSize(11.5),
                        ),
                      ),
                    ),
                  ),
                  if (ride.status == RideStatus.requested)
                    RideOfferCountdownBadge(
                      ride: ride,
                      clockOffsetMs: rideProv.clockOffsetMs,
                      isPaused: _sendingOfferRideIds.contains(ride.id) ||
                          _interactingRideId == ride.id,
                      onExpired: () {
                        rideProv.declineIncomingRide(
                          ride.id,
                          fallbackDemoDriverId: driverProv.driverProfile.userId,
                          reason: 'offer_timeout',
                        );
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              behavior: SnackBarBehavior.floating,
                              content: const Text('Ride request expired'),
                              backgroundColor: Colors.orange.shade700,
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                      },
                    ),
                  if (VehicleTypeX.fromString(ride.vehicleType) == VehicleType.car ||
                      VehicleTypeX.fromString(ride.vehicleType) == VehicleType.sevenSeater) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
                      decoration: BoxDecoration(
                        color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.people_alt_rounded, size: 11, color: AppTheme.emeraldGreen),
                          const SizedBox(width: 4),
                          Text(
                            ride.bookedSeats > 1
                                ? '${ride.bookedSeats}/${VehicleTypeX.fromString(ride.vehicleType).seats} Seats'
                                : '1 Seat',
                            style: TextStyle(
                              color: AppTheme.emeraldGreen,
                              fontWeight: FontWeight.w700,
                              fontSize: layout.fontSize(10.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (ride.emptySeats > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
                        decoration: BoxDecoration(
                          color: AppTheme.accentCyan.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.airline_seat_recline_extra_rounded, size: 11, color: AppTheme.accentCyan),
                            const SizedBox(width: 4),
                            Text(
                              '${ride.emptySeats} Empty',
                              style: TextStyle(
                                color: AppTheme.accentCyan,
                                fontWeight: FontWeight.w700,
                                fontSize: layout.fontSize(10.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  'Fare: ${CurrencyFormatter.format(ride.acceptedFare ?? ride.offeredFare)}',
                  style: TextStyle(
                    color: AppTheme.emeraldGreen,
                    fontWeight: FontWeight.w800,
                    fontSize: layout.fontSize(14),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _openDirectionsForRide(ride),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.accentCyan.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: AppTheme.accentCyan.withValues(alpha: 0.4),
                          ),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.turn_right_rounded, size: 13, color: AppTheme.accentCyan),
                            SizedBox(width: 3),
                            Text(
                              'Directions',
                              style: TextStyle(
                                color: AppTheme.accentCyan,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: _toggleBottomSheetMinimized,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Hide',
                              style: TextStyle(
                                color: isDark ? Colors.white70 : c.textSecondary,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 14,
                              color: isDark ? Colors.white70 : c.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        SizedBox(height: layout.scale(10)),

        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: AppTheme.emeraldGreen,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Container(
                    width: 1.5,
                    height: 16,
                    color: isDark ? Colors.white24 : Colors.black26,
                  ),
                  const Icon(
                    Icons.location_on_rounded,
                    size: 13,
                    color: AppTheme.sunsetCoral,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ride.pickup.address,
                    style: TextStyle(
                      color: isDark ? const Color(0xFFF8FAFC) : c.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: layout.fontSize(12.5),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    ride.dropoff.address,
                    style: TextStyle(
                      color: isDark ? const Color(0xFFCBD5E1) : c.textSecondary,
                      fontSize: layout.fontSize(12),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (ride.waypoints.isNotEmpty) ...[
          _buildMultiStopWaypointsSection(layout, ride, rideProv, authProv, driverProv, isDark, c),
        ],
        if (ride.status != RideStatus.requested)
          _buildActiveRouteTimeline(layout, ride, isDark, c),
        // Active Trip Economics (Fuel, Maintenance, Profit)
        Builder(
          builder: (ctx) {
            final vType = VehicleTypeX.fromString(ride.vehicleType);
            final driverCarModel = driverProv.driver.vehicle.model;
            final carEngineTier = vType == VehicleType.car
                ? CarEngineTierX.fromCarModel(driverCarModel)
                : null;
            final isCar = vType == VehicleType.car;
            final econ = TripEconomics.calculate(
              vehicleType: vType,
              distanceKm: ride.distanceKm,
              durationMin: ride.durationMin,
              fare: ride.acceptedFare ?? ride.offeredFare,
              bookedSeats: ride.bookedSeats,
              isAiPredicted: true,
              carModel: driverCarModel,
              carEngineTier: carEngineTier,
              acEnabled: isCar,
              platformFeeRate: driverProv.effectivePlatformFeeRate,
            );
            return Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => (ride.isShared || ride.isPooled)
                    ? SharedTripEconomicsSheet.show(
                        context,
                        ride: ride,
                        isDriverView: true,
                        fuelPricePerL: econ.fuelPricePerL,
                        platformFeeRate: driverProv.effectivePlatformFeeRate,
                      )
                    : TripEconomicsSheet.show(
                        context,
                        economics: econ,
                        isDriverView: true,
                        carEngineTier: carEngineTier,
                        acEnabled: isCar,
                      ),
                child: Container(
                  margin: EdgeInsets.only(top: layout.scale(8)),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF161F30) : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.local_gas_station_rounded, size: 15, color: Colors.orange),
                      const SizedBox(width: 4),
                      Text(
                        'Fuel: ${CurrencyFormatter.format(econ.fuelCost)}',
                        style: TextStyle(
                          fontSize: layout.fontSize(11),
                          color: c.textMuted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Icon(Icons.account_balance_wallet_rounded, size: 15, color: AppTheme.emeraldGreen),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'Take-Home: ${CurrencyFormatter.format(econ.driverNetProfit)}',
                          style: TextStyle(
                            fontSize: layout.fontSize(11),
                            color: AppTheme.emeraldGreen,
                            fontWeight: FontWeight.w800,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppTheme.accentCyan.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'Economics >',
                          style: TextStyle(
                            fontSize: layout.fontSize(10),
                            color: AppTheme.accentCyan,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        // En-Route Co-Riders (Carpool Corridor with Empty Seats - Cars Only)
        if (VehicleTypeX.fromString(ride.vehicleType) == VehicleType.car && ride.emptySeats > 0)
          Builder(
            builder: (ctx) {
              final cachedPlan = _viewModel.getCachedRoutePlan(ride.id);
              final points = cachedPlan?.routes.firstOrNull?.polylinePoints ?? const <LatLng>[];
              final enRouteMatches = RouteCorridorService.findEnRouteMatches(
                activeRide: ride,
                activeRoutePoints: points,
                candidateRides: rideProv.availableRides,
              );

              return Container(
                margin: EdgeInsets.only(top: layout.scale(8)),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF132035) : const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppTheme.accentCyan.withValues(alpha: 0.4),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.alt_route_rounded,
                          size: 16,
                          color: AppTheme.accentCyan,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Co-Riders Along Your Route',
                          style: TextStyle(
                            fontSize: layout.fontSize(11.5),
                            fontWeight: FontWeight.w700,
                            color: AppTheme.accentCyan,
                          ),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '${ride.emptySeats} Seats Available',
                            style: TextStyle(
                              fontSize: layout.fontSize(10),
                              fontWeight: FontWeight.w700,
                              color: AppTheme.emeraldGreen,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      enRouteMatches.isNotEmpty
                          ? '${enRouteMatches.length} passenger${enRouteMatches.length > 1 ? 's' : ''} along your route! Pick them up with virtually zero extra petrol.'
                          : 'Carrying empty seats? The cockpit will instantly notify you when passengers request a ride along your active path.',
                      style: TextStyle(
                        fontSize: layout.fontSize(10),
                        color: c.textMuted,
                      ),
                    ),
                    if (enRouteMatches.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ...enRouteMatches.map((match) {
                        return Container(
                          margin: const EdgeInsets.only(bottom: 6),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: c.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: c.border.withValues(alpha: 0.6),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'Pickup: ${match.ride.pickup.address}',
                                      style: TextStyle(
                                        fontSize: layout.fontSize(11),
                                        fontWeight: FontWeight.w600,
                                        color: isDark ? Colors.white : c.textPrimary,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  Text(
                                    CurrencyFormatter.format(match.ride.offeredFare),
                                    style: TextStyle(
                                      fontSize: layout.fontSize(12),
                                      fontWeight: FontWeight.w800,
                                      color: AppTheme.emeraldGreen,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Dropoff: ${match.ride.dropoff.address}',
                                style: TextStyle(
                                  fontSize: layout.fontSize(10),
                                  color: c.textMuted,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                    decoration: BoxDecoration(
                                      color: Colors.orange.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      '+${match.detourKm.toStringAsFixed(1)} km detour (~PKR ${match.extraPetrolCost.toInt()} fuel)',
                                      style: TextStyle(
                                        fontSize: layout.fontSize(9.5),
                                        color: Colors.orange.shade700,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                    decoration: BoxDecoration(
                                      color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      '+PKR ${match.netProfitBoost.toInt()} Net',
                                      style: TextStyle(
                                        fontSize: layout.fontSize(9.5),
                                        color: AppTheme.emeraldGreen,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  const Spacer(),
                                  SizedBox(
                                    height: 28,
                                    child: ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppTheme.emeraldGreen,
                                        padding: const EdgeInsets.symmetric(horizontal: 8),
                                      ),
                                      onPressed: () {
                                        _viewModel.submitCounterOffer(
                                          rideProv: rideProv,
                                          driver: driverProv.driverProfile,
                                          driverName: authProv.currentUser.fullName,
                                          rideId: match.ride.id,
                                          fare: match.ride.offeredFare,
                                        );
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(
                                            content: Text('Sent offer to co-rider at PKR ${match.ride.offeredFare.toInt()}.'),
                                            backgroundColor: AppTheme.emeraldGreen,
                                          ),
                                        );
                                      },
                                      child: Text(
                                        'Pick Up Along Way',
                                        style: TextStyle(
                                          fontSize: layout.fontSize(10),
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              );
            },
          ),
        SizedBox(height: layout.scale(8)),

        if (ride.status == RideStatus.requested) ...[
          Builder(
            builder: (context) {
              final cachedAiFare = _viewModel.getCachedAiValuation(ride.id);
              if (cachedAiFare == null) {
                _viewModel.getOrCalculateAiValuation(ride);
              }
              final aiFare = cachedAiFare ?? ride.offeredFare;
              final analysis = _viewModel.analyzeFare(
                offeredFare: ride.offeredFare,
                aiValuation: aiFare,
              );

              final vType = VehicleTypeX.fromString(ride.vehicleType);
              final driverCarModel = driverProv.driverProfile.vehicle.model;
              final carEngineTier = vType == VehicleType.car
                  ? CarEngineTierX.fromCarModel(driverCarModel)
                  : null;
              final isCar = vType == VehicleType.car;
              final econ = TripEconomics.calculate(
                vehicleType: vType,
                distanceKm: ride.distanceKm,
                durationMin: ride.durationMin,
                fare: ride.offeredFare,
                bookedSeats: ride.bookedSeats,
                isAiPredicted: true,
                carModel: driverCarModel,
                carEngineTier: carEngineTier,
                acEnabled: isCar,
                platformFeeRate: driverProv.effectivePlatformFeeRate,
              );
              final costFloor = econ.costFloor;

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: analysis.isLow
                          ? Colors.amber.withValues(alpha: 0.15)
                          : AppTheme.emeraldGreen.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: analysis.isLow
                            ? Colors.amber.withValues(alpha: 0.4)
                            : AppTheme.emeraldGreen.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          analysis.isLow ? Icons.warning_amber_rounded : Icons.auto_awesome,
                          size: 13,
                          color: analysis.isLow ? Colors.amber.shade700 : AppTheme.emeraldGreen,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            analysis.isLow
                                ? 'AI Est: PKR ${aiFare.toInt()} • Bid is ${((1 - ride.offeredFare / aiFare) * 100).round().abs()}% low'
                                : analysis.tagMessage,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: layout.fontSize(10.5),
                              fontWeight: FontWeight.w700,
                              color: analysis.isLow
                                  ? (isDark ? Colors.amber.shade300 : Colors.amber.shade900)
                                  : (isDark ? AppTheme.emeraldGreen : Colors.green.shade800),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _buildPickupCuePill(ride.pickupNote, layout),
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppTheme.accentCyan.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.bolt_rounded, size: 13, color: AppTheme.accentCyan),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            'Bid at or below PKR ${ride.offeredFare.toInt()} to win instantly',
                            style: TextStyle(
                              fontSize: layout.fontSize(10.5),
                              fontWeight: FontWeight.w700,
                              color: isDark ? AppTheme.accentCyan : AppTheme.primaryNavy,
                            ),
                          ),
                        ),
                        Text(
                          'Est. Profit: PKR ${econ.driverNetProfit.toInt()}',
                          style: TextStyle(
                            fontSize: layout.fontSize(10),
                            fontWeight: FontWeight.w700,
                            color: AppTheme.emeraldGreen,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      // Accept / Match passenger fare to win instantly
                      Expanded(
                        flex: 3,
                        child: SizedBox(
                          height: layout.touchTarget(52),
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.emeraldGreen,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                            ),
                            onPressed: (_viewModel.isBiddingBusy ||
                                    _sendingOfferRideIds.contains(ride.id))
                                ? null
                                : () => _acceptRideAtomicallyWithFeedback(
                                      rideProv: rideProv,
                                      driver: driverProv.driverProfile,
                                      driverName: authProv.currentUser.fullName,
                                      rideId: ride.id,
                                      fare: ride.offeredFare,
                                    ),
                            child: Text(
                              _sendingOfferRideIds.contains(ride.id)
                                  ? 'Accepting...'
                                  : 'Accept PKR ${ride.offeredFare.toInt()}',
                              style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      // Competitive downward counter -Rs 20
                      SizedBox(
                        height: layout.touchTarget(48),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.accentCyan,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                          ),
                          onPressed: (_viewModel.isBiddingBusy ||
                                  (ride.offeredFare - 20.0) < math.max(50.0, costFloor))
                              ? null
                              : () => _submitBidWithFeedback(
                                    rideProv: rideProv,
                                    driver: driverProv.driverProfile,
                                    driverName: authProv.currentUser.fullName,
                                    rideId: ride.id,
                                    fare: (ride.offeredFare - 20.0).clamp(
                                      math.max(50.0, costFloor),
                                      50000.0,
                                    ),
                                  ),
                          child: const Text(
                            '-Rs 20',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      // Match AI Market Value or +Rs 100
                      SizedBox(
                        height: layout.touchTarget(48),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.orange.shade400,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                          ),
                          onPressed: _viewModel.isBiddingBusy
                              ? null
                              : () => _submitBidWithFeedback(
                                    rideProv: rideProv,
                                    driver: driverProv.driverProfile,
                                    driverName: authProv.currentUser.fullName,
                                    rideId: ride.id,
                                    fare: analysis.isLow
                                        ? math.max(
                                            math.max(50.0, costFloor),
                                            aiFare.roundToDouble(),
                                          )
                                        : ride.offeredFare + 100.0,
                                  ),
                          child: Text(
                            analysis.isLow ? 'Match AI' : '+Rs 100',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      // Custom Bid with clear Counter label
                      SizedBox(
                        height: layout.touchTarget(48),
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.accentCyan,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                          ),
                          onPressed: _viewModel.isBiddingBusy
                              ? null
                              : () => _showDriverCustomFareSheet(
                                    context: context,
                                    rideProv: rideProv,
                                    driver: driverProv.driverProfile,
                                    driverName: authProv.currentUser.fullName,
                                    rideId: ride.id,
                                    initialFare: aiFare > 0 ? aiFare : ride.offeredFare,
                                    costFloor: costFloor,
                                  ),
                          icon: const Icon(Icons.tune_rounded, size: 15),
                          label: const Text(
                            'Counter',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    height: layout.touchTarget(40),
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.sunsetCoral,
                        side: BorderSide(
                          color: AppTheme.sunsetCoral.withValues(alpha: 0.45),
                        ),
                      ),
                      onPressed: _sendingOfferRideIds.contains(ride.id)
                          ? null
                          : () => _declineIncomingRideWithFeedback(
                                rideProv: rideProv,
                                driver: driverProv.driverProfile,
                                rideId: ride.id,
                              ),
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text(
                        'Decline / Cancel',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ] else if (ride.status == RideStatus.accepted) ...[
          if (ride.riderId.isNotEmpty)
            CounterpartyPresenceBanner(
              counterpartyUid: ride.riderId,
              counterpartyLabel: 'Passenger',
              onCallPressed: _riderPhone == null
                  ? null
                  : () => _viewModel.callRider(_riderPhone!),
              onCancelPressed: () => _showCancelActiveRideSheet(
                rideProv: rideProv,
                driver: driverProv.driverProfile,
                rideId: ride.id,
              ),
            ),
          _buildPickupCuePill(ride.pickupNote, layout),
          () {
            final locProv = CustomChangeNotifierProvider.maybeOf<LocationProvider>(context);
            final nearPickup = locProv != null &&
                (locProv.latitude != 0.0 || locProv.longitude != 0.0) &&
                isWithinArrivalRadius(
                  LatLng(locProv.latitude, locProv.longitude),
                  LatLng(ride.pickup.latitude, ride.pickup.longitude),
                );
            return Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: layout.touchTarget(48),
                  child: ElevatedButton.icon(
                    style: nearPickup
                        ? ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.emeraldGreen,
                            foregroundColor: Colors.white,
                          )
                        : null,
                    icon: Icon(
                      Icons.near_me,
                      color: nearPickup ? Colors.white : AppTheme.primaryNavy,
                    ),
                    label: Text(nearPickup ? 'Arrived at Pickup ✓' : 'Arrived at Pickup'),
                    onPressed: () => _viewModel.signalArrival(rideProv),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: layout.touchTarget(48),
                width: layout.touchTarget(48),
                child: IconButton(
                  style: IconButton.styleFrom(
                    backgroundColor: AppTheme.accentCyan.withValues(
                      alpha: 0.15,
                    ),
                    foregroundColor: AppTheme.accentCyan,
                  ),
                  icon: const Icon(Icons.phone),
                  tooltip: _riderPhone == null
                      ? 'Rider phone unavailable'
                      : 'Call Rider',
                  onPressed: _riderPhone == null
                      ? null
                      : () => _viewModel.callRider(_riderPhone!),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: layout.touchTarget(48),
                width: layout.touchTarget(48),
                child: StreamBuilder<int>(
                  stream: RideChatService().streamUnreadCount(
                    rideId: ride.id,
                    currentUserId: authProv.currentUser.id,
                  ),
                  builder: (context, snap) {
                    final unread = snap.data ?? 0;
                    return Badge(
                      isLabelVisible: unread > 0,
                      label: Text('$unread', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                      backgroundColor: AppTheme.sunsetCoral,
                      child: IconButton(
                        style: IconButton.styleFrom(
                          backgroundColor: AppTheme.primaryBlue.withValues(
                            alpha: 0.15,
                          ),
                          foregroundColor: AppTheme.primaryBlue,
                        ),
                        icon: const Icon(Icons.chat_bubble_rounded),
                        tooltip: 'Chat with Rider',
                        onPressed: () {
                          RideChatSheet.show(
                            context,
                            rideId: ride.id,
                            currentUserId: authProv.currentUser.id,
                            currentUserRole: 'driver',
                            otherUserName: 'Rider',
                            otherUserId: ride.riderId,
                          );
                        },
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: layout.touchTarget(48),
                width: layout.touchTarget(48),
                child: IconButton(
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.white12,
                    foregroundColor: Colors.white,
                  ),
                  icon: const Icon(Icons.navigation),
                  tooltip: 'Navigate with Google/Apple Maps',
                  onPressed: () => _viewModel.navigateExternally(
                    ride.pickup.latitude,
                    ride.pickup.longitude,
                  ),
                ),
              ),
            ],
          );
          }(),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: layout.touchTarget(42),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.sunsetCoral,
                side: BorderSide(
                  color: AppTheme.sunsetCoral.withValues(alpha: 0.45),
                ),
              ),
              onPressed: () => _showCancelActiveRideSheet(
                rideProv: rideProv,
                driver: driverProv.driverProfile,
                rideId: ride.id,
              ),
              icon: const Icon(Icons.cancel_outlined, size: 16),
              label: const Text(
                'Cancel Ride',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ] else if (ride.status == RideStatus.driverArrived) ...[
          _buildPickupCuePill(ride.pickupNote, layout),
          GlassContainer(
            isDark: true,
            borderRadius: 16,
            blur: 16,
            padding: const EdgeInsets.all(12),
            shadows: AppTheme.glowShadow(
              AppTheme.accentCyan,
              opacity: 0.15,
              blur: 12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.pin, color: AppTheme.accentCyan, size: 16),
                    const SizedBox(width: 6),
                    Text(
                      'Ask Rider for 4-Digit Verification PIN:',
                      style: TextStyle(
                        color: isDark ? Colors.white : c.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: layout.fontSize(12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: layout.touchTarget(48),
                        child: TextField(
                          controller: _viewModel.pinController,
                          keyboardType: TextInputType.number,
                          maxLength: 4,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: isDark ? Colors.white : c.textPrimary,
                            fontSize: layout.fontSize(18),
                            letterSpacing: 8,
                            fontWeight: FontWeight.bold,
                          ),
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: 'PIN',
                            hintStyle: TextStyle(
                              color: isDark ? Colors.white30 : c.textMuted.withValues(alpha: 0.5),
                              letterSpacing: 4,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      height: layout.touchTarget(48),
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppTheme.emeraldGreen,
                        ),
                        onPressed: () async {
                          final success = await _viewModel
                              .verifyPinAndStartTrip(rideProv);
                          if (!success && mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  _viewModel.pinErrorMessage ??
                                      'Invalid verification PIN.',
                                ),
                                backgroundColor: AppTheme.sunsetCoral,
                              ),
                            );
                          }
                        },
                        child: const Text('Start Trip'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: layout.touchTarget(42),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.sunsetCoral,
                side: BorderSide(
                  color: AppTheme.sunsetCoral.withValues(alpha: 0.45),
                ),
              ),
              onPressed: () => _showCancelActiveRideSheet(
                rideProv: rideProv,
                driver: driverProv.driverProfile,
                rideId: ride.id,
              ),
              icon: const Icon(Icons.cancel_outlined, size: 16),
              label: const Text(
                'Cancel Ride',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ] else if (ride.status == RideStatus.inProgress &&
            ride.activeStop != null) ...[
          () {
            final stop = ride.activeStop!;
            final isLastStop = stop.stopIndex + 1 >= ride.stops.length;
            final nextTargetLabel = isLastStop
                ? 'Continue to Final Drop-off'
                : 'Continue to Stop ${stop.stopIndex + 2}';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: EdgeInsets.all(layout.scale(10)),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: AppTheme.amberWarning.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppTheme.amberWarning.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Stop ${stop.stopIndex + 1} of ${ride.stops.length} • ${stop.isArrived ? 'Waiting at Stop' : 'En Route'}',
                        style: TextStyle(
                          fontSize: layout.fontSize(12),
                          fontWeight: FontWeight.w800,
                          color: AppTheme.amberWarning,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        stop.location.address,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: layout.fontSize(13),
                          fontWeight: FontWeight.w600,
                          color: AppColors.of(context).textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: layout.touchTarget(48),
                  child: ElevatedButton.icon(
                    key: Key(stop.isArrived ? 'complete_stop_btn' : 'arrived_stop_btn'),
                    icon: Icon(
                      stop.isArrived
                          ? Icons.arrow_forward_rounded
                          : Icons.pin_drop_rounded,
                      color: AppTheme.primaryNavy,
                    ),
                    label: Text(
                      stop.isArrived
                          ? nextTargetLabel
                          : 'Arrived at Stop ${stop.stopIndex + 1}',
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.amberWarning,
                      foregroundColor: AppTheme.primaryNavy,
                    ),
                    onPressed: () async {
                      if (!stop.isArrived) {
                        await rideProv.arriveAtStop(ride.id, stop.stopIndex);
                      } else {
                        await rideProv.completeStop(ride.id, stop.stopIndex);
                      }
                    },
                  ),
                ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: () => rideProv.completeStop(
                    ride.id,
                    stop.stopIndex,
                    skipped: true,
                  ),
                  child: const Text('Skip Stop'),
                ),
              ],
            );
          }(),
        ] else if (ride.status == RideStatus.inProgress) ...[
          if (ride.isCargo && ride.cargoDetails != null) ...[
            Builder(
              builder: (context) {
                final isBatchMode =
                    ride.cargoDetails!.speedMode == DeliverySpeedMode.routeSaverBatch;
                if (isBatchMode &&
                    (_activeCargoBatch == null ||
                        !_activeCargoBatch!.orders.any((o) => o.id == ride.id))) {
                  final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
                  _activeCargoBatch = DriverActiveCargoBatch(
                    orders: [ride],
                    waypoints: DriverActiveCargoBatch.buildOrderedWaypoints(
                      [ride],
                      startLat: locProv.latitude,
                      startLng: locProv.longitude,
                    ),
                  );
                }

                final batch = _activeCargoBatch;
                final nextWp = batch?.nextPendingWaypoint;
                final totalWp = batch?.waypoints.length ?? 0;
                final completedWp =
                    batch?.waypoints.where((w) => w.completed).length ?? 0;
                final stepIndex =
                    nextWp != null ? (completedWp + 1).clamp(1, totalWp) : totalWp;

                final slotsRemaining = batch != null
                    ? (DriverActiveCargoBatch.maxConcurrentOrders - batch.orders.length)
                    : 0;
                final coRouteCandidates = (isBatchMode && slotsRemaining > 0)
                    ? rideProv.availableRides
                        .where((cand) =>
                            cand.id != ride.id &&
                            RideProvider.isOrderBatchMatchEligible(
                              cand,
                              activeOrder: ride,
                              driver: driverProv.driverProfile,
                            ))
                        .toList()
                    : const <RideModel>[];

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      key: const Key('driver_cargo_manifest_bar'),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.amberWarning.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppTheme.amberWarning.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.inventory_2_rounded,
                                color: AppTheme.amberWarning,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  nextWp != null
                                      ? 'Step $stepIndex of $totalWp • ${nextWp.type == CargoWaypointType.pickup ? "PICKUP" : "DROPOFF"} • ${nextWp.address}'
                                      : '${ride.cargoDetails!.title} (${ride.cargoDetails!.weightKg.toStringAsFixed(1)} kg) • To: ${ride.cargoDetails!.recipientName}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: c.textPrimary,
                                    fontSize: layout.fontSize(12),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (nextWp != null && batch != null) ...[
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                key: const Key('verify_cargo_waypoint_btn'),
                                icon: const Icon(Icons.pin_outlined, size: 16),
                                label: Text(
                                  nextWp.type == CargoWaypointType.pickup
                                      ? 'Verify Pickup PIN & Next'
                                      : 'Verify Delivery OTP & Next',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppTheme.amberWarning,
                                  side: const BorderSide(color: AppTheme.amberWarning),
                                ),
                                onPressed: () => _showCargoWaypointPinDialog(
                                  context,
                                  batch: batch,
                                  waypoint: nextWp,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    for (final cand in coRouteCandidates.take(1))
                      Builder(
                        builder: (context) {
                          final econ = PricingMLService.calculateBatchIncrementalEconomics(
                            firstOrderFarePkr: ride.fare,
                            secondOrderFarePkr: cand.offeredFare,
                            baseRouteDistanceKm: ride.distanceKm,
                            detourDistanceKm: 1.5,
                            vehicleType: VehicleTypeX.fromString(ride.vehicleType),
                          );
                          final netGain = (econ.combinedNetProfitPkr - ride.fare)
                              .clamp(0.0, 99999.0)
                              .toStringAsFixed(0);
                          return Container(
                            key: const Key('co_route_batch_offer_card'),
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: AppTheme.emeraldGreen.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'ADD TO ROUTE (+PKR $netGain net)',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: AppTheme.emeraldGreen,
                                          fontSize: layout.fontSize(11.5),
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        '${cand.cargoDetails?.weightKg.toStringAsFixed(1)} kg • ${cand.pickup.address} → ${cand.dropoff.address}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: c.textSecondary,
                                          fontSize: layout.fontSize(11),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ElevatedButton(
                                  onPressed: () {
                                    final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
                                    final orders = [...?batch?.orders, cand];
                                    setState(() {
                                      _activeCargoBatch = DriverActiveCargoBatch(
                                        orders: orders,
                                        waypoints: DriverActiveCargoBatch.buildOrderedWaypoints(
                                          orders,
                                          startLat: locProv.latitude,
                                          startLng: locProv.longitude,
                                        ),
                                      );
                                    });
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppTheme.emeraldGreen,
                                    foregroundColor: Colors.black,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  child: const Text('Add'),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                  ],
                );
              },
            ),
          ],
          SizedBox(
            height: layout.touchTarget(48),
            child: ElevatedButton.icon(
              icon: const Icon(Icons.flag, color: AppTheme.primaryNavy),
              label: Text(
                ride.isCargo
                    ? 'Verify Delivery OTP & Complete'
                    : 'Complete Trip & Settle Fare',
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.emeraldGreen,
              ),
              onPressed: () async {
                final fare = ride.fare;
                final vType = VehicleTypeX.fromString(ride.vehicleType);
                final driverCarModel = driverProv.driver.vehicle.model;
                final carEngineTier = vType == VehicleType.car
                    ? CarEngineTierX.fromCarModel(driverCarModel)
                    : null;
                final tripEconomics = TripEconomics.calculate(
                  distanceKm: ride.distanceKm,
                  durationMin: ride.durationMin,
                  fare: fare,
                  vehicleType: vType,
                  carModel: driverCarModel,
                  carEngineTier: carEngineTier,
                  acEnabled: vType == VehicleType.car,
                  platformFeeRate: driverProv.effectivePlatformFeeRate,
                );

                final changeResult = await ExactChangeDialog.show(
                  context,
                  fare: fare,
                  tripEconomics: tripEconomics,
                  onConfirm: (res) async {
                    await _viewModel.completeActiveTrip(
                      rideProv: rideProv,
                      driverProv: driverProv,
                      authProv: authProv,
                    );
                    await _viewModel.confirmCashPayment(
                      rideProv: rideProv,
                      rideId: ride.id,
                    );
                  },
                );

                if (!mounted || changeResult == null) return;
                AdService.instance.showPostRideInterstitial();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      changeResult.isTipped
                          ? 'Trip completed! PKR ${changeResult.cashReceived.toInt()} committed to Khata (includes tip).'
                          : 'Trip completed! PKR ${fare.toInt()} committed to Khata.',
                    ),
                    backgroundColor: AppTheme.emeraldGreen,
                  ),
                );
              },
            ),
          ),
        ] else if (ride.status == RideStatus.completed &&
            ride.paymentStatus != 'paid') ...[
          Container(
            padding: EdgeInsets.all(layout.scale(12)),
            decoration: BoxDecoration(
              color: AppTheme.amberWarning.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppTheme.amberWarning.withValues(alpha: 0.4),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.payments_outlined,
                      color: AppTheme.amberWarning,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Collect ${CurrencyFormatter.format(ride.acceptedFare ?? ride.offeredFare)} in cash',
                        style: TextStyle(
                          color: isDark ? Colors.white : c.textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: layout.fontSize(13),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  height: layout.touchTarget(48),
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.emeraldGreen,
                    ),
                    onPressed: _viewModel.isConfirmingCash
                        ? null
                        : () async {
                            final fare = ride.fare;
                            final vType = VehicleTypeX.fromString(ride.vehicleType);
                            final driverCarModel = driverProv.driver.vehicle.model;
                            final carEngineTier = vType == VehicleType.car
                                ? CarEngineTierX.fromCarModel(driverCarModel)
                                : null;
                            final tripEconomics = TripEconomics.calculate(
                              distanceKm: ride.distanceKm,
                              durationMin: ride.durationMin,
                              fare: fare,
                              vehicleType: vType,
                              carModel: driverCarModel,
                              carEngineTier: carEngineTier,
                              acEnabled: vType == VehicleType.car,
                              platformFeeRate: driverProv.effectivePlatformFeeRate,
                            );

                            final changeResult = await ExactChangeDialog.show(
                              context,
                              fare: fare,
                              tripEconomics: tripEconomics,
                              onConfirm: (res) async {
                                final error = await _viewModel.confirmCashPayment(
                                  rideProv: rideProv,
                                  rideId: ride.id,
                                );
                                if (error == null) {
                                  await driverProv.loadForUser(
                                    authProv.currentUser.id,
                                  );
                                }
                              },
                            );

                            if (!mounted || changeResult == null) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  changeResult.isTipped
                                      ? 'Cash payment & tip recorded: PKR ${changeResult.cashReceived.toInt()} committed to Khata.'
                                      : 'Cash payment recorded. PKR ${fare.toInt()} committed to Khata.',
                                ),
                                backgroundColor: AppTheme.emeraldGreen,
                              ),
                            );
                          },
                    child: _viewModel.isConfirmingCash
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('Confirm cash received (Calculate Change)'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  bool _shouldShowCredibilityCard(DriverProfile driver, DriverProvider driverProv) {
    if (_isCredibilityCardDismissed) return false;
    final isVerified = driver.isVerified || driverProv.hasPassedAiVerification;
    return !isVerified;
  }

  Widget _buildCredibilityCard({
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required bool isDark,
  }) {
    return StaggeredCardReveal(
      index: 1,
      child: GlassContainer(
        elevationLevel: SwiftElevationLevel.elevated,
        glowColor: AppTheme.emeraldGreen,
        borderRadius: 16,
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        backgroundColor: isDark
            ? AppTheme.accentTeal.withValues(alpha: 0.12)
            : AppTheme.emeraldGreen.withValues(alpha: 0.08),
        borderColor: AppTheme.emeraldGreen.withValues(alpha: 0.35),
        blur: 10,
        child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.emeraldGreen.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.verified_user_rounded,
              color: AppTheme.emeraldGreen,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: InkWell(
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const DriverVerificationScreen(),
                  ),
                );
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Boost Your Credibility',
                        style: TextStyle(
                          fontSize: layout.fontSize(13.5),
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'Optional',
                          style: TextStyle(
                            fontSize: layout.fontSize(9.5),
                            fontWeight: FontWeight.w700,
                            color: AppTheme.emeraldGreen,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    () {
                      final dp = CustomChangeNotifierProvider.of<DriverProvider>(context);
                      if (dp.isCnicVerified && !dp.isLicenseVerified && !dp.isLicenseGraceExpired) {
                        return 'Boost Passenger Trust: Upload your Driving License to earn the Verified Captain badge (${dp.remainingGraceRides} free rides remaining)';
                      }
                      return dp.smartVerificationSummary;
                    }(),
                    style: TextStyle(
                      fontSize: layout.fontSize(11.5),
                      color: c.textSecondary,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: c.textMuted,
            ),
            tooltip: 'Dismiss',
            onPressed: () {
              setState(() {
                _isCredibilityCardDismissed = true;
              });
            },
          ),
        ],
      ),
      ),
    );
  }

  bool _shouldShowWomenDriverPromo(DriverProfile driver) {
    if (_isWomenDriverPromoDismissed) return false;
    final isFemale = driver.gender?.toLowerCase() == 'female';
    final isUnverified = !driver.isVerified || !driver.isGenderVerified;
    return isFemale || isUnverified || driver.gender == null;
  }

  Widget _buildWomenDriverPromoBanner({
    required ResponsiveLayoutHelper layout,
    required DriverProfile driver,
    required DriverProvider driverProv,
    required bool isDark,
  }) {
    final isVerified = driver.isVerified || driverProv.hasPassedAiVerification;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF880E4F), Color(0xFF4A148C)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF880E4F).withValues(alpha: 0.35),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: Padding(
          padding: EdgeInsets.all(layout.scale(12)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.verified_user_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'NEW: Women Passengers Only Mode',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: layout.fontSize(12.5),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Drive with complete peace of mind—accept rides exclusively from verified female passengers and keep 98% of every fare.',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.9),
                            fontSize: layout.fontSize(10.5),
                            height: 1.25,
                          ),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    onTap: () {
                      setState(() => _isWomenDriverPromoDismissed = true);
                      NativeStorageService().setBool('promo_dismissed_women_driver_mode_v1', true);
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      child: const Icon(Icons.close, color: Colors.white70, size: 18),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  ElevatedButton(
                    onPressed: () async {
                      if (driver.gender?.toLowerCase() == 'female' && isVerified && driver.isGenderVerified) {
                        await _viewModel.toggleFemalePassengersOnly(driverProv: driverProv, enabled: true);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Women Passengers Only mode activated!'),
                              backgroundColor: Color(0xFFE91E63),
                            ),
                          );
                        }
                      } else {
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const DriverVerificationScreen()),
                        );
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF880E4F),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: Text(
                      (driver.gender?.toLowerCase() == 'female' && isVerified && driver.isGenderVerified)
                          ? 'Enable Women-Only Mode'
                          : 'Verify CNIC to Unlock',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: layout.fontSize(11),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showWomenOnlyDriverGatingDialog(BuildContext context, String message, DriverProfile driver) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: const [
            Icon(Icons.female_rounded, color: Color(0xFFE91E63), size: 24),
            SizedBox(width: 8),
            Text('Women-Only Mode'),
          ],
        ),
        content: Text(
          message,
          style: const TextStyle(fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Dismiss'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const DriverVerificationScreen()),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE91E63),
              foregroundColor: Colors.white,
            ),
            child: const Text('Verify CNIC / Documents'),
          ),
        ],
      ),
    );
  }

  Set<Circle> _buildDemandCircles([double? driverLat, double? driverLng]) {
    if (!_viewModel.showHotspots) return const {};
    var spots = _viewModel.demandHotspots;
    if (RuntimeDeviceProfiler.instance.tier == DevicePerformanceTier.survival &&
        spots.length > 8) {
      final refLat = driverLat ?? _locProv?.latitude ?? 31.5204;
      final refLng = driverLng ?? _locProv?.longitude ?? 74.3587;
      spots = BinaryHeap.topK(
        spots,
        8,
        (a, b) => a.distanceToKm(refLat, refLng).compareTo(b.distanceToKm(refLat, refLng)),
      );
    }
    return spots.map((h) {
      final isHigh = h.isHighDemand;
      final color = isHigh ? AppTheme.sunsetCoral : AppTheme.amberWarning;
      return Circle(
        circleId: CircleId('hotspot_${h.cellId}'),
        center: LatLng(h.lat, h.lng),
        radius: h.radiusM,
        fillColor: color.withValues(alpha: isHigh ? 0.28 : 0.20),
        strokeColor: color.withValues(alpha: isHigh ? 0.85 : 0.70),
        strokeWidth: 2,
      );
    }).toSet();
  }

  Widget _buildRepositioningNudgeBanner(ResponsiveLayoutHelper layout, bool isDark) {
    final nudge = _viewModel.repositioningNudge;
    final hotspot = _viewModel.targetHotspot;
    if (nudge == null || hotspot == null) return const SizedBox.shrink();

    return Positioned(
      top: 75,
      left: layout.horizontalPadding,
      right: layout.horizontalPadding,
      child: GlassContainer(
        borderRadius: 16,
        blur: 20,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        shadows: AppTheme.glowShadow(AppTheme.amberWarning, opacity: 0.35, blur: 14),
        borderColor: AppTheme.amberWarning.withValues(alpha: 0.6),
        child: Row(
          children: [
            const Icon(Icons.local_fire_department_rounded, color: AppTheme.amberWarning, size: 24),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'HOTSPOT NUDGE',
                    style: TextStyle(
                      fontSize: layout.fontSize(10),
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: AppTheme.amberWarning,
                    ),
                  ),
                  Text(
                    nudge,
                    style: TextStyle(
                      fontSize: layout.fontSize(11.5),
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.amberWarning,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
              ),
              onPressed: () {
                _viewModel.navigateExternally(hotspot.lat, hotspot.lng);
              },
              child: const Text('Go', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
            ),
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              color: Colors.white70,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () => setState(() => _viewModel.dismissRepositioningNudge()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEnRoutePoolOfferCard(ResponsiveLayoutHelper layout, RideProvider rideProv, bool isDark) {
    final offer = _viewModel.enRoutePoolOffer;
    if (offer == null) return const SizedBox.shrink();

    final extraPkr = offer['extraEarningsPkr'] ?? offer['fare'] ?? '350';
    final detourKm = offer['detourKm'] ?? '1.2';
    final pickup = offer['pickupAddress'] ?? 'Nearby stop';
    final dropoff = offer['dropoffAddress'] ?? 'Along route';
    final rideId = offer['rideId']?.toString() ?? '';
    final parentRideId = offer['parentRideId']?.toString() ?? rideProv.currentRide?.id ?? '';

    return Positioned(
      bottom: 280,
      left: layout.horizontalPadding,
      right: layout.horizontalPadding,
      child: PulsingGlowWidget(
        glowColor: AppTheme.accentCyan,
        child: GlassContainer(
          borderRadius: 20,
          blur: 24,
          padding: const EdgeInsets.all(14),
          borderColor: AppTheme.accentCyan,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.alt_route_rounded, color: AppTheme.accentCyan, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'En-Route +PKR $extraPkr • +$detourKm km detour',
                      style: TextStyle(
                        color: AppTheme.accentCyan,
                        fontWeight: FontWeight.w800,
                        fontSize: layout.fontSize(13.5),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Pickup: $pickup\nDropoff: $dropoff',
                style: TextStyle(
                  fontSize: layout.fontSize(11.5),
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => setState(() => _viewModel.clearEnRoutePoolOffer()),
                      child: const Text('Decline'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: AppTheme.emeraldGreen),
                      onPressed: _viewModel.isAcceptingPoolOffer
                          ? null
                          : () async {
                              await _viewModel.acceptEnRoutePoolOffer(
                                rideProv: rideProv,
                                rideId: rideId,
                                parentRideId: parentRideId,
                              );
                              if (mounted) setState(() {});
                            },
                      child: Text(_viewModel.isAcceptingPoolOffer ? 'Accepting...' : 'Accept Co-Rider'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveRouteTimeline(
    ResponsiveLayoutHelper layout,
    RideModel ride,
    bool isDark,
    AppColors c,
  ) {
    final cachedPlan = _viewModel.getCachedRoutePlan(ride.id);
    final route = cachedPlan?.routes.firstOrNull;
    final steps = route?.steps ?? const <RouteStep>[];

    return Container(
      margin: EdgeInsets.only(top: layout.scale(8)),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0B1120) : c.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFF10B981).withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.alt_route_rounded,
                size: 16,
                color: Color(0xFF10B981),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  route != null
                      ? 'Route Guidance • ${route.trafficLevel} Traffic'
                      : 'Route Guidance',
                  style: TextStyle(
                    color: isDark ? Colors.white : c.textPrimary,
                    fontSize: layout.fontSize(12),
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  if (route != null && route.polylinePoints.length >= 2) {
                    var minLat = route.polylinePoints.first.latitude;
                    var maxLat = minLat;
                    var minLng = route.polylinePoints.first.longitude;
                    var maxLng = minLng;
                    for (final p in route.polylinePoints) {
                      if (p.latitude < minLat) minLat = p.latitude;
                      if (p.latitude > maxLat) maxLat = p.latitude;
                      if (p.longitude < minLng) minLng = p.longitude;
                      if (p.longitude > maxLng) maxLng = p.longitude;
                    }
                    setState(() => _isMapPanned = true);
                    _mapController?.animateCamera(
                      CameraUpdate.newLatLngBounds(
                        LatLngBounds(
                          southwest: LatLng(minLat, minLng),
                          northeast: LatLng(maxLat, maxLng),
                        ),
                        64.0,
                      ),
                    );
                  }
                },
                icon: const Icon(Icons.map_outlined, size: 14, color: Color(0xFF06B6D4)),
                label: const Text(
                  'Overview',
                  style: TextStyle(
                    color: Color(0xFF06B6D4),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  final locProv = CustomChangeNotifierProvider.read<LocationProvider>(
                    layout.context,
                  );
                  setState(() => _isMapPanned = false);
                  _mapController?.followNavigation(
                    target: LatLng(locProv.latitude, locProv.longitude),
                    bearing: locProv.heading,
                    zoom: 17.5,
                    tilt: 50.0,
                  );
                },
                icon: const Icon(Icons.my_location_rounded, size: 14, color: Color(0xFF10B981)),
                label: const Text(
                  'Re-center',
                  style: TextStyle(
                    color: Color(0xFF10B981),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (steps.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Follow live route trajectory to ${ride.status == RideStatus.inProgress ? ride.dropoff.address : ride.pickup.address}',
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: layout.fontSize(11),
                ),
              ),
            )
          else ...[
            const SizedBox(height: 6),
            for (var i = 0; i < steps.length && i < 6; i++)
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  final target = steps[i].startLocation;
                  if (target != null) {
                    setState(() => _isMapPanned = true);
                    _mapController?.animateCamera(
                      CameraUpdate.newLatLngZoom(target, 17.0),
                    );
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 20,
                        height: 20,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: i == 0
                              ? const Color(0xFF10B981).withValues(alpha: 0.2)
                              : Colors.white10,
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '${i + 1}',
                          style: TextStyle(
                            color: i == 0 ? const Color(0xFF10B981) : c.textMuted,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              steps[i].primaryAction,
                              style: TextStyle(
                                color: isDark ? Colors.white : c.textPrimary,
                                fontSize: layout.fontSize(11.5),
                                fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                            if (steps[i].landmarkCue != null)
                              Text(
                                steps[i].landmarkCue!,
                                style: const TextStyle(
                                  color: Color(0xFFFBBF24),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        steps[i].formattedDistance,
                        style: const TextStyle(
                          color: Color(0xFF06B6D4),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildMultiStopWaypointsSection(
    ResponsiveLayoutHelper layout,
    RideModel ride,
    RideProvider rideProv,
    AuthProvider authProv,
    DriverProvider driverProv,
    bool isDark,
    dynamic c,
  ) {
    final waypoints = ride.waypoints;
    final activeIndex = _viewModel.getActiveWaypointIndex(ride);
    final activeWaypoint = _viewModel.getActiveWaypoint(ride);

    return Container(
      margin: EdgeInsets.only(top: layout.scale(8), bottom: layout.scale(4)),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF132238) : const Color(0xFFF0F9FF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.accentCyan.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.linear_scale_rounded, size: 16, color: AppTheme.accentCyan),
              const SizedBox(width: 6),
              Text(
                'Multi-Stop Route (${waypoints.where((w) => w['completed'] == true).length}/${waypoints.length} Done)',
                style: TextStyle(
                  fontSize: layout.fontSize(12),
                  fontWeight: FontWeight.w700,
                  color: AppTheme.accentCyan,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...waypoints.asMap().entries.map((entry) {
            final idx = entry.key;
            final w = entry.value;
            final isCompleted = w['completed'] == true;
            final isCurrent = idx == activeIndex;
            final isPickup = w['type'] == 'pickup';

            return Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: isCurrent
                    ? AppTheme.accentCyan.withValues(alpha: 0.15)
                    : (isCompleted ? Colors.white10 : Colors.transparent),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isCurrent ? AppTheme.accentCyan : Colors.white12,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    isCompleted
                        ? Icons.check_circle_rounded
                        : (isPickup ? Icons.person_pin_circle_rounded : Icons.location_on_rounded),
                    size: 16,
                    color: isCompleted
                        ? AppTheme.emeraldGreen
                        : (isCurrent ? AppTheme.accentCyan : c.textMuted),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Stop ${idx + 1}: ${isPickup ? 'Pick up' : 'Drop off'} (${w['address'] ?? ''})',
                      style: TextStyle(
                        fontSize: layout.fontSize(11),
                        fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                        decoration: isCompleted ? TextDecoration.lineThrough : null,
                        color: isCompleted ? c.textMuted : (isDark ? Colors.white : c.textPrimary),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            );
          }),
          if (activeWaypoint != null) ...[
            const SizedBox(height: 6),
            if (activeWaypoint['type'] == 'pickup') ...[
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: layout.touchTarget(42),
                      child: TextField(
                        controller: _viewModel.pinController,
                        keyboardType: TextInputType.number,
                        maxLength: 4,
                        textAlign: TextAlign.center,
                        decoration: InputDecoration(
                          counterText: '',
                          hintText: 'Enter 4-Digit PIN',
                          hintStyle: TextStyle(fontSize: layout.fontSize(11)),
                          contentPadding: EdgeInsets.zero,
                          filled: true,
                          fillColor: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.05),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: AppTheme.emeraldGreen),
                    onPressed: () async {
                      await _viewModel.verifyAndCompleteWaypoint(
                        rideProv: rideProv,
                        enteredPin: _viewModel.pinController.text,
                        authProv: authProv,
                        driverProv: driverProv,
                      );
                      if (mounted) setState(() {});
                    },
                    child: const Text('Verify PIN'),
                  ),
                ],
              ),
            ] else ...[
              SizedBox(
                width: double.infinity,
                height: layout.touchTarget(42),
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(backgroundColor: AppTheme.emeraldGreen),
                  icon: const Icon(Icons.check, size: 18),
                  label: Text('Complete Stop ${activeIndex + 1} Dropoff'),
                  onPressed: () async {
                    await _viewModel.verifyAndCompleteWaypoint(
                      rideProv: rideProv,
                      enteredPin: '',
                      authProv: authProv,
                      driverProv: driverProv,
                    );
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _showCargoWaypointPinDialog(
    BuildContext context, {
    required DriverActiveCargoBatch batch,
    required CargoRouteWaypoint waypoint,
  }) async {
    final controller = TextEditingController();
    final isPickup = waypoint.type == CargoWaypointType.pickup;
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isPickup ? 'Enter 4-Digit Pickup PIN' : 'Enter 4-Digit Delivery OTP'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Stop: ${waypoint.address}',
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              maxLength: 4,
              decoration: InputDecoration(
                labelText: isPickup ? 'Pickup PIN' : 'Delivery OTP',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Verify'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (code == null || code.isEmpty || !mounted) return;
    final updated = batch.completeCurrentWaypoint(code);
    if (updated == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isPickup
                ? 'Invalid Pickup PIN. Ask the sender for the 4-digit PIN.'
                : 'Invalid Delivery OTP. Ask the recipient for the 4-digit OTP.',
          ),
          backgroundColor: AppTheme.sunsetCoral,
        ),
      );
      return;
    }
    setState(() => _activeCargoBatch = updated);
  }
}
