import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/provider/custom_provider.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/geohash_util.dart';
import '../../domain/models/location_point_model.dart';
import '../../domain/models/payment_rail.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/ride_offer_model.dart';
import '../../domain/models/ride_status.dart';
import '../../ai/ml/pricing_ml_service.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../../providers/auth_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/location_provider.dart';
import '../../providers/ride_provider.dart';
import '../../providers/safety_provider.dart';
import '../../services/firestore/firestore_driver_service.dart';
import '../../services/firestore/firestore_user_service.dart';
import '../../services/location_models.dart';
import '../../services/map_service.dart';
import '../../services/coordinate_parser.dart';
import '../common/counterparty_presence_banner.dart';

import '../common/prominent_disclosure_dialog.dart';
import '../common/adaptive_ask_ai_button.dart';
import '../common/collapsible_route_sheet.dart';
import '../common/in_scaffold_error_log_banner.dart';
import '../common/confirm_action.dart';
import '../common/glass_container.dart';
import '../common/google_map_view.dart';
import '../common/location_fallback_prompt.dart';
import '../common/map_markers.dart';
import '../common/staggered_animation.dart';
import '../view_models/responsive_layout_helper.dart';
import '../view_models/rider_view_model.dart';
import 'address_search_screen.dart';
import 'route_preview_screen.dart';
import '../widgets/trip_economics_sheet.dart';
import '../widgets/shared_trip_economics_sheet.dart';
import '../auth/phone_auth_screen.dart';
import '../../domain/models/passenger_preferences_model.dart';
import '../../services/ad_service.dart';
import '../../services/native/native_storage_service.dart';
import '../../services/passenger_preferences_service.dart';
import '../../services/ride_chat_service.dart';
import '../widgets/ride_chat_sheet.dart';
import 'widgets/cargo_details_sheet.dart';
import '../../ai/ai.dart';

class RiderHomeScreen extends StatefulWidget {
  const RiderHomeScreen({super.key});

  @override
  State<RiderHomeScreen> createState() => _RiderHomeScreenState();
}

class _RiderHomeScreenState extends State<RiderHomeScreen>
    with WidgetsBindingObserver {
  String? _driverPhone;
  String? _driverName;
  String? _driverVehicle;
  bool _driverIsVerified = false;
  bool _dismissedRoutineCommute = false;
  String? _driverPhoneForDriverId;
  bool _isWomenRiderPromoDismissed = false;

  late final RiderViewModel _viewModel;
  GoogleMapController? _mapController;

  bool _waitingForGps = true;
  bool _userCustomPickup = false;
  VoidCallback? _locProvListener;
  LocationProvider? _attachedLocProv;
  Timer? _gpsFallbackTimer;
  Timer? _locDebounceTimer;
  int _lastShownIssueVersion = -1;
  bool _isFallbackPromptOpen = false;
  double _topHeaderHeight = 0.0;
  double _bottomSheetHeight = 0.0;
  int _lastOfferCount = 0;
  String? _lastRiderNavRideKey;
  double _poiCardHeight = 0.0;
  double _pinningBarHeight = 0.0;
  final double _bottomAdHeight = 0.0;

  // Choose on Map & Camera Pinning State
  bool _isPinningOnMap = false;
  bool _isPinningDestination = true;
  LatLng _mapCenterLocation = const LatLng(31.2785, 72.3317);
  String _pinnedAddress = '';
  Timer? _cameraIdleDebounce;
  int _pinReverseGeocodeSeq = 0;

  // Curb-Snap Pickup Suggestion State (debounced 450ms + sequence-guarded)
  CurbSnapSuggestion? _curbSnapSuggestion;
  String? _curbSnapPickupKey;
  String? _dismissedCurbSnapKey;
  Timer? _curbSnapDebounce;
  int _curbSnapSeq = 0;

  // UI Minimization States
  bool _isTopCardMinimized = false;
  final DraggableScrollableController _fareSheetController =
      DraggableScrollableController();
  final DraggableScrollableController _activeRideSheetController =
      DraggableScrollableController();

  bool _userMovedMap = false;

  // Interactive Google Maps POI Selection State
  MapPoi? _selectedPoi;
  String? _selectedPoiSubtitle;
  int _poiGeocodeSeq = 0;
  String? _lastRouteId;
  bool _is3DNavigationMode = false;
  String? _lastNavStageKey;
  bool _showTraffic = true;

  void _fitSelectedRoute() {
    final sel = _viewModel.selectedRoute;
    final ctrl = _mapController;
    if (sel == null || sel.polylinePoints.isEmpty || ctrl == null) return;
    final points = sel.polylinePoints;
    double minLat = points.first.latitude;
    double maxLat = points.first.latitude;
    double minLng = points.first.longitude;
    double maxLng = points.first.longitude;
    for (final p in points) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    final bounds = LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );
    ctrl.animateCamera(CameraUpdate.newLatLngBounds(bounds, 60));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _viewModel = RiderViewModel();
    NativeStorageService().getBool('promo_dismissed_women_rider_mode_v1').then((val) {
      if (mounted && val == true) {
        setState(() => _isWomenRiderPromoDismissed = true);
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final locProv = CustomChangeNotifierProvider.of<LocationProvider>(
        context,
      );
      _attachedLocProv = locProv;

      // If we already have a genuine GPS fix, initialize immediately!
      if (locProv.hasRealFix) {
        _viewModel.initializeFromCoordinates(locProv.latitude, locProv.longitude);
        if (_mapController != null && !_userMovedMap) {
          _mapController!.animateCamera(
            CameraUpdate.newLatLngZoom(
              LatLng(locProv.latitude, locProv.longitude),
              15.5,
            ),
          );
        }
        if (mounted) setState(() => _waitingForGps = false);
      } else {
        // Never reverse-geocode default placeholder coordinates. Show waiting banner.
        if (mounted) setState(() => _waitingForGps = true);
        _gpsFallbackTimer = Timer(const Duration(milliseconds: 4000), () {
          if (mounted && _waitingForGps) {
            setState(() => _waitingForGps = false);
          }
        });
      }

      // Google Play Prominent Disclosure: the in-app disclosure is shown
      // first, and the OS location prompt only launches from its "Continue".
      if (!locProv.hasRealFix) {
        await PermissionDisclosures.ensureForegroundLocation(context);
        if (!mounted) return;
      }

      // Await precise first fix in background without blocking initial UI
      locProv.waitForFirstFix(timeout: const Duration(seconds: 10)).then((fix) {
        if (!mounted) return;
        if (fix != null && !_userCustomPickup) {
          _viewModel.initializeFromCoordinates(fix.latitude, fix.longitude);
          if (_mapController != null && !_userMovedMap) {
            _mapController!.animateCamera(
              CameraUpdate.newLatLngZoom(
                LatLng(fix.latitude, fix.longitude),
                15.5,
              ),
            );
          }
        }
        setState(() => _waitingForGps = false);
        _maybeShowLocationFallbackPrompt(locProv);
      }).catchError((_) {
        if (mounted) setState(() => _waitingForGps = false);
      });

      _locProvListener = () {
        if (!mounted) return;
        _maybeShowLocationFallbackPrompt(locProv);
        if (_userCustomPickup) return;
        if (locProv.hasRealFix) {
          final cur = _viewModel.pickupLocation;
          final isCurGranular = cur != null && NativeMapService.isGranularAddress(cur.address);
          final hasMoved = cur != null &&
              ((cur.latitude - locProv.latitude).abs() > 0.0005 ||
               (cur.longitude - locProv.longitude).abs() > 0.0005);

          // Update pickup if unset, or if user position changed significantly (> 50 meters),
          // or if the current pickup address is not granular (e.g. "Jhang") so it upgrades to street/plot detail
          if (cur == null || hasMoved || !isCurGranular) {
            _locDebounceTimer?.cancel();
            _locDebounceTimer = Timer(const Duration(milliseconds: 500), () {
              if (!mounted || _userCustomPickup) return;
              _viewModel.initializeFromCoordinates(
                locProv.latitude,
                locProv.longitude,
              );
            });
            if (!_userMovedMap && _mapController != null && _viewModel.dropoffLocation == null) {
              _mapController!.animateCamera(
                CameraUpdate.newLatLng(
                  LatLng(locProv.latitude, locProv.longitude),
                ),
              );
            }
            if (_waitingForGps) {
              setState(() => _waitingForGps = false);
            }
          } else if (locProv.address.isNotEmpty &&
              NativeMapService.isGranularAddress(locProv.address) &&
              !isCurGranular) {
            _viewModel.updatePickupAddressIfBetter(locProv.address);
          }
        }
      };
      locProv.addListener(_locProvListener!);
    });
  }

  void _ensureDriverPhone(String? driverId) {
    if (driverId == null || driverId == _driverPhoneForDriverId) return;
    _driverPhoneForDriverId = driverId;
    _driverPhone = null;

    FirestoreUserService()
        .getUser(driverId)
        .then((user) {
          if (!mounted || _driverPhoneForDriverId != driverId) return;
          setState(() {
            _driverPhone = user?.phone;
            _driverName = user?.fullName;
          });
        })
        .catchError((Object e) {
          debugPrint('[RiderHome] driver lookup failed: $e');
        });

    FirestoreDriverService()
        .getDriverProfile(driverId)
        .then((profile) {
          if (!mounted ||
              _driverPhoneForDriverId != driverId ||
              profile == null) {
            return;
          }
          final v = profile.vehicle;
          final summary = [
            v.color,
            v.make,
            v.model,
          ].where((p) => p.trim().isNotEmpty).join(' ');
          final plate = v.plate.isEmpty ? '' : ' (${v.plate})';
          final rating = profile.rating > 0
              ? ' • ★ ${profile.rating.toStringAsFixed(2)}'
              : '';
          setState(() {
            _driverVehicle = summary.isEmpty ? null : '$summary$plate$rating';
            _driverIsVerified =
                profile.isVerified ||
                profile.cnicStatus.toLowerCase() == 'verified';
          });
        })
        .catchError((Object e) {
          debugPrint('[RiderHome] driver profile lookup failed: $e');
        });
  }

  void _maybeShowLocationFallbackPrompt(LocationProvider locProv) {
    if (!mounted) return;
    if (locProv.issueType == LocationIssueType.none) return;
    if (_isFallbackPromptOpen) return;
    if (_lastShownIssueVersion == locProv.issueVersion) return;

    _lastShownIssueVersion = locProv.issueVersion;
    _isFallbackPromptOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _isFallbackPromptOpen = false;
        return;
      }
      try {
        await LocationFallbackPrompt.show(
          context,
          locationProvider: locProv,
          onEnterManually: () {
            if (mounted) {
              _openAddressSearch(isPickup: true, autoFocusSearch: true);
            }
          },
        );
      } finally {
        _isFallbackPromptOpen = false;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      if (mounted) {
        CustomChangeNotifierProvider.of<RideProvider>(context)
            .flushOfflineMilestones();
      }
      final locProv = _attachedLocProv;
      if (locProv != null && locProv.issueType != LocationIssueType.none) {
        locProv.evaluateLocationState().then((issue) {
          if (!mounted) return;
          if (issue == LocationIssueType.none &&
              locProv.hasRealFix &&
              !_userCustomPickup) {
            _viewModel.initializeFromCoordinates(
              locProv.latitude,
              locProv.longitude,
            );
          }
        });
      }
    }
  }

  Future<void> _openAddressSearch({
    required bool isPickup,
    bool autoFocusSearch = true,
  }) async {
    final result = await Navigator.of(context).push<dynamic>(
      MaterialPageRoute(
        builder: (_) => AddressSearchScreen(
          title: isPickup ? 'Set Pickup Location' : 'Set Destination',
          initialQuery: isPickup
              ? (_userCustomPickup ? _viewModel.pickupController.text : '')
              : _viewModel.dropoffLocation?.address ?? _viewModel.dropoffController.text,
          isPickup: isPickup,
          autoFocusSearch: autoFocusSearch,
        ),
      ),
    );
    if (!mounted || result == null) return;

    if ((result is Map && result['chooseOnMap'] == true) ||
        (result is LocationPoint && result.address == '__CHOOSE_ON_MAP__')) {
      final isPick = (result is Map && result.containsKey('isPickup'))
          ? (result['isPickup'] as bool)
          : isPickup;
      _startPinPicking(isPickup: isPick);
      return;
    }

    final point = result as LocationPoint;
    if (isPickup) {
      _userCustomPickup = true;
      _userMovedMap = false;
      _lastRouteId = null;
      await _viewModel.setPickup(point);
      if (_viewModel.dropoffLocation == null) {
        _mapController?.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: LatLng(point.latitude, point.longitude),
              zoom: 16.0,
            ),
          ),
        );
      }
    } else {
      if (_viewModel.pickupLocation == null) {
        final loc = CustomChangeNotifierProvider.of<LocationProvider>(context);
        if (loc.hasRealFix) {
          _viewModel.initializeFromCoordinates(loc.latitude, loc.longitude);
        }
      }
      _userMovedMap = false;
      _lastRouteId = null;
      await _viewModel.setDestination(point);
      if (_fareSheetController.isAttached) {
        _fareSheetController.animateTo(
          0.45,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    }
  }

  Future<void> _openStopSearch({int? editIndex}) async {
    final existing = (editIndex != null &&
            editIndex >= 0 &&
            editIndex < _viewModel.transitStops.length)
        ? _viewModel.transitStops[editIndex]
        : null;
    final result = await Navigator.of(context).push<dynamic>(
      MaterialPageRoute(
        builder: (_) => AddressSearchScreen(
          title: existing != null
              ? 'Edit Stop ${editIndex! + 1}'
              : 'Add Transit Stop (${_viewModel.transitStops.length + 1}/3)',
          initialQuery: existing?.address ?? '',
          isPickup: false,
          autoFocusSearch: true,
        ),
      ),
    );
    if (!mounted || result == null) return;
    if ((result is Map && result['chooseOnMap'] == true) ||
        (result is LocationPoint && result.address == '__CHOOSE_ON_MAP__')) {
      return;
    }
    if (result is! LocationPoint) return;
    if (_viewModel.pickupLocation == null) {
      final loc = CustomChangeNotifierProvider.of<LocationProvider>(context);
      if (loc.hasRealFix) {
        _viewModel.initializeFromCoordinates(loc.latitude, loc.longitude);
      }
    }
    _userMovedMap = false;
    _lastRouteId = null;
    if (editIndex != null) {
      await _viewModel.updateTransitStop(editIndex, result);
      await MapMarkers.ensureTransitStopIcon(editIndex + 1);
    } else {
      await _viewModel.addTransitStop(result);
      await MapMarkers.ensureTransitStopIcon(_viewModel.transitStops.length);
      if (mounted && _viewModel.autoPrivateNotice != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_viewModel.autoPrivateNotice!)),
        );
        _viewModel.clearAutoPrivateNotice();
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _viewModel.selectedRoute != null &&
          _viewModel.selectedRoute!.polylinePoints.isNotEmpty) {
        _fitSelectedRoute();
      }
    });
  }

  void _startPinPicking({required bool isPickup}) {
    setState(() {
      _isPinningOnMap = true;
      _isPinningDestination = !isPickup;
    });
    final current = isPickup ? _viewModel.pickupLocation : _viewModel.dropoffLocation;
    _viewModel.startPinPicker(
      isPickup: isPickup,
      initialPoint: current,
    );
    if (current != null) {
      _mapCenterLocation = LatLng(current.latitude, current.longitude);
      _pinnedAddress = current.address;
      if (_mapController != null) {
        _mapController?.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: LatLng(current.latitude, current.longitude),
              zoom: 16.5,
            ),
          ),
        );
      }
    } else {
      try {
        final loc = CustomChangeNotifierProvider.read<LocationProvider>(context);
        _mapCenterLocation = LatLng(loc.latitude, loc.longitude);
      } catch (_) {}
      _pinnedAddress = 'Positioning pin...';
    }
  }

  void _cancelPinPicking() {
    _cameraIdleDebounce?.cancel();
    setState(() {
      _isPinningOnMap = false;
    });
    _viewModel.cancelPinPicker();
  }

  Future<void> _confirmAndApplyPin() async {
    final isPickup = _isPinningOnMap ? !_isPinningDestination : _viewModel.isPinningPickup;
    final lat = _mapCenterLocation.latitude;
    final lng = _mapCenterLocation.longitude;

    var addr = _pinnedAddress.trim();
    if (addr.isEmpty || addr == 'Positioning pin...' || addr.startsWith('Location (')) {
      try {
        final resolved = await MapService.instance.reverseGeocode(lat, lng);
        if (resolved.isNotEmpty && !resolved.startsWith('Location (')) {
          addr = resolved;
        }
      } catch (_) {}
    }

    if (addr.isEmpty || addr.startsWith('Location (')) {
      addr = (_viewModel.tempPinLocation?.address.trim().isNotEmpty ?? false)
          ? _viewModel.tempPinLocation!.address
          : CoordinateParser.formatOfflineGeotag(lat, lng);
    }

    final point = LocationPoint(
      latitude: lat,
      longitude: lng,
      address: addr,
    );

    if (!mounted) return;
    setState(() {
      _isPinningOnMap = false;
    });

    if (!isPickup && _viewModel.pickupLocation == null) {
      final loc = CustomChangeNotifierProvider.of<LocationProvider>(context);
      if (loc.hasRealFix) {
        _viewModel.initializeFromCoordinates(loc.latitude, loc.longitude);
      }
    }
    _viewModel.confirmPinLocation();
    _userMovedMap = false;
    _lastRouteId = null;

    if (isPickup) {
      _userCustomPickup = true;
      await _viewModel.setPickup(point);
    } else {
      await _viewModel.setDestination(point);
      if (_fareSheetController.isAttached) {
        _fareSheetController.animateTo(
          0.45,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_viewModel.selectedRoute != null &&
          _viewModel.selectedRoute!.polylinePoints.isNotEmpty) {
        _fitSelectedRoute();
      } else {
        _mapController?.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: LatLng(point.latitude, point.longitude),
              zoom: 16.0,
            ),
          ),
        );
      }
    });
  }

  Future<void> _handlePoiTap(
    MapPoi poi,
    RideProvider rideProv,
  ) async {
    if (rideProv.currentRide != null || _isPinningOnMap || _viewModel.isPinMode) {
      return;
    }
    HapticFeedback.selectionClick();
    _mapController?.animateCamera(CameraUpdate.newLatLng(poi.location));
    final seq = ++_poiGeocodeSeq;
    setState(() {
      _selectedPoi = poi;
      _selectedPoiSubtitle = 'Resolving neighborhood...';
    });

    try {
      final resolved = await MapService.instance.reverseGeocode(
        poi.location.latitude,
        poi.location.longitude,
      );
      if (!mounted || seq != _poiGeocodeSeq) return;
      setState(() {
        _selectedPoiSubtitle = resolved.isNotEmpty
            ? resolved
            : CoordinateParser.formatOfflineGeotag(
                poi.location.latitude,
                poi.location.longitude,
              );
      });
    } catch (_) {
      if (!mounted || seq != _poiGeocodeSeq) return;
      setState(() {
        _selectedPoiSubtitle = CoordinateParser.formatOfflineGeotag(
          poi.location.latitude,
          poi.location.longitude,
        );
      });
    }
  }

  Future<void> _applyPoiSelection(
    MapPoi poi, {
    required bool asPickup,
    required LocationProvider locProv,
    bool asStop = false,
  }) async {
    final subtitle = _selectedPoiSubtitle;
    final hasResolved = subtitle != null &&
        subtitle.isNotEmpty &&
        subtitle != 'Resolving neighborhood...' &&
        !subtitle.startsWith('Location (');
    final address = hasResolved ? '${poi.name}, $subtitle' : poi.name;
    final point = LocationPoint(
      latitude: poi.location.latitude,
      longitude: poi.location.longitude,
      address: address,
    );

    setState(() {
      _selectedPoi = null;
      _selectedPoiSubtitle = null;
      _poiCardHeight = 0.0;
    });

    if (!asPickup && _viewModel.pickupLocation == null && locProv.hasRealFix) {
      _viewModel.initializeFromCoordinates(locProv.latitude, locProv.longitude);
    }

    _userMovedMap = false;
    _lastRouteId = null;
    if (asStop) {
      await _viewModel.addTransitStop(point);
      await MapMarkers.ensureTransitStopIcon(_viewModel.transitStops.length);
      if (mounted && _viewModel.autoPrivateNotice != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_viewModel.autoPrivateNotice!)),
        );
        _viewModel.clearAutoPrivateNotice();
      }
    } else if (asPickup) {
      _userCustomPickup = true;
      await _viewModel.setPickup(point);
    } else {
      await _viewModel.setDestination(point);
      if (_fareSheetController.isAttached) {
        _fareSheetController.animateTo(
          0.45,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_viewModel.selectedRoute != null &&
          _viewModel.selectedRoute!.polylinePoints.isNotEmpty) {
        _fitSelectedRoute();
      }
    });
  }

  Widget _buildPoiSelectionCard(
    ResponsiveLayoutHelper layout,
    LocationProvider locProv,
  ) {
    final poi = _selectedPoi;
    if (poi == null) return const SizedBox.shrink();
    final c = AppColors.of(context);
    return Positioned(
      left: layout.horizontalPadding,
      right: layout.horizontalPadding,
      bottom: layout.scale(16),
      child: SafeArea(
        top: false,
        child: MeasureSize(
          onChange: (size) {
            if ((_poiCardHeight - size.height).abs() > 2.0 && mounted) {
              setState(() => _poiCardHeight = size.height);
            }
          },
          child: Container(
            key: const Key('poi_selection_card'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: AppTheme.emeraldGreen.withValues(alpha: 0.45),
              width: 1.2,
            ),
            boxShadow: AppTheme.subtleElevation,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.place_rounded,
                      color: AppTheme.emeraldGreen,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          poi.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: layout.fontSize(15),
                            fontWeight: FontWeight.w800,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _selectedPoiSubtitle ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: layout.fontSize(12),
                            color: c.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Google Maps',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: c.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const Key('poi_dismiss_button'),
                    tooltip: 'Dismiss place',
                    onPressed: () => setState(() {
                      _selectedPoi = null;
                      _selectedPoiSubtitle = null;
                      _poiCardHeight = 0.0;
                    }),
                    icon: Icon(Icons.close_rounded, color: c.textMuted, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('poi_set_pickup_button'),
                      onPressed: () => _applyPoiSelection(
                        poi,
                        asPickup: true,
                        locProv: locProv,
                      ),
                      icon: const Icon(Icons.my_location_rounded, size: 16),
                      label: const Text('Set as Pickup'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.primaryBlue,
                        side: BorderSide(
                          color: AppTheme.primaryBlue.withValues(alpha: 0.5),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      key: const Key('poi_set_destination_button'),
                      onPressed: () => _applyPoiSelection(
                        poi,
                        asPickup: false,
                        locProv: locProv,
                      ),
                      icon: const Icon(Icons.flag_rounded, size: 16),
                      label: const Text('Set as Destination'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.emeraldGreen,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_viewModel.canAddTransitStop) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const Key('poi_add_transit_stop_button'),
                  onPressed: () => _applyPoiSelection(
                    poi,
                    asPickup: false,
                    asStop: true,
                    locProv: locProv,
                  ),
                  icon: const Icon(Icons.add_location_alt_rounded, size: 16),
                  label: Text(
                    'Add as Transit Stop (${_viewModel.transitStops.length}/3)',
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.amberWarning,
                    side: BorderSide(
                      color: AppTheme.amberWarning.withValues(alpha: 0.65),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _gpsFallbackTimer?.cancel();
    _locDebounceTimer?.cancel();
    _cameraIdleDebounce?.cancel();
    _curbSnapDebounce?.cancel();
    if (_locProvListener != null && _attachedLocProv != null) {
      _attachedLocProv!.removeListener(_locProvListener!);
      _locProvListener = null;
    }
    _fareSheetController.dispose();
    _activeRideSheetController.dispose();
    _mapController?.dispose();
    _mapController = null;
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final rideProv = CustomChangeNotifierProvider.of<RideProvider>(context);
    final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
    final authProv = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final safetyProv = CustomChangeNotifierProvider.of<SafetyProvider>(context);

    return ListenableBuilder(
      listenable: Listenable.merge([_viewModel, locProv]),
      builder: (context, _) {
        final currentRide = rideProv.currentRide;
        _ensureDriverPhone(currentRide?.driverId);
        final driverTelemetry = rideProv.effectiveDriverTelemetry;

        if (rideProv.autoNegotiateBanner != null) {
          final bannerText = rideProv.autoNegotiateBanner!;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Row(
                  children: [
                    const Icon(Icons.smart_toy_rounded, color: Colors.white, size: 20),
                    const SizedBox(width: 8),
                    Expanded(child: Text(bannerText)),
                  ],
                ),
                backgroundColor: AppTheme.emeraldGreen,
                duration: const Duration(seconds: 4),
              ),
            );
            rideProv.clearAutoNegotiateBanner();
          });
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          final ctrl = _mapController;
          if (ctrl == null) return;
          if (currentRide != null) {
            final stageKey = '${currentRide.id}_${currentRide.status.name}';
            final isStageTransition = _lastNavStageKey != stageKey;
            _lastNavStageKey = stageKey;
            if (!_userMovedMap &&
                (_is3DNavigationMode ||
                    currentRide.status == RideStatus.inProgress)) {
              if (!_is3DNavigationMode &&
                  currentRide.status == RideStatus.inProgress) {
                _is3DNavigationMode = true;
              }
              final lat = (driverTelemetry != null && !driverTelemetry.isStale)
                  ? driverTelemetry.latitude
                  : currentRide.pickup.latitude;
              final lng = (driverTelemetry != null && !driverTelemetry.isStale)
                  ? driverTelemetry.longitude
                  : currentRide.pickup.longitude;
              final heading = driverTelemetry?.heading ?? 0.0;
              final bottomPad =
                  _bottomSheetHeight > 0 ? _bottomSheetHeight + 16 : 120.0;
              final screenH = mounted ? MediaQuery.sizeOf(context).height : 800.0;
              final topPad = NativeMapController.computeDrivingTopPadding(
                screenHeight: screenH,
                bottomPadding: bottomPad,
              );
              ctrl.followNavigation(
                target: LatLng(lat, lng),
                bearing: heading,
                zoom: 17.5,
                tilt: 48.0,
                topPadding: topPad,
                bottomPadding: bottomPad,
                force: isStageTransition,
              );
            }
            return;
          }
          _lastNavStageKey = null;
          final sel = _viewModel.selectedRoute;
          if (sel != null && sel.polylinePoints.isNotEmpty) {
            final routeId =
                '${_viewModel.selectedRouteIndex}_${sel.polylinePoints.length}_${sel.distanceKm}';
            if (!_userMovedMap && _lastRouteId != routeId) {
              _lastRouteId = routeId;
              _fitSelectedRoute();
            }
          }
        });

        const casingWidth = 15;
        const fillWidth = 10;

        final isStage1Approach = currentRide != null &&
            (currentRide.status == RideStatus.accepted ||
                currentRide.status == RideStatus.driverArrived) &&
            driverTelemetry != null &&
            !driverTelemetry.isStale;
        final hasPassengerGps =
            locProv.latitude != 0.0 || locProv.longitude != 0.0;
        final approachTargetLat = hasPassengerGps
            ? locProv.latitude
            : (currentRide?.pickup.latitude ?? 0.0);
        final approachTargetLng = hasPassengerGps
            ? locProv.longitude
            : (currentRide?.pickup.longitude ?? 0.0);
        final approachPoints = isStage1Approach
            ? <LatLng>[
                LatLng(driverTelemetry.latitude, driverTelemetry.longitude),
                LatLng(approachTargetLat, approachTargetLng),
              ]
            : const <LatLng>[];
        final approachDistanceKm = isStage1Approach
            ? GeohashUtil.distanceKm(
                driverTelemetry.latitude,
                driverTelemetry.longitude,
                approachTargetLat,
                approachTargetLng,
              )
            : null;
        final approachDurationMin = approachDistanceKm != null
            ? ((approachDistanceKm / 30.0) * 60.0).clamp(1.0, 90.0)
            : null;

        final polylines = <Polyline>{
          if (isStage1Approach && approachPoints.length >= 2) ...[
            Polyline(
              polylineId: const PolylineId('rider_approach_casing'),
              points: approachPoints,
              color: AppTheme.darkNavy,
              width: casingWidth,
              jointType: JointType.round,
              startCap: Cap.roundCap,
              endCap: Cap.roundCap,
              geodesic: false,
              zIndex: 2,
            ),
            Polyline(
              polylineId: const PolylineId('rider_approach_fill'),
              points: approachPoints,
              color: AppTheme.emeraldGreen,
              width: fillWidth,
              jointType: JointType.round,
              startCap: Cap.roundCap,
              endCap: Cap.roundCap,
              geodesic: false,
              zIndex: 3,
            ),
          ],
          if (!isStage1Approach && _viewModel.routeError == null) ...[
            if (_viewModel.routes.isNotEmpty) ...[
              for (var i = 0; i < _viewModel.routes.length; i++)
                if (i != _viewModel.selectedRouteIndex)
                  Polyline(
                    polylineId: PolylineId('rider_route_$i'),
                    points: _viewModel.routes[i].polylinePoints,
                    color: const Color(0xFF94A3B8).withValues(alpha: 0.65),
                    width: 7,
                    jointType: JointType.round,
                    startCap: Cap.roundCap,
                    endCap: Cap.roundCap,
                    geodesic: false,
                    zIndex: -1,
                  ),
              if (_viewModel.selectedRoute != null) ...[
                Polyline(
                  polylineId: PolylineId(
                    'rider_route_${_viewModel.selectedRouteIndex}_casing',
                  ),
                  points: _viewModel.selectedRoute!.polylinePoints,
                  color: AppTheme.darkNavy,
                  width: casingWidth,
                  jointType: JointType.round,
                  startCap: Cap.roundCap,
                  endCap: Cap.roundCap,
                  geodesic: false,
                  zIndex: 0,
                ),
                Polyline(
                  polylineId: PolylineId(
                    'rider_route_${_viewModel.selectedRouteIndex}_fill',
                  ),
                  points: _viewModel.selectedRoute!.polylinePoints,
                  color: AppTheme.accentCyan,
                  width: fillWidth,
                  jointType: JointType.round,
                  startCap: Cap.roundCap,
                  endCap: Cap.roundCap,
                  geodesic: false,
                  zIndex: 1,
                ),
                ...TrafficInterval.segment(
                  _viewModel.selectedRoute!.polylinePoints,
                  _viewModel.selectedRoute!.trafficIntervals,
                ).asMap().entries.map((entry) {
                  final interval = entry.value.interval;
                  return Polyline(
                    polylineId: PolylineId(
                      'rider_route_${_viewModel.selectedRouteIndex}_traffic_${entry.key}',
                    ),
                    points: entry.value.points,
                    color: _trafficColour(interval),
                    width: fillWidth,
                    jointType: JointType.round,
                    startCap: Cap.roundCap,
                    endCap: Cap.roundCap,
                    geodesic: false,
                    zIndex: 2,
                  );
                }),
              ],
            ] else if (_viewModel.routePolyline.isNotEmpty) ...[
              Polyline(
                polylineId: const PolylineId(
                  'rider_preview_route_casing',
                ),
                points: _viewModel.routePolyline,
                color: AppTheme.darkNavy,
                width: casingWidth,
                jointType: JointType.round,
                startCap: Cap.roundCap,
                endCap: Cap.roundCap,
                geodesic: false,
                zIndex: 0,
              ),
              Polyline(
                polylineId: const PolylineId(
                  'rider_preview_route_fill',
                ),
                points: _viewModel.routePolyline,
                color: AppTheme.accentCyan,
                width: fillWidth,
                jointType: JointType.round,
                startCap: Cap.roundCap,
                endCap: Cap.roundCap,
                geodesic: false,
                zIndex: 1,
              ),
              ...TrafficInterval.segment(
                _viewModel.routePolyline,
                _viewModel.routeTraffic,
              ).asMap().entries.map((entry) {
                final interval = entry.value.interval;
                return Polyline(
                  polylineId: PolylineId(
                    'rider_preview_traffic_${entry.key}',
                  ),
                  points: entry.value.points,
                  color: _trafficColour(interval),
                  width: fillWidth,
                  jointType: JointType.round,
                  startCap: Cap.roundCap,
                  endCap: Cap.roundCap,
                  geodesic: false,
                  zIndex: 2,
                );
              }),
            ],
          ] else if (currentRide != null) ...[
            ...() {
              final activePoints = (_viewModel.selectedRoute?.polylinePoints.isNotEmpty == true)
                  ? _viewModel.selectedRoute!.polylinePoints
                  : [
                      if (driverTelemetry != null && !driverTelemetry.isStale)
                        LatLng(
                          driverTelemetry.latitude,
                          driverTelemetry.longitude,
                        )
                      else
                        LatLng(
                          currentRide.pickup.latitude,
                          currentRide.pickup.longitude,
                        ),
                      LatLng(
                        currentRide.pickup.latitude,
                        currentRide.pickup.longitude,
                      ),
                      LatLng(
                        currentRide.dropoff.latitude,
                        currentRide.dropoff.longitude,
                      ),
                    ];
              final intervals = _viewModel.selectedRoute?.trafficIntervals ??
                  const <TrafficInterval>[];

              return [
                Polyline(
                  polylineId: const PolylineId('rider_active_route_casing'),
                  points: activePoints,
                  color: AppTheme.darkNavy,
                  width: casingWidth,
                  jointType: JointType.round,
                  startCap: Cap.roundCap,
                  endCap: Cap.roundCap,
                  geodesic: false,
                  zIndex: 0,
                ),
                Polyline(
                  polylineId: const PolylineId('rider_active_route_fill'),
                  points: activePoints,
                  color: AppTheme.accentCyan,
                  width: fillWidth,
                  jointType: JointType.round,
                  startCap: Cap.roundCap,
                  endCap: Cap.roundCap,
                  geodesic: false,
                  zIndex: 1,
                ),
                if (_showTraffic && intervals.isNotEmpty)
                  ...TrafficInterval.segment(
                    activePoints,
                    intervals,
                  ).asMap().entries.map((entry) {
                    final interval = entry.value.interval;
                    return Polyline(
                      polylineId: PolylineId(
                        'rider_active_route_traffic_${entry.key}',
                      ),
                      points: entry.value.points,
                      color: _trafficColour(interval),
                      width: fillWidth,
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
        };

        for (final p in polylines) {
          debugPrint(
            '[POLY-DEBUG] id=${p.polylineId.value} width=${p.width} points=${p.points.length}',
          );
        }

        final screenHeight = MediaQuery.sizeOf(context).height;
        final mediaPadding = MediaQuery.paddingOf(context);
        final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
        final isPinning = _isPinningOnMap || _viewModel.isPinMode;
        final isNavigating = currentRide != null;

        if (currentRide == null) {
          _lastRiderNavRideKey = null;
        } else if (currentRide.status == RideStatus.accepted &&
            _lastRiderNavRideKey != '${currentRide.id}_accepted') {
          _lastRiderNavRideKey = '${currentRide.id}_accepted';
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Matched with Captain! Starting navigation...'),
                backgroundColor: AppTheme.emeraldGreen,
                duration: Duration(seconds: 2),
              ),
            );
            final hasPassengerGps =
                locProv.latitude != 0.0 || locProv.longitude != 0.0;
            final navLat = hasPassengerGps
                ? locProv.latitude
                : currentRide.pickup.latitude;
            final navLng = hasPassengerGps
                ? locProv.longitude
                : currentRide.pickup.longitude;
            _mapController?.followNavigation(
              target: LatLng(navLat, navLng),
              bearing: locProv.heading,
              zoom: 17.5,
              tilt: 48.0,
            );
          });
        }
        final double effectiveBottomHeight;
        if (isPinning) {
          effectiveBottomHeight =
              _pinningBarHeight > 0 ? _pinningBarHeight : 140.0;
        } else if (currentRide != null || _viewModel.dropoffLocation != null) {
          effectiveBottomHeight =
              _bottomSheetHeight > 0 ? _bottomSheetHeight : 84.0;
        } else if (_selectedPoi != null) {
          effectiveBottomHeight =
              _poiCardHeight > 0 ? _poiCardHeight + 16.0 : 185.0;
        } else {
          effectiveBottomHeight = 0.0;
        }
        final rightFabStackHeight = _userMovedMap ? 128.0 : 74.0;

        return Scaffold(
          body: Stack(
            children: [
                GoogleMapView(
                  initialCenter: LatLng(locProv.latitude, locProv.longitude),
                  initialZoom: 15,
                  showCenterPin: false,
                  mapPadding: EdgeInsets.only(
                    top: currentRide != null
                        ? NativeMapController.computeDrivingTopPadding(
                            screenHeight: MediaQuery.sizeOf(context).height,
                            bottomPadding:
                                _bottomSheetHeight > 0 ? _bottomSheetHeight + 16 : 120.0,
                          )
                        : 0.0,
                    bottom: _bottomSheetHeight > 0 ? _bottomSheetHeight + 16 : 0,
                  ),
                  onCameraMoveStarted: (isGesture) {
                    if (isGesture &&
                        !_userMovedMap &&
                        !_isPinningOnMap &&
                        !_viewModel.isPinMode) {
                      setState(() => _userMovedMap = true);
                    }
                  },
                  semanticsLabel: (_isPinningOnMap || _viewModel.isPinMode)
                      ? 'Map with a pin at the centre. Drag to choose a location.'
                      : (currentRide != null
                            ? 'Live map of your trip. Status: ${currentRide.status.displayName}.'
                            : 'Map of your area. Choose a pickup and destination to see a route.'),
                  mode: (_isPinningOnMap || _viewModel.isPinMode)
                      ? MapMode.pinPicker
                      : (currentRide != null
                            ? MapMode.liveTracking
                            : MapMode.viewOnly),
                  darkMode: true,
                  showTraffic: _showTraffic,
                  onPoiTap: (poi) => _handlePoiTap(poi, rideProv),
                  onControllerCreated: (controller) {
                    _mapController = controller;
                    if (locProv.hasRealFix && !_userMovedMap && _viewModel.pickupLocation == null) {
                      controller.animateCamera(
                        CameraUpdate.newLatLngZoom(
                          LatLng(locProv.latitude, locProv.longitude),
                          15.5,
                        ),
                      );
                    }
                  },
                  onCameraMove: (target) {
                    _mapCenterLocation = target;
                    if ((_isPinningOnMap || _viewModel.isPinMode) && _pinnedAddress != 'Locating...') {
                      setState(() {
                        _pinnedAddress = 'Locating...';
                      });
                    }
                  },
                  onPinChanged: (coords) {
                    _mapCenterLocation = coords;
                    if (_pinnedAddress != 'Locating...') {
                      _pinnedAddress = 'Locating...';
                    }
                    _viewModel.updatePinnedCoordinates(
                      coords.latitude,
                      coords.longitude,
                    );
                  },
                  onCameraIdle: (coords) {
                    _mapCenterLocation = coords;
                    _cameraIdleDebounce?.cancel();
                    final seq = ++_pinReverseGeocodeSeq;
                    _cameraIdleDebounce = Timer(const Duration(milliseconds: 400), () async {
                      if (!mounted) return;
                      try {
                        final address = await MapService.instance.reverseGeocode(
                          coords.latitude,
                          coords.longitude,
                        );
                        if (!mounted || seq != _pinReverseGeocodeSeq) return;
                        setState(() {
                          _pinnedAddress = address;
                        });
                      } catch (e) {
                        debugPrint('[RiderHome] reverseGeocode error: $e');
                        if (mounted && seq == _pinReverseGeocodeSeq) {
                          setState(() {
                            _pinnedAddress = CoordinateParser.formatOfflineGeotag(
                              coords.latitude,
                              coords.longitude,
                            );
                          });
                        }
                      }
                    });
                    _viewModel.updatePinnedCoordinates(
                      coords.latitude,
                      coords.longitude,
                    );
                  },
                  markers: () {
                    final isPinning = _isPinningOnMap || _viewModel.isPinMode;
                    final isEditingPickup = _isPinningOnMap
                        ? !_isPinningDestination
                        : _viewModel.isPinningPickup;
                    final hidePickup = isPinning && isEditingPickup;
                    final hideDropoff = isPinning && !isEditingPickup;

                    final activePickup = currentRide?.pickup ?? _viewModel.pickupLocation;
                    final pickupNearUser = activePickup != null &&
                        locProv.hasRealFix &&
                        GeohashUtil.distanceKm(
                              activePickup.latitude,
                              activePickup.longitude,
                              locProv.latitude,
                              locProv.longitude,
                            ) *
                                1000.0 <
                            15.0;

                    return <Marker>{
                      if (locProv.hasRealFix && !pickupNearUser)
                        MapMarkers.locationPuck(
                          pos: LatLng(locProv.latitude, locProv.longitude),
                          heading: locProv.heading,
                          id: 'user_location',
                          zIndexInt: 100,
                        ),
                      if (currentRide == null &&
                          _viewModel.dropoffLocation != null &&
                          _viewModel.pickupLocation != null) ...[
                        if (!hidePickup)
                          MapMarkers.originDot(
                            LatLng(
                              _viewModel.pickupLocation!.latitude,
                              _viewModel.pickupLocation!.longitude,
                            ),
                            id: 'route_origin_dot',
                            zIndexInt: 80,
                          ),
                        if (!hideDropoff)
                          MapMarkers.dropoff(
                            LatLng(
                              _viewModel.dropoffLocation!.latitude,
                              _viewModel.dropoffLocation!.longitude,
                            ),
                            id: 'search_dropoff',
                            zIndexInt: 80,
                          ),
                      ] else ...[
                        if (currentRide == null &&
                            _viewModel.pickupLocation != null &&
                            !hidePickup)
                          MapMarkers.pickup(
                            LatLng(
                              _viewModel.pickupLocation!.latitude,
                              _viewModel.pickupLocation!.longitude,
                            ),
                            id: 'search_pickup',
                            zIndexInt: 80,
                          ),
                        if (currentRide == null &&
                            _viewModel.dropoffLocation != null &&
                            !hideDropoff)
                          MapMarkers.dropoff(
                            LatLng(
                              _viewModel.dropoffLocation!.latitude,
                              _viewModel.dropoffLocation!.longitude,
                            ),
                            id: 'search_dropoff',
                            zIndexInt: 80,
                          ),
                      ],
                      if (currentRide == null)
                        for (var i = 0; i < _viewModel.transitStops.length; i++)
                          MapMarkers.transitStop(
                            LatLng(
                              _viewModel.transitStops[i].latitude,
                              _viewModel.transitStops[i].longitude,
                            ),
                            stopNumber: i + 1,
                            id: 'transit_stop_$i',
                            address: _viewModel.transitStops[i].address,
                            zIndexInt: 75,
                          ),
                      if (currentRide != null) ...[
                        MapMarkers.pickup(
                          LatLng(
                            currentRide.pickup.latitude,
                            currentRide.pickup.longitude,
                          ),
                          id: 'ride_pickup',
                          zIndexInt: 80,
                        ),
                        for (var i = 0; i < currentRide.stops.length; i++)
                          MapMarkers.transitStop(
                            LatLng(
                              currentRide.stops[i].location.latitude,
                              currentRide.stops[i].location.longitude,
                            ),
                            stopNumber: i + 1,
                            id: 'ride_stop_$i',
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
                          id: 'ride_dropoff',
                          zIndexInt: 80,
                        ),
                        if (driverTelemetry != null && !driverTelemetry.isStale)
                          MapMarkers.driver(
                            driverId: currentRide.driverId ?? 'driver',
                            pos: LatLng(
                              driverTelemetry.latitude,
                              driverTelemetry.longitude,
                            ),
                            heading: driverTelemetry.heading,
                            zIndexInt: 50,
                          ),
                      ],
                    };
                  }(),
                  polylines: polylines,
                ),

              // 1c. Live Navigation HUD for Rider
              if (currentRide != null &&
                  (currentRide.status == RideStatus.accepted ||
                      currentRide.status == RideStatus.driverArrived ||
                      currentRide.status == RideStatus.inProgress)) ...[
                () {
                  final activeRoute = _viewModel.selectedRoute;
                  final isEnRouteToDropoff =
                      currentRide.status == RideStatus.inProgress;
                  final targetName = isEnRouteToDropoff
                      ? currentRide.dropoff.address
                      : currentRide.pickup.address;

                  final driverSpeedKmh =
                      (driverTelemetry != null && !driverTelemetry.isStale)
                          ? (driverTelemetry.speed * 3.6).clamp(0.0, 160.0)
                          : 0.0;

                  final hasPassengerGps =
                      locProv.latitude != 0.0 || locProv.longitude != 0.0;
                  final anchorLat = hasPassengerGps
                      ? locProv.latitude
                      : (driverTelemetry != null && !driverTelemetry.isStale
                          ? driverTelemetry.latitude
                          : currentRide.pickup.latitude);
                  final anchorLng = hasPassengerGps
                      ? locProv.longitude
                      : (driverTelemetry != null && !driverTelemetry.isStale
                          ? driverTelemetry.longitude
                          : currentRide.pickup.longitude);
                  final anchorHeading = hasPassengerGps
                      ? locProv.heading
                      : (driverTelemetry?.heading ?? 0.0);

                  return RepaintBoundary(
                    child: LiveNavigationHud(
                    isDriver: false,
                    activeRoute: activeRoute,
                    currentVehicleLocation: LatLng(anchorLat, anchorLng),
                    currentSpeedKmh: driverSpeedKmh,
                    heading: anchorHeading,
                    destinationAddress: targetName,
                    remainingDistanceKm: (!isEnRouteToDropoff && approachDistanceKm != null)
                        ? approachDistanceKm
                        : (activeRoute?.distanceKm ?? 2.5),
                    remainingDurationMin: (!isEnRouteToDropoff && approachDurationMin != null)
                        ? approachDurationMin
                        : (activeRoute?.durationMin ?? 6.0),
                    isMapPanned: _userMovedMap,
                    is3DMode: _is3DNavigationMode,
                    isTrafficLayerActive: _showTraffic,
                    onRecenter: () {
                      setState(() => _userMovedMap = false);
                      if (_is3DNavigationMode) {
                        final bottomPad = _bottomSheetHeight > 0 ? _bottomSheetHeight + 16 : 120.0;
                        _mapController?.followNavigation(
                          target: LatLng(anchorLat, anchorLng),
                          bearing: anchorHeading,
                          zoom: 17.5,
                          tilt: 48.0,
                          topPadding: NativeMapController.computeDrivingTopPadding(
                            screenHeight: MediaQuery.sizeOf(context).height,
                            bottomPadding: bottomPad,
                          ),
                          bottomPadding: bottomPad,
                          force: true,
                        );
                      } else {
                        _mapController?.animateCamera(
                          CameraUpdate.newCameraPosition(
                            CameraPosition(
                              target: LatLng(anchorLat, anchorLng),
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
                        final bottomPad = _bottomSheetHeight > 0 ? _bottomSheetHeight + 16 : 120.0;
                        _mapController?.followNavigation(
                          target: LatLng(anchorLat, anchorLng),
                          bearing: anchorHeading,
                          zoom: 17.5,
                          tilt: 48.0,
                          topPadding: NativeMapController.computeDrivingTopPadding(
                            screenHeight: MediaQuery.sizeOf(context).height,
                            bottomPadding: bottomPad,
                          ),
                          bottomPadding: bottomPad,
                          force: true,
                        );
                      } else {
                        _mapController?.animateCamera(
                          CameraUpdate.newCameraPosition(
                            CameraPosition(
                              target: LatLng(anchorLat, anchorLng),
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
                if (currentRide.driverId != null &&
                    currentRide.driverId!.isNotEmpty)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          layout.horizontalPadding,
                          layout.scale(72),
                          layout.horizontalPadding,
                          0,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: layout.maxCardWidth,
                          ),
                          child: CounterpartyPresenceBanner(
                            counterpartyUid: currentRide.driverId!,
                            counterpartyLabel: 'Captain',
                            onCancelPressed: () => _showCancelRideSheet(
                              context,
                              currentRide,
                              rideProv,
                              layout,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],

              if (currentRide == null && !_isPinningOnMap && !_viewModel.isPinMode)
                SafeArea(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: layout.maxCardWidth,
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: layout.horizontalPadding,
                          vertical: layout.scale(8),
                        ),
                        child: MeasureSize(
                          onChange: (size) {
                            if ((_topHeaderHeight - size.height).abs() > 1.0 &&
                                mounted) {
                              setState(() => _topHeaderHeight = size.height);
                            }
                          },
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _buildAddressCard(layout),
                              if (locProv.isApproximateOnly) ...[
                                SizedBox(height: layout.scale(6)),
                                _buildApproximateLocationBanner(layout),
                              ],
                              if (_waitingForGps) ...[
                                SizedBox(height: layout.scale(6)),
                                _buildGpsBanner(layout),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              if (_isPinningOnMap || _viewModel.isPinMode) ...[
                // Centered Pin Pointer that stays anchored while map drags beneath it
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          // Ground contact target ring / shadow pulse at dead center
                          Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.25),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: ((_isPinningOnMap
                                            ? !_isPinningDestination
                                            : _viewModel.isPinningPickup)
                                        ? AppTheme.emeraldGreen
                                        : AppTheme.sunsetCoral)
                                    .withValues(alpha: 0.8),
                                width: 2,
                              ),
                            ),
                          ),
                          // Pin Needle & Mode Pill anchored above center
                          Padding(
                            padding: const EdgeInsets.only(bottom: 36.0),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildPinPickerTooltip(layout),
                                const SizedBox(height: 2),
                                Icon(
                                  Icons.location_pin,
                                  size: 46,
                                  color: (_isPinningOnMap
                                          ? !_isPinningDestination
                                          : _viewModel.isPinningPickup)
                                      ? AppTheme.emeraldGreen
                                      : AppTheme.sunsetCoral,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Dedicated Top Bar for Pin Picker Mode
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    child: _buildPinPickerTopBar(layout),
                  ),
                ),
                // Dedicated Bottom Sheet for Pin Picker Mode
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    child: MeasureSize(
                      onChange: (size) {
                        if ((_pinningBarHeight - size.height).abs() > 2.0 &&
                            mounted) {
                          setState(() => _pinningBarHeight = size.height);
                        }
                      },
                      child: _buildPinPickerBottomBar(layout, locProv),
                    ),
                  ),
                ),
              ],

              if (currentRide != null &&
                  currentRide.status == RideStatus.requested)
                Positioned(
                  top: _topHeaderHeight > 0 ? _topHeaderHeight + 12 : 96,
                  left: 16,
                  right: 16,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryNavy.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: AppTheme.accentCyan.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.local_offer_rounded,
                            size: 15,
                            color: AppTheme.accentCyan,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            rideProv.currentRideOffers.isNotEmpty
                                ? '${rideProv.currentRideOffers.length} Live Bid(s) • ${currentRide.viewedDriverCount} Viewed • Open Live Bids'
                                : 'Live Bids Active • ${currentRide.viewedDriverCount} Viewed',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              if (!_isPinningOnMap &&
                  !_viewModel.isPinMode &&
                  ((currentRide == null && _viewModel.dropoffLocation != null) ||
                      (currentRide != null &&
                          currentRide.status != RideStatus.requested)))
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: currentRide == null
                      ? _buildFareProposalSheet(
                          layout,
                          rideProv,
                          authProv,
                          driverProv,
                        )
                      : _buildActiveRideSheet(
                          layout: layout,
                          ride: currentRide,
                          offers: rideProv.activeOffers
                              .where(
                                (o) =>
                                    o.driverId.isEmpty ||
                                    o.driverId != authProv.currentUser.id,
                              )
                              .toList(),
                          rideProv: rideProv,
                          safetyProv: safetyProv,
                          authProv: authProv,
                          locProv: locProv,
                        ),
                ),

              if (!_isPinningOnMap &&
                  !_viewModel.isPinMode &&
                  currentRide == null &&
                  _selectedPoi != null)
                _buildPoiSelectionCard(layout, locProv),

              AdaptiveAskAiButton(
                screenHeight: screenHeight,
                topHeaderHeight: _topHeaderHeight,
                bottomCardHeight: effectiveBottomHeight,
                bottomAdInset: _bottomAdHeight,
                keyboardInset: keyboardInset,
                safeTop: mediaPadding.top,
                safeBottom: mediaPadding.bottom,
                rightStackReservedHeight: rightFabStackHeight,
                isPinningOnMap: isPinning,
                isNavigating: isNavigating,
                onPressed: () async {
                  final allowed = await AiConsentDialog.ensureConsent(context);
                  if (!allowed || !context.mounted) return;
                  Navigator.of(context).pushNamed('/ai-chat');
                },
              ),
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
                    child: const InScaffoldErrorLogBanner.global(),
                  ),
                ),
              ),

              // Subtle AdMob Banner is rendered only inside DriverKhataSheet and post-ride
              // interstitials so RiderHomeScreen never stacks two concurrent Android
              // PlatformViews (Google Maps + AdMob WebView) at the same time on Mali GPUs.

              CustomConsumer<SafetyCheckProvider>(
                builder: (context, safetyCheck, _) {
                  if (!safetyCheck.isSafetyActive ||
                      safetyCheck.message == null) {
                    return const SizedBox.shrink();
                  }
                  return SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: layout.maxCardWidth,
                        ),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: layout.horizontalPadding,
                            vertical: layout.scale(8),
                          ),
                          child: SafetyCheckOverlay(
                            rideId:
                                safetyCheck.rideId ??
                                (currentRide?.id ?? 'active_ride'),
                            flagType: safetyCheck.flagType ?? 'SAFETY_CHECK',
                            message: safetyCheck.message!,
                            onDismiss: () => safetyCheck.dismissCheck(),
                            onNeedHelp: () async {
                              safetyCheck.triggerEmergencySos();

                              final ride = currentRide;
                              final result = await _viewModel.dispatchSos(
                                safetyProv: safetyProv,
                                rideId: ride?.id ?? '',
                                userId: authProv.currentUser.id,
                                latitude: locProv.latitude,
                                longitude: locProv.longitude,
                              );

                              if (!context.mounted) return;

                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    result.reachedAnyone
                                        ? 'Emergency alert sent. ${result.message}'
                                        : 'Alert raised on this device, but we could not '
                                              'reach anyone. Call emergency services directly.',
                                  ),
                                  backgroundColor: result.reachedAnyone
                                      ? AppTheme.emeraldGreen
                                      : AppTheme.sunsetCoral,
                                  duration: const Duration(seconds: 6),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
          floatingActionButton: Builder(
            builder: (context) {
              final hasActiveBottomSheet = effectiveBottomHeight > 0;
              final sheetOffset =
                  hasActiveBottomSheet ? effectiveBottomHeight + 12.0 : 0.0;
              return Padding(
                padding: EdgeInsets.only(bottom: sheetOffset),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.end,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (_userMovedMap) ...[
                FloatingActionButton.small(
                  heroTag: 'my_location_btn',
                  backgroundColor: AppTheme.primaryNavy,
                  foregroundColor: AppTheme.accentCyan,
                  child: const Icon(Icons.my_location, size: 20),
                  onPressed: () async {
                    setState(() {
                      _userMovedMap = false;
                    });
                    if (_viewModel.selectedRoute != null) {
                      _fitSelectedRoute();
                    } else {
                      final loc =
                          CustomChangeNotifierProvider.read<LocationProvider>(
                            context,
                          );
                      if (!loc.hasRealFix) {
                        await PermissionDisclosures.ensureForegroundLocation(
                          context,
                        );
                        if (!mounted) return;
                      }
                      _userCustomPickup = false;
                      if (loc.hasRealFix) {
                        _viewModel.initializeFromCoordinates(
                          loc.latitude,
                          loc.longitude,
                        );
                        if (_mapController != null) {
                          _mapController!.animateCamera(
                            CameraUpdate.newLatLngZoom(
                              LatLng(loc.latitude, loc.longitude),
                              15.5,
                            ),
                          );
                        }
                      } else {
                        setState(() => _waitingForGps = true);
                        loc.waitForFirstFix(timeout: const Duration(seconds: 5)).then((fix) {
                          if (!mounted) return;
                          setState(() => _waitingForGps = false);
                          if (fix != null) {
                            _viewModel.initializeFromCoordinates(
                              fix.latitude,
                              fix.longitude,
                            );
                            _mapController?.animateCamera(
                              CameraUpdate.newLatLngZoom(
                                LatLng(fix.latitude, fix.longitude),
                                15.5,
                              ),
                            );
                          }
                        });
                      }
                    }
                  },
                ),
                if (!hasActiveBottomSheet) const SizedBox(height: 12),
              ],
              if (!hasActiveBottomSheet)
                FloatingActionButton.small(
                  heroTag: 'ride_history_btn',
                  tooltip: 'My Trips',
                  backgroundColor: AppTheme.primaryNavy,
                  foregroundColor: AppTheme.accentCyan,
                  child: const Icon(Icons.history_rounded, size: 20),
                  onPressed: () => Navigator.of(context).pushNamed('/history'),
                ),
            ],
          ),
              );
            },
          ),
        );
      },
    );
  }

  static Color _trafficColour(TrafficInterval? interval) {
    if (interval == null) return AppTheme.accentCyan;
    if (interval.isJam) return AppTheme.sunsetCoral;
    if (interval.isSlow) return AppTheme.amberWarning;
    return AppTheme.accentCyan;
  }

  Widget _buildRouteSelector(ResponsiveLayoutHelper layout) {
    if (_viewModel.routes.length <= 1) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: List.generate(_viewModel.routes.length, (i) {
          final route = _viewModel.routes[i];
          final isSelected = i == _viewModel.selectedRouteIndex;

          final labelText = route.labels.isNotEmpty
              ? route.labels.map((l) {
                  switch (l.toUpperCase()) {
                    case 'CHEAPEST':
                      return 'Cheapest';
                    case 'FASTEST':
                      return 'Fastest';
                    case 'BEST_DRIVER':
                      return 'Best for Driver';
                    default:
                      return l;
                  }
                }).join(' · ')
              : 'Alternative';

          final distText = route.distanceKm % 1 == 0
              ? route.distanceKm.toInt().toString()
              : route.distanceKm.toStringAsFixed(1);
          final fareText = route.economics.riderFare % 1 == 0
              ? route.economics.riderFare.toInt().toString()
              : route.economics.riderFare.toStringAsFixed(0);
          final line2Text =
              '$distText km · ${route.durationMin.round()} min · PKR $fareText';

          final Color buttonBg = isSelected
              ? AppTheme.primaryBlue
              : (isDark ? c.surfaceRaised : const Color(0xFFF1F5F9));

          final isBgDark =
              ThemeData.estimateBrightnessForColor(buttonBg) == Brightness.dark;

          final Color titleColor = isSelected
              ? Colors.white
              : (isBgDark ? c.textPrimary : const Color(0xFF0F172A));

          final Color subtitleColor = isSelected
              ? Colors.white.withValues(alpha: 0.9)
              : (isBgDark ? c.textSecondary : const Color(0xFF475569));

          final Color borderColor = isSelected
              ? (isDark ? AppTheme.accentCyan : AppTheme.primaryBlue)
              : c.border;

          return Padding(
            padding: EdgeInsets.only(
              right: i < _viewModel.routes.length - 1 ? 8.0 : 0,
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _viewModel.selectRoute(i),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: buttonBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: borderColor,
                      width: isSelected ? 2.0 : 1.2,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: AppTheme.primaryBlue.withValues(alpha: 0.35),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ]
                        : null,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        labelText,
                        style: TextStyle(
                          fontSize: layout.fontSize(12),
                          fontWeight: FontWeight.bold,
                          color: titleColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        line2Text,
                        style: TextStyle(
                          fontSize: layout.fontSize(11),
                          fontWeight: FontWeight.w500,
                          color: subtitleColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildGpsBanner(ResponsiveLayoutHelper layout) {
    final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
    final isStalled = locProv.isGpsStalled;

    return GlassContainer(
      borderRadius: 16,
      blur: 14,
      padding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 10,
      ),
      child: Row(
        children: [
          if (!isStalled)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppTheme.accentCyan,
              ),
            )
          else
            const Icon(
              Icons.warning_amber_rounded,
              color: AppTheme.amberWarning,
              size: 20,
            ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              isStalled
                  ? 'GPS signal slow to lock…'
                  : 'Finding your location…',
              style: TextStyle(
                color: AppColors.of(context).textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (isStalled) ...[
            const SizedBox(width: 8),
            InkWell(
              onTap: () {
                locProv.checkAndPromptOemFixIfNeeded(context);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppTheme.accentCyan.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.accentCyan.withValues(alpha: 0.3)),
                ),
                child: const Text(
                  'Optimize',
                  style: TextStyle(
                    color: AppTheme.accentCyan,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildApproximateLocationBanner(ResponsiveLayoutHelper layout) {
    final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
    return GlassContainer(
      borderRadius: 16,
      blur: 14,
      padding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 10,
      ),
      child: Row(
        children: [
          const Icon(
            Icons.location_searching_rounded,
            color: AppTheme.accentCyan,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Approximate location enabled. Turn on Precise for exact pickup pin.',
              style: TextStyle(
                color: AppColors.of(context).textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            onTap: () async {
              await locProv.requestPermission();
              await locProv.refreshDiagnostics();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.accentCyan,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                'Precise',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAddressCard(ResponsiveLayoutHelper layout) {
    if (_isTopCardMinimized) {
      return GestureDetector(
        onTap: () => setState(() => _isTopCardMinimized = false),
        onVerticalDragEnd: (details) {
          if (details.primaryVelocity != null &&
              details.primaryVelocity! > 100) {
            setState(() => _isTopCardMinimized = false);
          }
        },
        child: GlassContainer(
          borderRadius: 20,
          blur: 18,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.search, color: AppTheme.primaryBlue, size: 20),
              const SizedBox(width: 8),
              Text(
                'Tap to expand search',
                style: TextStyle(
                  color: AppColors.of(context).textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      onVerticalDragEnd: (details) {
        if (details.primaryVelocity != null &&
            details.primaryVelocity! < -100) {
          setState(() => _isTopCardMinimized = true);
        }
      },
      child: StaggeredEntryWidget(
        index: 0,
        duration: const Duration(milliseconds: 400),
        child: GlassContainer(
          borderRadius: 20,
          blur: 18,
          padding: EdgeInsets.all(layout.scale(14)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade400,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Container(
                key: const Key('booking_mode_toggle'),
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: AppColors.of(context).surfaceRaised,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() => _viewModel.setBookingType('ride')),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          decoration: BoxDecoration(
                            color: !_viewModel.isCargoMode
                                ? AppTheme.primaryBlue
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.directions_car_rounded,
                                size: 15,
                                color: !_viewModel.isCargoMode
                                    ? Colors.white
                                    : AppColors.of(context).textSecondary,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  'Ride',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: layout.fontSize(12),
                                    fontWeight: FontWeight.w700,
                                    color: !_viewModel.isCargoMode
                                        ? Colors.white
                                        : AppColors.of(context).textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() => _viewModel.setBookingType('cargo')),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          decoration: BoxDecoration(
                            color: _viewModel.isCargoMode
                                ? AppTheme.amberWarning
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.local_shipping_rounded,
                                size: 15,
                                color: _viewModel.isCargoMode
                                    ? Colors.black
                                    : AppColors.of(context).textSecondary,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  'Cargo ≤ 20 kg',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: layout.fontSize(12),
                                    fontWeight: FontWeight.w800,
                                    color: _viewModel.isCargoMode
                                        ? Colors.black
                                        : AppColors.of(context).textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Row(
                children: [
                  const Icon(
                    Icons.radio_button_checked,
                    color: AppTheme.emeraldGreen,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: InkWell(
                      onTap: () => _openAddressSearch(isPickup: true),
                      child: IgnorePointer(
                        child: TextField(
                          controller: _viewModel.pickupController,
                          minLines: 1,
                          maxLines: 2,
                          style: TextStyle(
                            color: AppColors.of(context).textPrimary,
                            fontSize: layout.fontSize(14),
                            fontWeight: FontWeight.w600,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Pickup Location',
                            hintStyle: TextStyle(
                              color: AppColors.of(context).textMuted,
                              fontSize: layout.fontSize(14),
                            ),
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(vertical: 6),
                          ),
                        ),
                      ),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      visualDensity: VisualDensity.compact,
                      foregroundColor: AppTheme.emeraldGreen,
                    ),
                    icon: const Icon(Icons.pin_drop_rounded, size: 16),
                    label: const Text(
                      'Map',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => _startPinPicking(isPickup: true),
                  ),
                ],
              ),
              const Divider(height: 12),
              if (_viewModel.transitStops.isNotEmpty) ...[
                for (var i = 0; i < _viewModel.transitStops.length; i++) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Container(
                          width: 20,
                          height: 20,
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                            color: AppTheme.amberWarning,
                            shape: BoxShape.circle,
                          ),
                          child: Text(
                            '${i + 1}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: InkWell(
                            onTap: () => _openStopSearch(editIndex: i),
                            child: Text(
                              _viewModel.transitStops[i].address,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.of(context).textPrimary,
                                fontSize: layout.fontSize(13),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        if (i > 0)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                            tooltip: 'Move stop up',
                            icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                            onPressed: () => _viewModel.reorderTransitStops(i, i - 1),
                          ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                          tooltip: 'Remove stop',
                          icon: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: AppColors.of(context).textMuted,
                          ),
                          onPressed: () => _viewModel.removeTransitStop(i),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 8),
                ],
              ],
              Row(
                children: [
                  const Icon(
                    Icons.location_on,
                    color: AppTheme.sunsetCoral,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: InkWell(
                      onTap: () => _openAddressSearch(isPickup: false),
                      child: IgnorePointer(
                        child: TextField(
                          controller: _viewModel.dropoffController,
                          minLines: 1,
                          maxLines: 2,
                          style: TextStyle(
                            color: AppColors.of(context).textPrimary,
                            fontSize: layout.fontSize(14),
                            fontWeight: FontWeight.w600,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Where to? (Destination)',
                            hintStyle: TextStyle(
                              color: AppColors.of(context).textMuted,
                              fontSize: layout.fontSize(14),
                            ),
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(vertical: 6),
                          ),
                        ),
                      ),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      visualDensity: VisualDensity.compact,
                      foregroundColor: AppTheme.sunsetCoral,
                    ),
                    icon: const Icon(Icons.pin_drop_rounded, size: 16),
                    label: const Text(
                      'Map',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => _startPinPicking(isPickup: false),
                  ),
                ],
              ),
              _buildRoutineCommuteBanner(layout),
              Builder(
                builder: (context) {
                  final uid = CustomChangeNotifierProvider.of<AuthProvider>(context).currentUser.id;
                  final prefs = PassengerPreferencesService.instance.preferencesFor(uid);
                  return Padding(
                    key: const Key('saved_places_chips_row'),
                    padding: const EdgeInsets.only(top: 6),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final label in const ['Home', 'Work', 'Shop'])
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ActionChip(
                                visualDensity: VisualDensity.compact,
                                avatar: Icon(
                                  label == 'Home'
                                      ? Icons.home_rounded
                                      : label == 'Work'
                                          ? Icons.work_rounded
                                          : Icons.storefront_rounded,
                                  size: 14,
                                  color: AppTheme.accentCyan,
                                ),
                                label: Text(
                                  label,
                                  style: TextStyle(
                                    fontSize: layout.fontSize(11),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                onPressed: () {
                                  final match = prefs.savedPlaces
                                      .where((p) => p.label == label)
                                      .toList();
                                  if (match.isNotEmpty) {
                                    _viewModel.applySavedPlace(match.first);
                                  } else if (_viewModel.dropoffLocation != null) {
                                    final d = _viewModel.dropoffLocation!;
                                    PassengerPreferencesService.instance.savePlace(
                                      uid,
                                      SavedPlace(
                                        id: 'place_${label.toLowerCase()}',
                                        label: label,
                                        address: d.address,
                                        lat: d.latitude,
                                        lng: d.longitude,
                                      ),
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('Saved "$label": ${d.address}')),
                                    );
                                  } else {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Pick a destination first, then tap "$label" to save it.'),
                                      ),
                                    );
                                  }
                                },
                              ),
                            ),
                          ActionChip(
                            key: const Key('save_place_chip'),
                            visualDensity: VisualDensity.compact,
                            avatar: const Icon(
                              Icons.add_location_alt_rounded,
                              size: 14,
                              color: AppTheme.emeraldGreen,
                            ),
                            label: Text(
                              '+ Save Place',
                              style: TextStyle(
                                fontSize: layout.fontSize(11),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onPressed: () {
                              final d = _viewModel.dropoffLocation;
                              if (d == null) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Select a destination first to save it as a place.'),
                                  ),
                                );
                                return;
                              }
                              PassengerPreferencesService.instance.savePlace(
                                uid,
                                SavedPlace(
                                  id: 'place_${DateTime.now().millisecondsSinceEpoch}',
                                  label: 'Custom',
                                  address: d.address,
                                  lat: d.latitude,
                                  lng: d.longitude,
                                ),
                              );
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Saved place: ${d.address}')),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              if (_viewModel.canAddTransitStop) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('add_transit_stop_button'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      visualDensity: VisualDensity.compact,
                      foregroundColor: AppTheme.amberWarning,
                    ),
                    icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
                    label: Text(
                      'Add Stop (${_viewModel.transitStops.length}/3)',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => _openStopSearch(),
                  ),
                ),
              ],
              if (_viewModel.transitStopOptimization case final opt?
                  when !opt.isAlreadyOptimal && opt.savedDistanceKm >= 0.4) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: ActionChip(
                    key: const Key('optimize_stop_order_chip'),
                    avatar: const Icon(
                      Icons.auto_fix_high_rounded,
                      size: 15,
                      color: AppTheme.emeraldGreen,
                    ),
                    label: Text(
                      'Optimize Stop Order (Save ${opt.savedDistanceKm.toStringAsFixed(1)} km)',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.emeraldGreen,
                      ),
                    ),
                    backgroundColor: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                    side: BorderSide(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.45),
                    ),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _viewModel.applyOptimalTransitStopOrder(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPinPickerTooltip(ResponsiveLayoutHelper layout) {
    final isPickup = _isPinningOnMap ? !_isPinningDestination : _viewModel.isPinningPickup;
    final isResolving = _viewModel.isResolvingPinAddress && _pinnedAddress.isEmpty;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: isResolving
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 10,
                  height: 10,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.5,
                    color: isPickup
                        ? AppTheme.emeraldGreen
                        : AppTheme.sunsetCoral,
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  'Locating...',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            )
          : Text(
              isPickup ? 'Set Pickup' : 'Set Destination',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
    );
  }

  Widget _buildPinPickerTopBar(ResponsiveLayoutHelper layout) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);
    final isPickup = _isPinningOnMap ? !_isPinningDestination : _viewModel.isPinningPickup;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: layout.horizontalPadding,
        vertical: layout.scale(8),
      ),
      child: GlassContainer(
        backgroundColor: isDark ? c.surfaceRaised : Colors.white.withValues(alpha: 0.95),
        borderColor: c.border,
        isDark: isDark,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded, size: 22),
              color: c.textPrimary,
              tooltip: 'Cancel Map Pinning',
              onPressed: () => _cancelPinPicking(),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isPickup ? 'Choose Pickup Spot on Map' : 'Choose Destination on Map',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: c.textPrimary,
                    ),
                  ),
                  Text(
                    'Drag map to align center pin at exact spot',
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => _cancelPinPicking(),
              child: const Text(
                'Cancel',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppTheme.sunsetCoral,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPinPickerBottomBar(
    ResponsiveLayoutHelper layout,
    LocationProvider locProv,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);
    final isPickup = _isPinningOnMap ? !_isPinningDestination : _viewModel.isPinningPickup;
    final currentAddress = _pinnedAddress.trim().isNotEmpty
        ? _pinnedAddress
        : (_viewModel.tempPinLocation?.address ?? 'Positioning pin...');

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: layout.horizontalPadding,
        vertical: layout.scale(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // Floating "Snap to My Location" GPS button
          FloatingActionButton.small(
            heroTag: 'map_picker_gps_locate',
            backgroundColor: isDark ? c.surfaceRaised : Colors.white,
            foregroundColor: AppTheme.primaryBlue,
            elevation: 4,
            tooltip: 'Snap to Current GPS',
            onPressed: () {
              final lat = locProv.latitude;
              final lng = locProv.longitude;
              _mapCenterLocation = LatLng(lat, lng);
              _pinnedAddress = '';
              if (_mapController != null) {
                _mapController!.animateCamera(
                  CameraPosition(
                    target: LatLng(lat, lng),
                    zoom: 16.5,
                  ),
                );
              }
              _viewModel.updatePinnedCoordinates(lat, lng);
            },
            child: const Icon(Icons.my_location_rounded, size: 20),
          ),
          const SizedBox(height: 10),

          // Bottom Confirmation Card
          GlassContainer(
            backgroundColor: isDark ? c.surfaceRaised : Colors.white,
            borderColor: c.border,
            isDark: isDark,
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: isPickup
                            ? AppTheme.emeraldGreen.withValues(alpha: 0.15)
                            : AppTheme.sunsetCoral.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        isPickup ? Icons.my_location_rounded : Icons.location_on_rounded,
                        color: isPickup ? AppTheme.emeraldGreen : AppTheme.sunsetCoral,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isPickup ? 'PICKUP SPOT' : 'DESTINATION',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                              color: isPickup
                                  ? AppTheme.emeraldGreen
                                  : AppTheme.sunsetCoral,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            (_viewModel.isResolvingPinAddress && _pinnedAddress.isEmpty)
                                ? 'Locating...'
                                : currentAddress,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: () => _confirmAndApplyPin(),
                  icon: const Icon(Icons.check_circle_rounded, size: 20),
                  label: Text(
                    isPickup ? 'Confirm Pickup' : 'Confirm Location',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isPickup
                        ? AppTheme.emeraldGreen
                        : AppTheme.sunsetCoral,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    elevation: 3,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submitRiderRideRequest(
    BuildContext context,
    RideProvider rideProv,
    AuthProvider authProv,
  ) async {
    final isGuest = authProv.currentUser.id.isEmpty ||
        authProv.currentUser.id.startsWith('guest');
    final isAuthenticated = authProv.isAuthenticated && !isGuest;
    if (!isAuthenticated) {
      _showSignInPromptDialog(context);
      return;
    }

    final activeRiderId = authProv.currentUser.id.isNotEmpty
        ? authProv.currentUser.id
        : (authProv.authService.currentUser?.uid ??
            'rider_${DateTime.now().millisecondsSinceEpoch}');

    if (_viewModel.isCargoMode) {
      final cargoRes = await CargoDetailsSheet.show(
        context,
        distanceKm: _viewModel.estimatedDistanceKm,
        durationMin: _viewModel.estimatedDurationMin,
        initialWeightKg: _viewModel.pendingCargoDetails?.weightKg ?? 2.0,
        initialCategory: _viewModel.pendingCargoDetails?.category ?? 'Documents',
        initialTitle: _viewModel.pendingCargoDetails?.title ?? '',
        initialNotes: _viewModel.pendingCargoDetails?.notes ?? '',
      );
      if (cargoRes == null || !mounted) return;
      _viewModel.setCargoDetails(
        cargoRes.cargoDetails.copyWith(
          senderName: authProv.currentUser.fullName,
          senderPhone: authProv.currentUser.phone,
        ),
        proposedFare: cargoRes.proposedFare,
        vehicleType: cargoRes.recommendedVehicleType,
      );
    }

    final ok = await _viewModel.submitRideRequest(
      rideProv: rideProv,
      riderId: activeRiderId,
      femaleDriverOnly: _viewModel.femaleDriverOnly,
      riderGender: authProv.currentUser.gender,
    );
    if (ok && mounted) {
      await PermissionDisclosures.ensureNotifications(this.context);
      return;
    }
    if (!mounted || !context.mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          rideProv.lastError ??
              'Choose a pickup and destination before requesting a ride.',
        ),
        backgroundColor: AppTheme.sunsetCoral,
      ),
    );
  }

  Widget _buildFareProposalSheet(
    ResponsiveLayoutHelper layout,
    RideProvider rideProv,
    AuthProvider authProv,
    DriverProvider driverProv,
  ) {
    if (_viewModel.dropoffLocation == null) {
      return const SizedBox.shrink();
    }

    final c = AppColors.of(layout.context);
    final isDark = Theme.of(layout.context).brightness == Brightness.dark;
    final displayedFare =
        _viewModel.selectedEconomics?.riderFare ?? _viewModel.suggestedFare;
    final routeSummary = _viewModel.selectedRoute != null
        ? '${_viewModel.selectedRoute!.distanceKm.toStringAsFixed(1)} km • ${_viewModel.selectedRoute!.durationMin.toStringAsFixed(0)} min • Drag up for options'
        : '${_viewModel.dropoffLocation?.address ?? ''} • Drag up for options';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildCurbSnapBanner(layout),
        RepaintBoundary(
          child: CollapsibleRouteSheet(
            resetKey: 'fare_${_viewModel.dropoffLocation?.address ?? ''}',
      initialExpanded: false,
      maxWidth: layout.maxCardWidth,
      horizontalPadding: layout.horizontalPadding,
      compactTitle:
          '${_viewModel.selectedVehicleType.title} • ${CurrencyFormatter.format(displayedFare)}',
      compactSubtitle: routeSummary,
      compactAction: ElevatedButton(
        onPressed: rideProv.isSubmitting
            ? null
            : () => _submitRiderRideRequest(layout.context, rideProv, authProv),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.primaryBlue,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          minimumSize: const Size(0, 38),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: rideProv.isSubmitting
            ? const SizedBox(
                height: 16,
                width: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Text(
                'Book',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
              ),
      ),
      onHeightChanged: (h) {
        if ((_bottomSheetHeight - h).abs() > 2.0 && mounted) {
          setState(() => _bottomSheetHeight = h);
        }
      },
      expandedChild: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StaggeredEntryWidget(
            index: 0,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  _viewModel.routeIsEstimated &&
                                          _viewModel.estimatedDistanceKm > 0
                                      ? 'Approx ${_viewModel.estimatedDistanceKm}km • ${_viewModel.estimatedDurationMin.toInt()} min (direct estimate)'
                                      : '${_viewModel.estimatedDistanceKm}km • ${_viewModel.estimatedDurationMin.toInt()} min',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.slateMuted,
                                    fontSize: layout.fontSize(12),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              InkWell(
                                onTap: () => _viewModel.applyAiSuggestedFare(),
                                borderRadius: BorderRadius.circular(8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppTheme.accentCyan.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: AppTheme.accentCyan.withValues(alpha: 0.35),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.auto_awesome,
                                        size: 13,
                                        color: AppTheme.accentCyan,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _viewModel.aiSuggestedSweetSpot != null
                                            ? 'AI Suggested Sweet Spot: ${CurrencyFormatter.format(_viewModel.aiSuggestedSweetSpot!)}'
                                            : 'Suggested: ${CurrencyFormatter.format(displayedFare)}',
                                        style: TextStyle(
                                          color: AppTheme.accentCyan,
                                          fontWeight: FontWeight.w700,
                                          fontSize: layout.fontSize(11.5),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        _buildLiveMatchGauge(layout),
                        if (_viewModel.routeError != null &&
                            _viewModel.dropoffLocation != null) ...[
                          SizedBox(height: layout.scale(10)),
                          Container(
                            width: double.infinity,
                            padding: EdgeInsets.symmetric(
                              horizontal: layout.scale(14),
                              vertical: layout.scale(10),
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.sunsetCoral.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppTheme.sunsetCoral.withValues(alpha: 0.3),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.error_outline_rounded,
                                  color: AppTheme.sunsetCoral,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _viewModel.routeError!,
                                    style: TextStyle(
                                      color: AppTheme.sunsetCoral,
                                      fontSize: layout.fontSize(12),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ] else if (_viewModel.routes.length > 1) ...[
                          SizedBox(height: layout.scale(10)),
                          _buildRouteSelector(layout),
                          if (!_viewModel.fareTouchedByUser &&
                              _viewModel.selectedRoute != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              'Estimated ~${_viewModel.selectedRoute!.durationMin.round()} mins · ${_viewModel.selectedRoute!.distanceKm.toStringAsFixed(1)} km',
                              style: const TextStyle(
                                color: AppTheme.slateMuted,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ],
                        if (_viewModel.selectedRoute != null) ...[
                          SizedBox(height: layout.scale(8)),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        RoutePreviewScreen(viewModel: _viewModel),
                                  ),
                                );
                              },
                              icon: const Icon(
                                Icons.directions,
                                size: 18,
                                color: AppTheme.accentCyan,
                              ),
                              label: const Text(
                                'Directions',
                                style: TextStyle(
                                  color: AppTheme.accentCyan,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(
                                  color: AppTheme.accentCyan,
                                  width: 1.2,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                              ),
                            ),
                          ),
                        ],
                        SizedBox(height: layout.scale(12)),
                        _buildWomenRiderPromoBanner(layout, AppColors.of(context)),
                        StaggeredEntryWidget(
                          index: 1,
                          child: _buildVehicleTypeSelector(layout),
                        ),
                        SizedBox(height: layout.scale(10)),
                        _buildPickupLandmarkChips(layout, c),
                        SizedBox(height: layout.scale(12)),
                        StaggeredEntryWidget(
                          index: 2,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Your Offer (Passenger sets the price):',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: layout.fontSize(14),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Container(
                                    height: layout.touchTarget(48),
                                    padding: EdgeInsets.symmetric(horizontal: layout.scale(10)),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: c.surfaceRaised,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      'PKR',
                                      style: TextStyle(
                                        fontSize: layout.fontSize(13.5),
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: SizedBox(
                                      height: layout.touchTarget(48),
                                      child: TextField(
                                        controller: _viewModel.fareController,
                                        keyboardType: const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                        onChanged: (_) => _viewModel.markFareEditedByUser(),
                                        style: TextStyle(
                                          fontSize: layout.fontSize(18),
                                          fontWeight: FontWeight.bold,
                                        ),
                                        decoration: const InputDecoration(
                                          hintText: 'Enter fare',
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 10,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  SizedBox(
                                    height: layout.touchTarget(48),
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        padding: EdgeInsets.symmetric(horizontal: layout.scale(8)),
                                        minimumSize: Size.zero,
                                      ),
                                      onPressed: () => _viewModel.quickIncrementFare(-50.0),
                                      child: const Text('-50'),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  SizedBox(
                                    height: layout.touchTarget(48),
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        padding: EdgeInsets.symmetric(horizontal: layout.scale(8)),
                                        minimumSize: Size.zero,
                                      ),
                                      onPressed: () => _viewModel.quickIncrementFare(50.0),
                                      child: const Text('+50'),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  SizedBox(
                                    height: layout.touchTarget(48),
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        padding: EdgeInsets.symmetric(horizontal: layout.scale(8)),
                                        minimumSize: Size.zero,
                                      ),
                                      onPressed: () => _viewModel.quickIncrementFare(100.0),
                                      child: const Text('+100'),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: layout.scale(8)),
                        // Auto-Negotiate Bot Switch & Ceiling Selector
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: _viewModel.isAutoNegotiateEnabled
                                ? AppTheme.accentCyan.withValues(alpha: 0.12)
                                : c.surfaceRaised,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: _viewModel.isAutoNegotiateEnabled
                                  ? AppTheme.accentCyan.withValues(alpha: 0.4)
                                  : Colors.transparent,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.smart_toy_rounded,
                                    color: _viewModel.isAutoNegotiateEnabled
                                        ? AppTheme.accentCyan
                                        : c.textSecondary,
                                    size: 22,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Auto-Accept Offers',
                                          style: TextStyle(
                                            fontSize: layout.fontSize(13),
                                            fontWeight: FontWeight.bold,
                                            color: isDark ? Colors.white : c.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          'Automatically accept drivers at PKR ${(double.tryParse(_viewModel.fareController.text) ?? _viewModel.suggestedFare).toInt()} or lower (never higher)',
                                          style: TextStyle(
                                            fontSize: layout.fontSize(11),
                                            color: c.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: _viewModel.isAutoNegotiateEnabled,
                                    activeThumbColor: AppTheme.accentCyan,
                                    onChanged: (val) {
                                      _viewModel.setAutoNegotiate(val);
                                    },
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: layout.scale(10)),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Wrap(
                            key: const Key('schedule_ride_pill_row'),
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: const Text('Now', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                                selected: !_viewModel.isScheduled,
                                onSelected: (_) => setState(() => _viewModel.setSchedule(isScheduled: false)),
                              ),
                              ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  _viewModel.isScheduled && _viewModel.scheduledAt != null
                                      ? 'Scheduled (${_viewModel.scheduledAt!.hour.toString().padLeft(2, '0')}:${_viewModel.scheduledAt!.minute.toString().padLeft(2, '0')})'
                                      : 'Schedule',
                                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                                ),
                                selected: _viewModel.isScheduled,
                                selectedColor: AppTheme.accentCyan.withValues(alpha: 0.25),
                                onSelected: (_) async {
                                  final now = DateTime.now();
                                  final pickedDate = await showDatePicker(
                                    context: context,
                                    initialDate: now,
                                    firstDate: now,
                                    lastDate: now.add(const Duration(days: 7)),
                                  );
                                  if (pickedDate == null || !context.mounted) return;
                                  final pickedTime = await showTimePicker(
                                    context: context,
                                    initialTime: TimeOfDay.fromDateTime(now.add(const Duration(minutes: 45))),
                                  );
                                  if (pickedTime == null || !mounted) return;
                                  final dt = DateTime(
                                    pickedDate.year,
                                    pickedDate.month,
                                    pickedDate.day,
                                    pickedTime.hour,
                                    pickedTime.minute,
                                  );
                                  setState(() => _viewModel.setSchedule(isScheduled: true, scheduledAt: dt));
                                },
                              ),
                              if (_viewModel.isScheduled)
                                for (final corridor in const ['Jhang ↔ Faisalabad', 'Lahore ↔ Islamabad'])
                                  ActionChip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(corridor, style: const TextStyle(fontSize: 10.5)),
                                    onPressed: () => setState(
                                      () => _viewModel.setSchedule(
                                        isScheduled: true,
                                        scheduledAt: _viewModel.scheduledAt,
                                        corridorTag: corridor,
                                      ),
                                    ),
                                  ),
                            ],
                          ),
                        ),
                        StaggeredEntryWidget(
                          index: 2,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: c.surfaceRaised,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.credit_card,
                                  size: 16,
                                  color: AppTheme.primaryBlue,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Payment: ${_viewModel.selectedPaymentMethod}',
                                    style: TextStyle(
                                      fontSize: layout.fontSize(12),
                                      fontWeight: FontWeight.w600,
                                      color: c.textSecondary,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                GestureDetector(
                                  onTap: () => _showPaymentMethodSheet(context),
                                  child: Text(
                                    'Change',
                                    style: TextStyle(
                                      fontSize: layout.fontSize(12),
                                      color: AppTheme.primaryBlue,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        SizedBox(height: layout.scale(12)),
                        StaggeredEntryWidget(
                          index: 3,
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              boxShadow: AppTheme.glowShadow(
                                AppTheme.primaryBlue,
                                opacity: 0.35,
                                blur: 16,
                              ),
                            ),
                            height: layout.touchTarget(50),
                            child: ElevatedButton(
                              onPressed: rideProv.isSubmitting
                                  ? null
                                  : () => _submitRiderRideRequest(
                                        layout.context,
                                        rideProv,
                                        authProv,
                                      ),
                              child: rideProv.isSubmitting
                                  ? const SizedBox(
                                      height: 20,
                                      width: 20,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : Text(
                                      _viewModel.isCargoMode
                                          ? 'Send Cargo (≤ 20 kg)'
                                          : 'Find Nearby Drivers (2% Platform Fee)',
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
  }

  Widget _buildRoutineCommuteBanner(ResponsiveLayoutHelper layout) {
    if (_dismissedRoutineCommute || _viewModel.dropoffLocation != null) {
      return const SizedBox.shrink();
    }
    final rideProv = CustomChangeNotifierProvider.maybeOf<RideProvider>(context);
    final locProv = CustomChangeNotifierProvider.maybeOf<LocationProvider>(context);
    if (rideProv == null) return const SizedBox.shrink();
    final suggestion = PassengerPreferencesService.detectRoutineCommute(
      rideProv.rideHistory,
    );
    if (suggestion == null) return const SizedBox.shrink();
    final sym = locProv?.activeRegion.currencySymbol ?? 'PKR';
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppTheme.primaryBlue.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: AppTheme.primaryBlue.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.auto_awesome_rounded,
              size: 16,
              color: AppTheme.accentCyan,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Usual ride to ${suggestion.dropoffArea} (~$sym ${suggestion.estimatedFare})?',
                style: TextStyle(
                  fontSize: layout.fontSize(11.5),
                  fontWeight: FontWeight.w700,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: () {
                HapticFeedback.selectionClick();
                setState(() => _dismissedRoutineCommute = true);
                _viewModel.setPickup(suggestion.pickupLocation);
                _viewModel.setDestination(suggestion.dropoffLocation);
              },
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                'Fill Route',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            IconButton(
              onPressed: () => setState(() => _dismissedRoutineCommute = true),
              icon: const Icon(Icons.close_rounded, size: 16),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              tooltip: 'Dismiss',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveMatchGauge(ResponsiveLayoutHelper layout) {
    final econ = _viewModel.selectedEconomics;
    if (econ == null) return const SizedBox.shrink();
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _viewModel.fareController,
      builder: (context, value, _) {
        final parsed = double.tryParse(value.text.trim());
        final sweetSpot = _viewModel.aiSuggestedSweetSpot ?? econ.riderFare;
        final proposedFare =
            (parsed != null && parsed > 0) ? parsed : sweetSpot;
        final outlook = PricingMLService.evaluateBidMatchOutlook(
          proposedFarePkr: proposedFare,
          sweetSpotFarePkr: sweetSpot,
        );
        final Color gaugeColor = outlook.tier == 'high'
            ? const Color(0xFF10B981)
            : (outlook.tier == 'moderate'
                ? const Color(0xFFF59E0B)
                : const Color(0xFFEF4444));
        final pct = (outlook.probability * 100).round();
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: gaugeColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: gaugeColor.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.speed_rounded, size: 14, color: gaugeColor),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${outlook.label} ($pct%)',
                          style: TextStyle(
                            color: gaugeColor,
                            fontSize: layout.fontSize(11),
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (outlook.tier == 'low' && outlook.suggestedBoostPkr > 0) ...[
                const SizedBox(width: 6),
                InkWell(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _viewModel.quickIncrementFare(
                      outlook.suggestedBoostPkr.toDouble(),
                    );
                  },
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEF4444),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '+PKR ${outlook.suggestedBoostPkr} Boost',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: layout.fontSize(11),
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  static const List<String> _pickupLandmarkPresets = <String>[
    'Main Gate',
    'Near Masjid',
    'Corner Shop',
    'Blue Gate',
    'Hospital Gate',
  ];

  Widget _buildPickupLandmarkChips(ResponsiveLayoutHelper layout, AppColors c) {
    final selected = _viewModel.pickupNote;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Pickup Landmark (Optional):',
          style: TextStyle(
            fontSize: layout.fontSize(11.5),
            fontWeight: FontWeight.w700,
            color: AppTheme.slateMuted,
          ),
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: _pickupLandmarkPresets.map((label) {
              final isSelected = selected == label;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(
                    label,
                    style: TextStyle(
                      fontSize: layout.fontSize(11.5),
                      fontWeight: FontWeight.w700,
                      color: isSelected ? Colors.white : c.textPrimary,
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: AppTheme.primaryBlue,
                  backgroundColor: c.surfaceRaised,
                  side: BorderSide(
                    color: isSelected
                        ? AppTheme.primaryBlue
                        : AppTheme.slateMuted.withValues(alpha: 0.25),
                  ),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    _viewModel.setPickupNote(isSelected ? null : label);
                  },
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  void _scheduleCurbSnapLookup(LocationPoint pickup) {
    // Google Maps Platform Terms: run Roads API curb-snapping only when NativePlatformMap (Google Maps) is active.
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    final key =
        '${(pickup.latitude * 4000).round()}_${(pickup.longitude * 4000).round()}';
    if (key == _curbSnapPickupKey) return;
    _curbSnapPickupKey = key;
    _curbSnapSuggestion = null;
    _curbSnapDebounce?.cancel();
    final seq = ++_curbSnapSeq;
    _curbSnapDebounce = Timer(const Duration(milliseconds: 450), () async {
      final snap = await MapService.instance.suggestAccessiblePickup(
        LatLng(pickup.latitude, pickup.longitude),
      );
      if (!mounted || seq != _curbSnapSeq) return;
      setState(() {
        _curbSnapSuggestion = snap;
      });
    });
  }

  Widget _buildCurbSnapBanner(ResponsiveLayoutHelper layout) {
    final pickup = _viewModel.pickupLocation;
    if (pickup == null) return const SizedBox.shrink();
    _scheduleCurbSnapLookup(pickup);
    final key =
        '${(pickup.latitude * 4000).round()}_${(pickup.longitude * 4000).round()}';
    final snap = _curbSnapSuggestion;
    if (snap == null || _dismissedCurbSnapKey == key) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: layout.horizontalPadding,
        vertical: 6,
      ),
      child: Material(
        color: AppTheme.primaryBlue.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              const Icon(
                Icons.directions_walk_rounded,
                color: Colors.white,
                size: 16,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Move pickup ${snap.walkDistanceMeters.round()}m to ${snap.roadOrGateName} for faster pickup',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    _dismissedCurbSnapKey = key;
                    _curbSnapSuggestion = null;
                  });
                  _viewModel.setPickup(
                    LocationPoint.withGeotag(
                      latitude: snap.snappedLocation.latitude,
                      longitude: snap.snappedLocation.longitude,
                      address: snap.roadOrGateName,
                    ),
                  );
                },
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  'Apply',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                onPressed: () {
                  setState(() {
                    _dismissedCurbSnapKey = key;
                    _curbSnapSuggestion = null;
                  });
                },
                icon: const Icon(
                  Icons.close_rounded,
                  color: Colors.white70,
                  size: 18,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                tooltip: 'Dismiss',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveRideSheet({
    required ResponsiveLayoutHelper layout,
    required RideModel ride,
    required List<RideOffer> offers,
    required RideProvider rideProv,
    required SafetyProvider safetyProv,
    required AuthProvider authProv,
    required LocationProvider locProv,
  }) {
    final displayFare = ride.acceptedFare ?? ride.offeredFare;
    if (ride.status == RideStatus.requested) {
      if (offers.length > _lastOfferCount) {
        _lastOfferCount = offers.length;
        HapticFeedback.selectionClick();
      } else if (offers.length < _lastOfferCount) {
        _lastOfferCount = offers.length;
      }
    } else {
      _lastOfferCount = 0;
    }

    final etaMin = _viewModel.selectedRoute != null
        ? _viewModel.selectedRoute!.durationMin.round()
        : ride.durationMin.round();

    final String compactTitle;
    final String subtitle;
    if (ride.status == RideStatus.requested) {
      if (offers.isNotEmpty) {
        final lowestOfferFare =
            offers.map((o) => o.counterFare).reduce((a, b) => a < b ? a : b);
        compactTitle =
            '${offers.length} Driver Offer${offers.length > 1 ? 's' : ''} • From ${CurrencyFormatter.format(lowestOfferFare)}';
        subtitle = 'Drag up to view & accept';
      } else {
        compactTitle = 'Finding Drivers • PIN ${ride.pin}';
        subtitle = 'Offered ${CurrencyFormatter.format(displayFare)} • Drag up for details';
      }
    } else {
      compactTitle = '${ride.status.displayName} • $etaMin min';
      subtitle = 'PIN ${ride.pin} • Drag up for details';
    }

    return RepaintBoundary(
      child: CollapsibleRouteSheet(
        resetKey: 'rider_active_${ride.id}_${ride.status.name}',
      initialExpanded: false,
      dragUpCue: 'Drag up for ride details',
      maxWidth: layout.maxCardWidth,
      horizontalPadding: layout.horizontalPadding,
      compactTitle: compactTitle,
      compactTitleLiveRegion: true,
      compactTitleSemanticsLabel: 'Trip status: ${ride.status.displayName}',
      compactSubtitle: subtitle,
      compactAction: ride.status == RideStatus.requested
          ? TextButton(
              onPressed: () => rideProv.cancelRide(ride.id),
              style: TextButton.styleFrom(
                foregroundColor: AppTheme.sunsetCoral,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 34),
              ),
              child: const Text(
                'Cancel',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            )
          : null,
      onHeightChanged: (h) {
        if ((_bottomSheetHeight - h).abs() > 2.0 && mounted) {
          setState(() => _bottomSheetHeight = h);
        }
      },
      expandedChild: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StaggeredEntryWidget(
            index: 0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.primaryBlue.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                ride.status == RideStatus.requested
                                    ? Icons.radar_rounded
                                    : Icons.sync,
                                color: AppTheme.primaryBlue,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Semantics(
                                  liveRegion: true,
                                  label: 'Trip status: ${ride.status.displayName}',
                                  child: Text(
                                    ride.status.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: AppTheme.primaryBlue,
                                      fontWeight: FontWeight.w700,
                                      fontSize: layout.fontSize(13),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () async {
                          await Clipboard.setData(ClipboardData(text: ride.pin));
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Boarding PIN ${ride.pin} copied'),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.darkNavy,
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: AppTheme.glowShadow(
                              AppTheme.accentCyan,
                              opacity: 0.25,
                              blur: 8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.shield_outlined,
                                color: AppTheme.accentCyan,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'PIN: ${ride.pin}',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 2,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                  fontSize: layout.fontSize(13),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(
                                Icons.copy_rounded,
                                size: 12,
                                color: AppTheme.accentCyan.withValues(alpha: 0.8),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (ride.isCargo && ride.cargoDetails != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      key: const Key('active_cargo_tracking_card'),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.amberWarning.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppTheme.amberWarning.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.local_shipping_rounded,
                                color: AppTheme.amberWarning,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'CARGO • ${ride.cargoDetails!.weightKg.toStringAsFixed(1)} kg • ${ride.cargoDetails!.category}${ride.cargoDetails!.isFragile ? " • FRAGILE" : ""}',
                                  style: TextStyle(
                                    color: AppColors.of(context).textPrimary,
                                    fontSize: layout.fontSize(12),
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: () async {
                                  final pickupPin =
                                      ride.cargoDetails!.pickupPin ?? ride.pin;
                                  final deliveryOtp =
                                      ride.cargoDetails!.deliveryOtp ?? '----';
                                  final trackUrl = ride.publicTrackingUrl ??
                                      'https://swift-ride-5ab75.web.app/track?token=${ride.id}';
                                  final summary =
                                      'Swift Cargo (${ride.cargoDetails!.weightKg.toStringAsFixed(1)} kg ${ride.cargoDetails!.category}) • From ${ride.pickup.address} to ${ride.dropoff.address} • Pickup PIN: $pickupPin • Delivery OTP: $deliveryOtp • Live Track: $trackUrl';
                                  await Clipboard.setData(
                                    ClipboardData(text: summary),
                                  );
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Cargo tracking summary copied!'),
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.share_rounded, size: 14),
                                label: const Text('Share'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  foregroundColor: AppTheme.amberWarning,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Pickup PIN: ${ride.cargoDetails!.pickupPin ?? ride.pin}   •   Delivery OTP: ${ride.cargoDetails!.deliveryOtp ?? "----"}   •   ${ride.cargoDetails!.payer.label}',
                            style: TextStyle(
                              color: AppColors.of(context).textSecondary,
                              fontSize: layout.fontSize(11.5),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (ride.coPassengersCount > 0 || ride.isShared) ...[
                            const SizedBox(height: 6),
                            Container(
                              key: const Key('privacy_safe_batch_banner'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.accentCyan.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'Driver is completing 1 nearby stop along your route',
                                style: TextStyle(
                                  color: AppTheme.accentCyan,
                                  fontSize: layout.fontSize(11),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  if (ride.status == RideStatus.requested) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        minHeight: 2,
                        backgroundColor: AppTheme.accentCyan.withValues(alpha: 0.14),
                        valueColor: const AlwaysStoppedAnimation<Color>(AppTheme.accentCyan),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (ride.status == RideStatus.requested) ...[
              SizedBox(height: layout.scale(12)),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Incoming Driver Offers:',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: layout.fontSize(14),
                    ),
                  ),
                  Text(
                    '${offers.length} drivers nearby',
                    style: TextStyle(
                      color: AppTheme.slateMuted,
                      fontSize: layout.fontSize(12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (offers.isEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                  decoration: BoxDecoration(
                    color: AppColors.of(context).surfaceRaised,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.of(context).border),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.accentCyan,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Waiting for nearby drivers to send offers...',
                          style: TextStyle(
                            color: AppColors.of(context).textMuted,
                            fontSize: layout.fontSize(12.5),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                ...offers.asMap().entries.map(
                  (entry) =>
                      _buildOfferCard(layout, entry.value, rideProv, entry.key),
                ),
              const SizedBox(height: 8),
            ],
            if (ride.status != RideStatus.requested) ...[
              SizedBox(height: layout.scale(12)),
              StaggeredEntryWidget(
                index: 1,
                child: GlassContainer(
                  borderRadius: 14,
                  blur: 10,
                  padding: const EdgeInsets.all(12),
                  backgroundColor: AppColors.of(context).surfaceRaised,
                  borderColor: AppTheme.emeraldGreen.withValues(alpha: 0.3),
                  child: Row(
                    children: [
                      CircleAvatar(
                        backgroundColor: AppTheme.primaryBlue.withValues(
                          alpha: 0.1,
                        ),
                        child: const Icon(
                          Icons.person,
                          color: AppTheme.primaryBlue,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _driverName?.isNotEmpty == true
                                  ? _driverName!
                                  : (ride.driverId == null
                                        ? 'Finding your driver…'
                                        : 'Driver assigned'),
                              style: TextStyle(
                                color: AppColors.of(context).textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: layout.fontSize(13),
                              ),
                            ),
                            Text(
                              _driverVehicle ??
                                  (ride.driverId == null
                                      ? 'Waiting for a driver to accept'
                                      : 'Loading vehicle details…'),
                              style: TextStyle(
                                fontSize: layout.fontSize(11),
                                color: AppColors.of(context).textMuted,
                              ),
                            ),
                            if (ride.bookedSeats > 1)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Row(
                                  children: [
                                    const Icon(Icons.people_alt_rounded, size: 12, color: AppTheme.primaryBlue),
                                    const SizedBox(width: 3),
                                    Text(
                                      '${ride.bookedSeats} Passengers Along',
                                      style: TextStyle(
                                        fontSize: layout.fontSize(10),
                                        fontWeight: FontWeight.w700,
                                        color: AppTheme.primaryBlue,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      Text(
                        CurrencyFormatter.format(ride.fare),
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: layout.fontSize(15),
                          color: AppTheme.emeraldGreen,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (ride.isShared || ride.isPooled) ...[
                const SizedBox(height: 10),
                _buildSharedFareTrackerCard(layout, ride),
              ],
              if (ride.hasStops) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.amberWarning.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppTheme.amberWarning.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.route_rounded, size: 16, color: AppTheme.amberWarning),
                          const SizedBox(width: 6),
                          Text(
                            'Transit Stops (${ride.currentStopIndex.clamp(0, ride.stops.length)}/${ride.stops.length} done)',
                            style: TextStyle(
                              fontSize: layout.fontSize(12),
                              fontWeight: FontWeight.w800,
                              color: AppColors.of(context).textPrimary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      for (final stop in ride.stops)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Icon(
                                stop.isCompleted
                                    ? Icons.check_circle_rounded
                                    : (stop.isArrived
                                        ? Icons.pause_circle_filled_rounded
                                        : Icons.radio_button_unchecked_rounded),
                                size: 15,
                                color: stop.isCompleted
                                    ? AppTheme.emeraldGreen
                                    : (stop.isArrived
                                        ? AppTheme.amberWarning
                                        : AppColors.of(context).textMuted),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  'Stop ${stop.stopIndex + 1}: ${stop.location.address}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: layout.fontSize(12),
                                    color: AppColors.of(context).textSecondary,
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
              // Live Trip Economics & Fuel Calculation Card for Rider
              Builder(
                builder: (ctx) {
                  final vType = VehicleTypeX.fromString(ride.vehicleType);
                  final isCar = vType == VehicleType.car;
                  final econ = TripEconomics.calculate(
                    vehicleType: vType,
                    distanceKm: ride.distanceKm,
                    durationMin: ride.durationMin,
                    fare: ride.acceptedFare ?? ride.offeredFare,
                    bookedSeats: ride.bookedSeats,
                    isAiPredicted: true,
                    acEnabled: isCar,
                  );
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => TripEconomicsSheet.show(
                      context,
                      economics: econ,
                      isDriverView: false,
                      acEnabled: isCar,
                      stopCount: ride.stops.length,
                    ),
                    child: Container(
                      margin: EdgeInsets.only(top: layout.scale(8)),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: AppTheme.emeraldGreen.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.analytics_rounded, size: 15, color: AppTheme.emeraldGreen),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '⛽ Fuel: Rs ${econ.fuelCost.toInt()} • 🔧 Maint: Rs ${econ.maintenanceCost.toInt()} • 📏 ${econ.distanceKm.toStringAsFixed(1)} km',
                              style: TextStyle(
                                fontSize: layout.fontSize(11),
                                color: AppTheme.emeraldGreen,
                                fontWeight: FontWeight.w700,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: AppTheme.emeraldGreen,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
            SizedBox(height: layout.scale(14)),
            if (rideProv.activeSos != null) ...[
              Container(
                padding: EdgeInsets.all(layout.scale(12)),
                decoration: BoxDecoration(
                  color: AppTheme.sunsetCoral.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppTheme.sunsetCoral.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.emergency,
                      color: AppTheme.sunsetCoral,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Emergency alert active. Your driver and trusted contacts '
                        'have been notified.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.of(context).textPrimary,
                          height: 1.3,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _standDownSos(rideProv),
                      child: const Text("I'm safe"),
                    ),
                  ],
                ),
              ),
              SizedBox(height: layout.scale(10)),
            ],
            if (ride.status == RideStatus.completed) ...[
              SizedBox(height: layout.scale(12)),
              Container(
                padding: EdgeInsets.all(layout.scale(14)),
                decoration: BoxDecoration(
                  color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AppTheme.emeraldGreen.withValues(alpha: 0.4),
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.check_circle_rounded,
                          color: AppTheme.emeraldGreen,
                          size: 24,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Trip Completed! (سفر مکمل)',
                                style: TextStyle(
                                  fontSize: layout.fontSize(14),
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.of(context).textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'You arrived at your destination safely.',
                                style: TextStyle(
                                  fontSize: layout.fontSize(11.5),
                                  color: AppColors.of(context).textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Total Paid Fare:',
                          style: TextStyle(
                            fontSize: layout.fontSize(12),
                            color: AppColors.of(context).textSecondary,
                          ),
                        ),
                        Text(
                          CurrencyFormatter.format(ride.acceptedFare ?? ride.offeredFare),
                          style: TextStyle(
                            fontSize: layout.fontSize(16),
                            fontWeight: FontWeight.w800,
                            color: AppTheme.emeraldGreen,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (ride.driverId != null &&
                  ride.driverId!.isNotEmpty &&
                  _driverIsVerified) ...[
                SizedBox(height: layout.scale(10)),
                Builder(
                  builder: (ctx) {
                    final uid =
                        CustomChangeNotifierProvider.of<AuthProvider>(ctx)
                            .currentUser
                            .id;
                    final isFav = PassengerPreferencesService.instance
                        .preferencesFor(uid)
                        .isFavoriteDriver(ride.driverId);
                    return OutlinedButton.icon(
                      key: const Key('save_favorite_captain_toggle'),
                      onPressed: () async {
                        HapticFeedback.selectionClick();
                        await PassengerPreferencesService.instance
                            .toggleFavoriteDriver(uid, ride.driverId!);
                        if (mounted) setState(() {});
                      },
                      icon: Icon(
                        isFav ? Icons.star_rounded : Icons.star_outline_rounded,
                        color: const Color(0xFFF59E0B),
                      ),
                      label: Text(
                        isFav
                            ? 'Saved as Favorite Captain'
                            : 'Save as Favorite Captain',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    );
                  },
                ),
              ],
              SizedBox(height: layout.scale(14)),
              SizedBox(
                height: layout.touchTarget(48),
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.emeraldGreen,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: () {
                    rideProv.dismissCompletedRide();
                    AdService.instance.showPostRideInterstitial();
                  },
                  child: const Text(
                    'Trip Receipt Done (مکمل)',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
            ] else ...[
              StaggeredEntryWidget(
                index: 2,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1. Call
                    Expanded(
                      child: _buildUniformActionButton(
                        icon: Icons.phone_rounded,
                        label: 'Call',
                        color: AppTheme.emeraldGreen,
                        tooltip: 'Call Driver',
                        onPressed: () => _showCallDriverSheet(context, layout),
                      ),
                    ),
                    // 2. Chat
                    Expanded(
                      child: StreamBuilder<int>(
                        stream: RideChatService().streamUnreadCount(
                          rideId: ride.id,
                          currentUserId: authProv.currentUser.id,
                        ),
                        builder: (context, snap) {
                          final unread = snap.data ?? 0;
                          return _buildUniformActionButton(
                            icon: Icons.chat_bubble_rounded,
                            label: 'Chat',
                            color: AppTheme.primaryBlue,
                            tooltip: 'Chat with Driver',
                            badgeCount: unread,
                            onPressed: () {
                              RideChatSheet.show(
                                context,
                                rideId: ride.id,
                                currentUserId: authProv.currentUser.id,
                                currentUserRole: 'rider',
                                otherUserName: _driverName ?? 'Driver',
                                otherUserId: ride.driverId ?? '',
                              );
                            },
                          );
                        },
                      ),
                    ),
                    // 3. Share
                    Expanded(
                      child: _buildUniformActionButton(
                        icon: Icons.share_rounded,
                        label: 'Share',
                        color: AppTheme.accentCyan,
                        tooltip: 'Share Trip',
                        onPressed: () async {
                          final url = rideProv.currentRide?.publicTrackingUrl ??
                              await _viewModel.generateShareLink(
                                safetyProv: safetyProv,
                                rideProv: rideProv,
                              );
                          if (url != null) {
                            await Clipboard.setData(ClipboardData(text: url));
                          }
                          if (!mounted || !context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                url != null
                                    ? 'Trip share link copied to clipboard:\n$url'
                                    : 'We could not create a share link. Check your connection and try again.',
                              ),
                              backgroundColor: url != null
                                  ? AppTheme.primaryBlue
                                  : AppTheme.sunsetCoral,
                              duration: const Duration(seconds: 4),
                              action: url != null
                                  ? SnackBarAction(
                                      label: 'COPIED',
                                      textColor: AppTheme.accentCyan,
                                      onPressed: () {},
                                    )
                                  : null,
                            ),
                          );
                        },
                      ),
                    ),
                    // 4. SOS
                    Expanded(
                      child: PulsingGlowWidget(
                        glowColor: AppTheme.sunsetCoral,
                        minSpread: 1.0,
                        maxSpread: 4.5,
                        child: _buildUniformActionButton(
                          icon: Icons.warning_amber_rounded,
                          label: 'SOS',
                          color: AppTheme.sunsetCoral,
                          tooltip: 'Emergency SOS',
                          onPressed: () => _showSosDialog(
                            context,
                            safetyProv,
                            ride.id,
                            authProv.currentUser.id,
                            locProv.latitude,
                            locProv.longitude,
                          ),
                        ),
                      ),
                    ),
                    // 5. Cancel
                    Expanded(
                      child: _buildUniformActionButton(
                        icon: Icons.close_rounded,
                        label: 'Cancel',
                        color: AppColors.of(context).textSecondary,
                        tooltip: 'Cancel Ride',
                        isNeutralOutlined: true,
                        onPressed: () => _showCancelRideSheet(
                          context,
                          ride,
                          rideProv,
                          layout,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (ride.status == RideStatus.requested && offers.isEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.of(context).surfaceRaised,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: AppTheme.accentCyan.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.radar_rounded, color: AppTheme.accentCyan, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          rideProv.propagationMessage,
                          style: TextStyle(
                            fontSize: layout.fontSize(12),
                            fontWeight: FontWeight.w600,
                            color: AppColors.of(context).textPrimary,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          await rideProv.boostActiveRideFare(20);
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Offered fare boosted by +PKR 20!'),
                              duration: Duration(seconds: 2),
                            ),
                          );
                        },
                        style: TextButton.styleFrom(
                          backgroundColor: AppTheme.accentCyan.withValues(alpha: 0.16),
                          foregroundColor: AppTheme.accentCyan,
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text(
                          '+Rs 20',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                      const SizedBox(width: 6),
                      TextButton(
                        onPressed: () async {
                          await rideProv.boostActiveRideFare(50);
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Offered fare boosted by +PKR 50!'),
                              duration: Duration(seconds: 2),
                            ),
                          );
                        },
                        style: TextButton.styleFrom(
                          backgroundColor: AppTheme.emeraldGreen.withValues(alpha: 0.16),
                          foregroundColor: AppTheme.emeraldGreen,
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text(
                          '+Rs 50',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
      );
  }

  Widget _buildUniformActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required String tooltip,
    required VoidCallback onPressed,
    int badgeCount = 0,
    bool isNeutralOutlined = false,
  }) {
    final c = AppColors.of(context);
    final button = Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: isNeutralOutlined
                  ? c.surfaceRaised.withValues(alpha: 0.7)
                  : color.withValues(alpha: 0.14),
              shape: BoxShape.circle,
              border: Border.all(
                color: isNeutralOutlined
                    ? c.border.withValues(alpha: 0.8)
                    : color.withValues(alpha: 0.35),
                width: 1.0,
              ),
            ),
            child: Icon(icon, size: 20, color: color),
          ),
        ),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        badgeCount > 0
            ? Badge(
                label: Text(
                  '$badgeCount',
                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                ),
                backgroundColor: AppTheme.sunsetCoral,
                child: button,
              )
            : button,
        const SizedBox(height: 5),
        Text(
          label,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: c.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildSharedFareTrackerCard(ResponsiveLayoutHelper layout, RideModel ride) {
    final c = AppColors.of(context);
    final hasDiscount = ride.totalSavedPkr > 0;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => SharedTripEconomicsSheet.show(
        context,
        ride: ride,
        isDriverView: false,
      ),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.emeraldGreen.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((ride.lastFareDropPkr ?? 0) > 0) ...[
              Text(
                'Co-passenger boarded! Your fare dropped by PKR ${ride.lastFareDropPkr!.toStringAsFixed(0)}',
                style: TextStyle(
                  fontSize: layout.fontSize(11.5),
                  fontWeight: FontWeight.w800,
                  color: AppTheme.emeraldGreen,
                ),
              ),
              const SizedBox(height: 6),
            ],
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Solo Max Fare',
                        style: TextStyle(fontSize: layout.fontSize(10.5), color: c.textMuted),
                      ),
                      Text(
                        'PKR ${ride.soloMaxFare.toStringAsFixed(0)}',
                        style: TextStyle(
                          fontSize: layout.fontSize(13),
                          fontWeight: FontWeight.w700,
                          decoration: hasDiscount ? TextDecoration.lineThrough : null,
                          color: hasDiscount ? c.textMuted : c.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Current Live Fare',
                        style: TextStyle(fontSize: layout.fontSize(10.5), color: c.textMuted),
                      ),
                      Text(
                        'PKR ${ride.currentEffectiveFare.toStringAsFixed(0)}',
                        style: TextStyle(
                          fontSize: layout.fontSize(14),
                          fontWeight: FontWeight.w800,
                          color: AppTheme.emeraldGreen,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'Total Saved so far',
                      style: TextStyle(fontSize: layout.fontSize(10.5), color: c.textMuted),
                    ),
                    Text(
                      'PKR ${ride.totalSavedPkr.toStringAsFixed(0)}',
                      style: TextStyle(
                        fontSize: layout.fontSize(13),
                        fontWeight: FontWeight.w800,
                        color: AppTheme.accentCyan,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  'Tap for shared fare breakdown',
                  style: TextStyle(
                    fontSize: layout.fontSize(10),
                    fontWeight: FontWeight.w600,
                    color: AppTheme.accentCyan,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(Icons.chevron_right_rounded, size: 14, color: AppTheme.accentCyan),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVehicleTypeSelector(ResponsiveLayoutHelper layout) {
    final c = AppColors.of(layout.context);
    final selectedType = _viewModel.selectedVehicleType;
    final fares = _viewModel.vehicleFares;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Select Vehicle Category:',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: layout.fontSize(13.5),
                color: c.textPrimary,
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '2% Platform Fee • 98% to Driver',
                style: TextStyle(
                  fontSize: layout.fontSize(10.5),
                  fontWeight: FontWeight.w700,
                  color: AppTheme.emeraldGreen,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: VehicleType.values.asMap().entries.map((entry) {
            final idx = entry.key;
            final type = entry.value;
            final isSelected = type == selectedType;
            final fare = fares[type] ?? type.calculateFare(_viewModel.suggestedFare);

            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  right: type == VehicleType.values.last ? 0 : 8,
                ),
                child: StaggeredCardReveal(
                  index: idx,
                  child: TactilePressScale(
                    child: InkWell(
                      onTap: () => _viewModel.selectVehicleType(type),
                      borderRadius: BorderRadius.circular(16),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? AppTheme.primaryBlue.withValues(alpha: 0.12)
                              : c.surfaceRaised,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: isSelected
                                ? AppTheme.primaryBlue
                                : Colors.grey.withValues(alpha: 0.25),
                            width: isSelected ? 2.0 : 1.0,
                          ),
                          boxShadow: isSelected
                              ? [
                                  BoxShadow(
                                    color: AppTheme.primaryBlue.withValues(alpha: 0.22),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ]
                              : null,
                        ),
                        child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? AppTheme.primaryBlue
                                    : c.surface,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                type.icon,
                                size: layout.scale(22),
                                color: isSelected
                                    ? Colors.white
                                    : AppTheme.slateMuted,
                              ),
                            ),
                            if (isSelected)
                              Positioned(
                                top: -2,
                                right: -2,
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: const BoxDecoration(
                                    color: AppTheme.emeraldGreen,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.check,
                                    size: 10,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          type.title.split(' ').first,
                          style: TextStyle(
                            fontSize: layout.fontSize(12.5),
                            fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                            color: isSelected ? AppTheme.primaryBlue : c.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.person,
                                size: 10.5,
                                color: isSelected
                                    ? AppTheme.primaryBlue.withValues(alpha: 0.8)
                                    : AppTheme.slateMuted,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                '${type.seats}',
                                style: TextStyle(
                                  fontSize: layout.fontSize(10),
                                  color: AppTheme.slateMuted,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '• ~${type.typicalEtaMinutes}m',
                                style: TextStyle(
                                  fontSize: layout.fontSize(10),
                                  color: AppTheme.slateMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 6),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? AppTheme.primaryBlue
                                  : c.surface,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'PKR ${fare.round()}',
                              style: TextStyle(
                                fontSize: layout.fontSize(11.5),
                                fontWeight: FontWeight.w800,
                                color: isSelected
                                    ? Colors.white
                                    : c.textPrimary,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              ),
              ),
            );
          }).toList(),
        ),

        const SizedBox(height: 10),

        // Women-Only Mode / Female Captain Filter Pill
        _buildFemaleCaptainFilterPill(layout, c),

        if (selectedType == VehicleType.car || selectedType == VehicleType.sevenSeater) ...[
          const SizedBox(height: 12),

          // Shared Ride & Seat Selection Card (Cars & 7-Seater Vans)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.border.withValues(alpha: 0.7)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.airline_seat_recline_normal_rounded,
                      size: 18,
                      color: AppTheme.primaryBlue,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Shared Ride & Seat Selection:',
                        style: TextStyle(
                          fontSize: layout.fontSize(12.5),
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (_viewModel.bookedSeats > 1 && _viewModel.femaleDriverOnly)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                        margin: const EdgeInsets.only(right: 6),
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
                            const Icon(Icons.female_rounded, size: 12, color: Color(0xFFE91E63)),
                            const SizedBox(width: 3),
                            Text(
                              'Women-Only Shared Ride',
                              style: TextStyle(
                                fontSize: layout.fontSize(10),
                                fontWeight: FontWeight.w700,
                                color: const Color(0xFFE91E63),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (_viewModel.bookedSeats > 1)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.group_add_rounded, size: 12, color: AppTheme.emeraldGreen),
                            const SizedBox(width: 4),
                            Text(
                              _viewModel.bookedSeats == selectedType.seats
                                  ? (selectedType == VehicleType.sevenSeater ? 'Private Van (6 Seats)' : 'Private Car (4 Seats)')
                                  : '${_viewModel.bookedSeats} Seats',
                              style: TextStyle(
                                fontSize: layout.fontSize(10.5),
                                fontWeight: FontWeight.w700,
                                color: AppTheme.emeraldGreen,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  selectedType == VehicleType.sevenSeater
                      ? 'Book 1 to 5 seats to share with passengers along your route, or reserve all 6 seats for a private van.'
                      : 'Book 1 to 3 seats to share with passengers along your route, or reserve all 4 seats for a private car.',
                  style: TextStyle(
                    fontSize: layout.fontSize(11),
                    color: c.textMuted,
                  ),
                ),
                if (_viewModel.bookedSeats < selectedType.seats) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.trending_down_rounded,
                          size: 16,
                          color: AppTheme.emeraldGreen,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Solo Max: PKR ${(fares[selectedType] ?? 0).round()} • Fare drops automatically as co-passengers join',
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
                const SizedBox(height: 10),
                Row(
                  children: List.generate(selectedType.seats, (index) {
                    final seatCount = index + 1;
                    final isSelected = seatCount == _viewModel.bookedSeats;
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: index < selectedType.seats - 1 ? 6 : 0,
                        ),
                        child: InkWell(
                          onTap: () {
                            setState(() {
                              _viewModel.setBookedSeats(seatCount);
                            });
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: isSelected ? AppTheme.primaryBlue : c.surface,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isSelected ? AppTheme.primaryBlue : c.border,
                                width: isSelected ? 1.5 : 1.0,
                              ),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      seatCount == 1
                                          ? Icons.person
                                          : (seatCount == selectedType.seats
                                              ? (selectedType == VehicleType.sevenSeater
                                                  ? Icons.airport_shuttle_rounded
                                                  : Icons.directions_car_filled_rounded)
                                              : (seatCount <= 2
                                                  ? Icons.people
                                                  : Icons.group)),
                                      size: 16,
                                      color: isSelected ? Colors.white : AppTheme.slateMuted,
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      seatCount == selectedType.seats
                                          ? (selectedType == VehicleType.sevenSeater ? 'Entire Van' : 'Entire Car')
                                          : (seatCount == 1 ? '1 Seat' : '$seatCount Seats'),
                                      style: TextStyle(
                                        fontSize: layout.fontSize(11),
                                        fontWeight: FontWeight.w700,
                                        color: isSelected ? Colors.white : c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
                const SizedBox(height: 12),
                if (_viewModel.bookedSeats == selectedType.seats)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppTheme.emeraldGreen.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.verified_user_rounded,
                          size: 18,
                          color: AppTheme.emeraldGreen,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                selectedType == VehicleType.sevenSeater
                                    ? 'Entire Van Reserved (All 6 Seats)'
                                    : 'Entire Car Reserved (All 4 Seats)',
                                style: TextStyle(
                                  fontSize: layout.fontSize(11.5),
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.emeraldGreen,
                                ),
                              ),
                              Text(
                                selectedType == VehicleType.sevenSeater
                                    ? 'All 6 seats are booked exclusively for your group. Enjoy a completely private ride with no co-riders.'
                                    : 'All 4 seats are booked exclusively for your party. Enjoy a completely private ride with no co-riders.',
                                style: TextStyle(
                                  fontSize: layout.fontSize(10.5),
                                  color: c.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  )
                else ...[
                  Row(
                    children: [
                      const Icon(
                        Icons.airline_seat_recline_normal_rounded,
                        size: 16,
                        color: AppTheme.primaryBlue,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _viewModel.bookedSeats > 1
                            ? 'Select ${_viewModel.bookedSeats} Preferred Seats:'
                            : 'Preferred Seat Position:',
                        style: TextStyle(
                          fontSize: layout.fontSize(11.5),
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                      const Spacer(),
                      if (_viewModel.bookedSeats > 1)
                        Text(
                          '${_viewModel.selectedSeatPositions.where((p) => p != 'Any Seat').length}/${_viewModel.bookedSeats} chosen',
                          style: TextStyle(
                            fontSize: layout.fontSize(10.5),
                            fontWeight: FontWeight.w600,
                            color: AppTheme.accentCyan,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      'Any Seat',
                      'Window Seat (Left)',
                      'Window Seat (Right)',
                      'Middle Seat',
                      'Front Passenger',
                    ].map((pos) {
                      final isSelected = _viewModel.selectedSeatPositions.contains(pos);
                      return InkWell(
                        onTap: () {
                          setState(() {
                            _viewModel.toggleSeatPosition(pos);
                          });
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppTheme.accentCyan.withValues(alpha: 0.18)
                                : c.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isSelected
                                  ? AppTheme.accentCyan
                                  : c.border,
                              width: isSelected ? 1.5 : 1.0,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isSelected && pos != 'Any Seat') ...[
                                const Icon(
                                  Icons.check_circle_rounded,
                                  size: 12,
                                  color: AppTheme.accentCyan,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Text(
                                pos,
                                style: TextStyle(
                                  fontSize: layout.fontSize(11),
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? AppTheme.accentCyan
                                      : c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ],
            ),
          ),
        ],

        const SizedBox(height: 10),

        // Live Trip Economics Preview Card
        InkWell(
          onTap: () {
            final isCarOrVan = _viewModel.selectedVehicleType == VehicleType.car ||
                _viewModel.selectedVehicleType == VehicleType.sevenSeater;
            TripEconomicsSheet.show(
              context,
              economics: _viewModel.currentTripEconomics,
              acEnabled: isCarOrVan,
              stopCount: _viewModel.transitStops.length,
              legs: _viewModel.selectedRoute?.legs ?? const [],
              onSeatCountChanged: (seats) {
                setState(() {
                  _viewModel.setBookedSeats(seats);
                });
              },
            );
          },
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppTheme.emeraldGreen.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.analytics_rounded,
                  size: 16,
                  color: AppTheme.emeraldGreen,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '⛽ Fuel: Rs ${_viewModel.currentTripEconomics.fuelCost.toInt()} • 🔧 Maint: Rs ${_viewModel.currentTripEconomics.maintenanceCost.toInt()} • 📏 ${_viewModel.currentTripEconomics.distanceKm.toStringAsFixed(1)} km',
                    style: TextStyle(
                      fontSize: layout.fontSize(11),
                      fontWeight: FontWeight.w700,
                      color: AppTheme.emeraldGreen,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: AppTheme.emeraldGreen,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _showCallDriverSheet(BuildContext context, ResponsiveLayoutHelper layout) {
    final phone = _driverPhone?.trim().replaceAll(RegExp(r'[\s\-()]'), '');
    final name = _driverName ?? 'SwiftRide Driver';
    final vehicle = _driverVehicle ?? 'Verified SwiftRide Vehicle';

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        final c = AppColors.of(ctx);
        return SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  layout.horizontalPadding,
                  0,
                  layout.horizontalPadding,
                  layout.safePadding.bottom > 0 ? layout.safePadding.bottom + 8 : 16,
                ),
                child: GlassContainer(
                  borderRadius: 28,
                  blur: 24,
              backgroundColor: c.surface,
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.grey.shade400,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
                            width: 2,
                          ),
                        ),
                        child: const Icon(
                          Icons.person,
                          size: 30,
                          color: AppTheme.emeraldGreen,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              style: TextStyle(
                                fontSize: layout.fontSize(17),
                                fontWeight: FontWeight.bold,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              vehicle,
                              style: TextStyle(
                                fontSize: layout.fontSize(12),
                                color: AppTheme.slateMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  if (phone != null && phone.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: c.surfaceRaised,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.phone_iphone, color: AppTheme.accentCyan, size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _driverPhone ?? phone,
                              style: TextStyle(
                                fontSize: layout.fontSize(15.5),
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.1,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            tooltip: 'Copy Number',
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: phone));
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Phone number copied: $phone'),
                                  backgroundColor: AppTheme.emeraldGreen,
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.emeraldGreen,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        elevation: 2,
                      ),
                      icon: const Icon(Icons.call, size: 20),
                      label: Text(
                        'Call Driver Now',
                        style: TextStyle(
                          fontSize: layout.fontSize(15.5),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        Navigator.of(ctx).pop();
                        final success = await _viewModel.callDriver(phone);
                        if (!success && mounted) {
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text('Could not open phone dialer for $phone.'),
                              backgroundColor: AppTheme.sunsetCoral,
                            ),
                          );
                        }
                      },
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.primaryBlue,
                        side: BorderSide(color: AppTheme.primaryBlue.withValues(alpha: 0.6)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.chat_bubble_outline, size: 19),
                      label: Text(
                        'Send SMS / Text Message',
                        style: TextStyle(
                          fontSize: layout.fontSize(14),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        await _viewModel.sendDriverSms(
                          phone: phone,
                          message: 'Assalam-o-Alaikum! I am your SwiftRide passenger waiting at the pickup location.',
                        );
                      },
                    ),
                  ] else ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppTheme.sunsetCoral.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppTheme.sunsetCoral.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.info_outline, color: AppTheme.sunsetCoral, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Driver phone number is being retrieved from the server...',
                              style: TextStyle(
                                fontSize: layout.fontSize(12.5),
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextButton.icon(
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry Fetching Driver Contact'),
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        _driverPhoneForDriverId = null;
                        final active = CustomChangeNotifierProvider.of<RideProvider>(context).activeRide;
                        _ensureDriverPhone(active?.driverId);
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  },
);
}

  Widget _buildOfferCard(
    ResponsiveLayoutHelper layout,
    RideOffer offer,
    RideProvider rideProv,
    int index,
  ) {
    return StaggeredEntryWidget(
      index: index,
      child: GlassContainer(
        margin: const EdgeInsets.only(bottom: 8),
        borderRadius: 14,
        blur: 12,
        padding: const EdgeInsets.all(12),
        backgroundColor: AppColors.of(context).surfaceRaised,
        borderColor: AppTheme.primaryBlue.withValues(alpha: 0.2),
        shadows: AppTheme.glowShadow(
          AppTheme.primaryBlue,
          opacity: 0.08,
          blur: 10,
        ),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.1),
              child: const Icon(Icons.drive_eta, color: AppTheme.primaryBlue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        offer.driverName,
                        style: TextStyle(
                          color: AppColors.of(context).textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: layout.fontSize(13),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '★ ${offer.driverRating}',
                        style: TextStyle(
                          fontSize: layout.fontSize(11),
                          color: Colors.orange,
                        ),
                      ),
                      if (PassengerPreferencesService.instance
                          .preferencesFor(
                            CustomChangeNotifierProvider.of<AuthProvider>(context)
                                .currentUser
                                .id,
                          )
                          .isFavoriteDriver(offer.driverId)) ...[
                        const SizedBox(width: 6),
                        Container(
                          key: const Key('favorite_captain_badge'),
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: AppTheme.amberWarning.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: AppTheme.amberWarning.withValues(alpha: 0.45),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.star_rounded,
                                color: AppTheme.amberWarning,
                                size: 10,
                              ),
                              const SizedBox(width: 2.5),
                              Text(
                                'Favorite Captain',
                                style: TextStyle(
                                  fontSize: layout.fontSize(9),
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.amberWarning,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (offer.isVerifiedCaptain) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: AppTheme.emeraldGreen.withValues(alpha: 0.4),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.verified_user_rounded,
                                color: AppTheme.emeraldGreen,
                                size: 10,
                              ),
                              const SizedBox(width: 2.5),
                              Text(
                                'Verified Captain',
                                style: TextStyle(
                                  fontSize: layout.fontSize(9),
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.emeraldGreen,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ] else if (offer.isCnicVerified || offer.driverVerified) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: AppColors.of(context).textSecondary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: AppColors.of(context).textSecondary.withValues(alpha: 0.35),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.badge_outlined,
                                color: AppColors.of(context).textSecondary,
                                size: 10,
                              ),
                              const SizedBox(width: 2.5),
                              Text(
                                'CNIC Verified',
                                style: TextStyle(
                                  fontSize: layout.fontSize(9),
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.of(context).textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (offer.isFoundingCaptain) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFD700).withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: const Color(0xFFFFD700).withValues(alpha: 0.5),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            '🎖️ Founding Captain',
                            style: TextStyle(
                              fontSize: layout.fontSize(9),
                              fontWeight: FontWeight.w800,
                              color: const Color(0xFFB8860B),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Text(
                    '${offer.vehicleSummary} • ${offer.etaMinutes} min away',
                    style: TextStyle(
                      fontSize: layout.fontSize(11),
                      color: AppColors.of(context).textMuted,
                    ),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  CurrencyFormatter.format(offer.counterFare),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: layout.fontSize(15),
                    color: AppTheme.primaryBlue,
                  ),
                ),
                if (rideProv.currentRide != null &&
                    offer.counterFare < rideProv.currentRide!.fare)
                  Container(
                    margin: const EdgeInsets.only(top: 2, bottom: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'Saves PKR ${(rideProv.currentRide!.fare - offer.counterFare).toInt()}',
                      style: TextStyle(
                        fontSize: layout.fontSize(10),
                        fontWeight: FontWeight.bold,
                        color: AppTheme.emeraldGreen,
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    backgroundColor: AppTheme.emeraldGreen,
                  ),
                  onPressed: rideProv.isAcceptingOffer
                      ? null
                      : () => _viewModel.acceptDriverOffer(rideProv, offer.id),
                  child: rideProv.isAcceptingOffer
                      ? const SizedBox(
                          height: 14,
                          width: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Accept', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showPaymentMethodSheet(BuildContext context) {
    final c = AppColors.of(context);
    final ride = CustomChangeNotifierProvider.of<RideProvider>(context)
        .currentRide;

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: GlassContainer(
          borderRadius: 28,
          blur: 24,
          padding: const EdgeInsets.all(20),
          shadows: AppTheme.premiumElevation,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: Colors.black26,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Text(
                'Select Payment Method',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 17,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Cash is the only method available right now. Online payments are not connected yet.',
                style: TextStyle(
                  fontSize: 12,
                  color: c.textMuted,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 14),
              for (final (index, rail) in PaymentRail.values.indexed)
                _paymentOption(context, rail, index, ride, ctx),
            ],
          ),
        ),
      ),
    ),
  ),
);
}

  Widget _paymentOption(
    BuildContext context,
    PaymentRail rail,
    int index,
    RideModel? ride,
    BuildContext sheetContext,
  ) {
    final c = AppColors.of(context);
    final isSelected = _viewModel.selectedRail == rail;
    final enabled = rail.isConfigured;
    final profiler = RuntimeDeviceProfiler.instance;
    final isLowTier = profiler.tier == DevicePerformanceTier.survival ||
        !profiler.enableBackdropBlur;

    return StaggeredEntryWidget(
      index: index,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? AppTheme.primaryBlue.withValues(alpha: enabled ? 0.08 : 0.04)
              : c.surfaceRaised.withValues(alpha: enabled ? 1.0 : 0.55),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isSelected
                ? AppTheme.primaryBlue.withValues(alpha: enabled ? 0.4 : 0.22)
                : c.border.withValues(alpha: enabled ? 1.0 : 0.55),
          ),
          boxShadow: isSelected && !isLowTier
              ? AppTheme.glowShadow(
                  AppTheme.primaryBlue,
                  opacity: 0.1,
                  blur: 8,
                )
              : null,
        ),
        child: ListTile(
            enabled: enabled,
            leading: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: isSelected
                    ? AppTheme.primaryBlue
                    : AppTheme.primaryBlue.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                rail.icon,
                color: isSelected ? Colors.white : AppTheme.primaryBlue,
                size: 18,
              ),
            ),
            title: Text(
              rail.label,
              style: TextStyle(
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
                fontSize: 14,
                color: c.textPrimary,
              ),
            ),
            subtitle: Text(
              enabled
                  ? rail.description
                  : '${rail.description} — not available yet',
              style: TextStyle(fontSize: 11.5, color: c.textMuted),
            ),
            trailing: !enabled
                ? Text(
                    'Coming soon',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: c.textMuted,
                    ),
                  )
                : isSelected
                ? Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(
                      color: AppTheme.emeraldGreen,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check,
                      color: Colors.white,
                      size: 14,
                    ),
                  )
                : null,
            onTap: !enabled
                ? null
                : () async {
                    _viewModel.selectPaymentMethod(rail);
                    Navigator.pop(sheetContext);
                    if (ride != null) {
                      final rideProv =
                          CustomChangeNotifierProvider.of<RideProvider>(
                            context,
                          );
                      final ok = await rideProv.setPaymentMethod(
                        ride.id,
                        rail.id,
                      );
                      if (!ok && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'We could not save your payment method. It will apply to this trip only.',
                            ),
                            backgroundColor: AppTheme.amberWarning,
                          ),
                        );
                      }
                    }
                  },
          ),
        ),
      );
  }

  Future<void> _standDownSos(RideProvider rideProv) async {
    final confirmed = await confirmAction(
      context,
      title: "Are you safe?",
      message: 'This tells your driver and trusted contacts that the emergency is over. Only close it if you are genuinely safe.',
      confirmLabel: "I'm safe",
      destructive: true,
      icon: Icons.health_and_safety_outlined,
    );
    if (!confirmed || !mounted) return;

    final error = await rideProv.resolveActiveSos(note: 'Rider confirmed safe');

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error ?? 'Alert closed. Your contacts will see it is resolved.',
        ),
        backgroundColor: error == null
            ? AppTheme.emeraldGreen
            : AppTheme.sunsetCoral,
      ),
    );
  }

  Future<void> _offerSosSms(
    List<String> phones,
    double latitude,
    double longitude,
  ) async {
    if (phones.isEmpty) return;
    final body =
        'SwiftRide emergency. I need help. My live location: '
        'https://maps.google.com/?q=$latitude,$longitude';

    var opened = 0;
    for (final phone in phones) {
      final ok = await _viewModel.sendEmergencySms(
        recipientPhone: phone,
        messageText: body,
      );
      if (ok) opened++;
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          opened == 0
              ? 'We could not open your messaging app. Call your contacts directly.'
              : 'Message ready for ${opened == 1 ? '1 contact' : '$opened contacts'}. Press send in your messaging app.',
        ),
        backgroundColor: opened == 0
            ? AppTheme.sunsetCoral
            : AppTheme.emeraldGreen,
        duration: const Duration(seconds: 6),
      ),
    );
  }

  void _showSosDialog(
    BuildContext context,
    SafetyProvider safetyProv,
    String rideId,
    String userId,
    double lat,
    double lng,
  ) {
    final c = AppColors.of(context);
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: GlassContainer(
          borderRadius: 24,
          blur: 24,
          padding: const EdgeInsets.all(22),
          shadows: AppTheme.glowShadow(
            AppTheme.sunsetCoral,
            opacity: 0.35,
            blur: 32,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  PulsingGlowWidget(
                    glowColor: AppTheme.sunsetCoral,
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: const BoxDecoration(
                        color: AppTheme.sunsetCoral,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.warning,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Emergency SOS',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'This sounds an alarm on this device and sends your live location, trip details and driver information to your driver and your trusted contacts through the SwiftRide app. Contacts need the app installed to receive it — you will be told if nobody could be reached.',
                style: TextStyle(fontSize: 13, color: c.textMuted, height: 1.4),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.sunsetCoral,
                      side: const BorderSide(color: AppTheme.sunsetCoral),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                    icon: const Icon(Icons.local_police, size: 18),
                    label: const Text('Call 15 (Police)'),
                    onPressed: () => _viewModel.callPolice(),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text(
                          'Dismiss',
                          style: TextStyle(
                            color: AppTheme.slateMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppTheme.sunsetCoral,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                        ),
                        onPressed: () async {
                          final result = await _viewModel.dispatchSos(
                            safetyProv: safetyProv,
                            rideId: rideId,
                            userId: userId,
                            latitude: lat,
                            longitude: lng,
                          );
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(result.message),
                              backgroundColor: result.reachedAnyone
                                  ? AppTheme.emeraldGreen
                                  : AppTheme.sunsetCoral,
                              duration: Duration(
                                seconds: result.reachedAnyone ? 4 : 8,
                              ),
                              action: result.unreachablePhones.isEmpty
                                  ? null
                                  : SnackBarAction(
                                      label: 'Text them',
                                      textColor: Colors.white,
                                      onPressed: () => _offerSosSms(
                                        result.unreachablePhones,
                                        lat,
                                        lng,
                                      ),
                                    ),
                            ),
                          );
                        },
                        child: const Text(
                          'DISPATCH SOS',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showCancelRideSheet(
    BuildContext context,
    RideModel ride,
    RideProvider rideProv,
    ResponsiveLayoutHelper layout,
  ) async {
    const reasons = <String>[
      'Driver is taking too long',
      'Need to edit pickup or destination',
      'Want to adjust my offered fare',
      'Driver asked me to cancel',
      'Changed my plans / no longer need a ride',
      'Other reason',
    ];
    String selectedReason = reasons.first;
    final customNoteController = TextEditingController();
    final isDriverAssigned = ride.status == RideStatus.accepted ||
        ride.status == RideStatus.driverArrived ||
        ride.status == RideStatus.inProgress;
    final displayFare = (ride.acceptedFare ?? ride.offeredFare).toInt();

    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppColors.of(context).surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (sheetCtx) {
          final c = AppColors.of(sheetCtx);
          final isDark = Theme.of(sheetCtx).brightness == Brightness.dark;
          return StatefulBuilder(
            builder: (sheetCtx, setSheetState) {
              return SafeArea(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Padding(
                      padding: EdgeInsets.only(
                        left: layout.scale(20),
                        right: layout.scale(20),
                        top: layout.scale(14),
                        bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + layout.scale(18),
                      ),
                      child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.grey.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: AppTheme.sunsetCoral.withValues(alpha: 0.14),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.cancel_schedule_send_rounded,
                              color: AppTheme.sunsetCoral,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Cancel this ride?',
                                  style: TextStyle(
                                    fontSize: layout.fontSize(18),
                                    fontWeight: FontWeight.w800,
                                    color: c.textPrimary,
                                  ),
                                ),
                                Text(
                                  isDriverAssigned
                                      ? 'Your driver is assigned. Please review trip info & select a reason.'
                                      : 'Free cancellation while searching for drivers.',
                                  style: TextStyle(
                                    fontSize: layout.fontSize(12),
                                    color: c.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      // Trip Info Summary Card
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isDark ? c.surfaceRaised : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: (isDriverAssigned
                                            ? AppTheme.amberWarning
                                            : AppTheme.emeraldGreen)
                                        .withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    isDriverAssigned
                                        ? 'Status: ${ride.status.displayName}'
                                        : 'Status: Searching Drivers (No Fee)',
                                    style: TextStyle(
                                      fontSize: layout.fontSize(11),
                                      fontWeight: FontWeight.w700,
                                      color: isDriverAssigned
                                          ? AppTheme.amberWarning
                                          : AppTheme.emeraldGreen,
                                    ),
                                  ),
                                ),
                                Text(
                                  'PKR $displayFare • ${ride.distanceKm.toStringAsFixed(1)} km',
                                  style: TextStyle(
                                    fontSize: layout.fontSize(12.5),
                                    fontWeight: FontWeight.w800,
                                    color: c.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                  Icons.radio_button_checked,
                                  size: 15,
                                  color: AppTheme.emeraldGreen,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Pickup: ${ride.pickup.address}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: layout.fontSize(12),
                                      fontWeight: FontWeight.w600,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                  Icons.location_on,
                                  size: 15,
                                  color: AppTheme.sunsetCoral,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Dropoff: ${ride.dropoff.address}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: layout.fontSize(12),
                                      fontWeight: FontWeight.w600,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Your selected pickup, destination, and route will be kept so you can modify your fare or re-request right away.',
                              style: TextStyle(
                                fontSize: layout.fontSize(11),
                                color: c.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Why are you cancelling?',
                        style: TextStyle(
                          fontSize: layout.fontSize(13.5),
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...reasons.map((reason) {
                        final isSelected = selectedReason == reason;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              setSheetState(() {
                                selectedReason = reason;
                              });
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? AppTheme.sunsetCoral.withValues(alpha: 0.1)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isSelected
                                      ? AppTheme.sunsetCoral
                                      : c.border,
                                  width: isSelected ? 1.5 : 1.0,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    isSelected
                                        ? Icons.radio_button_checked_rounded
                                        : Icons.radio_button_off_rounded,
                                    size: 18,
                                    color: isSelected
                                        ? AppTheme.sunsetCoral
                                        : c.textMuted,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      reason,
                                      style: TextStyle(
                                        fontSize: layout.fontSize(13),
                                        fontWeight: isSelected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                      if (selectedReason == 'Other reason') ...[
                        const SizedBox(height: 4),
                        TextField(
                          controller: customNoteController,
                          decoration: const InputDecoration(
                            labelText: 'Additional details (optional)',
                            hintText: 'Tell us why you need to cancel...',
                            isDense: true,
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(sheetCtx).pop(),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 13),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: const Text(
                                'Keep ride',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: () async {
                                final customText = customNoteController.text.trim();
                                final finalReason =
                                    selectedReason == 'Other reason' &&
                                            customText.isNotEmpty
                                        ? 'Other: $customText'
                                        : selectedReason;
                                Navigator.of(sheetCtx).pop();
                                await _viewModel.restoreFromCancelledRide(ride);
                                rideProv.cancelRide(finalReason);
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Ride cancelled ($finalReason). You can adjust your route or fare below.',
                                      ),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                }
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppTheme.sunsetCoral,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 13),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: const Icon(Icons.close_rounded, size: 18),
                              label: const Text(
                                'Cancel ride',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  },
);
  } finally {
    customNoteController.dispose();
  }
}

  void _showSignInPromptDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.lock_outline_rounded, color: AppTheme.primaryBlue, size: 24),
            SizedBox(width: 8),
            Text('Sign In Required', style: TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
        content: const Text(
          'Please sign in to request rides and connect with nearby drivers (2% platform fee).',
          style: TextStyle(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryBlue,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () {
              Navigator.pop(ctx);
              PhoneAuthScreen.navigate(context, replace: false);
            },
            child: const Text('Sign In Now'),
          ),
        ],
      ),
    );
  }

  void _handleFemaleCaptainToggle(BuildContext context) {
    final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final user = auth.currentUser;
    final isFemale = user.gender?.toLowerCase() == 'female';

    if (!_viewModel.femaleDriverOnly && !isFemale) {
      _showConfirmFemalePassengerDialog(context, auth);
    } else {
      _viewModel.setFemaleDriverOnly(!_viewModel.femaleDriverOnly);
    }
  }

  void _showConfirmFemalePassengerDialog(BuildContext context, AuthProvider auth) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Row(
          children: [
            Icon(Icons.female_rounded, color: Color(0xFFE91E63), size: 24),
            SizedBox(width: 8),
            Text('Women-Only Mode'),
          ],
        ),
        content: const Text(
          'Women-Only ride matching connects female passengers with verified female captains for safe, comfortable travel.\n\nPlease confirm that you identify as a female passenger to use this filter.',
          style: TextStyle(fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              if (auth.currentUser.id.isNotEmpty) {
                await FirestoreUserService().updateGender(auth.currentUser.id, 'female');
                if (!mounted) return;
                auth.updateUser(auth.currentUser.copyWith(gender: 'female'));
              }
              if (!mounted) return;
              _viewModel.setFemaleDriverOnly(true);
              ScaffoldMessenger.of(this.context).showSnackBar(
                const SnackBar(
                  content: Text('Female Captain filter activated!'),
                  backgroundColor: Color(0xFFE91E63),
                ),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE91E63),
              foregroundColor: Colors.white,
            ),
            child: const Text('I am a Female Passenger'),
          ),
        ],
      ),
    );
  }

  Widget _buildWomenRiderPromoBanner(ResponsiveLayoutHelper layout, AppColors c) {
    if (_isWomenRiderPromoDismissed || _viewModel.femaleDriverOnly) {
      return const SizedBox.shrink();
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF880E4F), Color(0xFF4A148C)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF880E4F).withValues(alpha: 0.3),
            blurRadius: 10,
            offset: const Offset(0, 3),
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
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.female_rounded,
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
                          'Introducing Women-Only Rides',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: layout.fontSize(12.5),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Prefer a female captain? Filter for verified female drivers across Car, Auto Rickshaw & Bike.',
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
                      setState(() => _isWomenRiderPromoDismissed = true);
                      NativeStorageService().setBool('promo_dismissed_women_rider_mode_v1', true);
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
                    onPressed: () => _handleFemaleCaptainToggle(context),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF880E4F),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: Text(
                      'Try Female Captain Filter',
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

  Widget _buildFemaleCaptainFilterPill(ResponsiveLayoutHelper layout, AppColors c) {
    final isEnabled = _viewModel.femaleDriverOnly;
    return InkWell(
      onTap: () => _handleFemaleCaptainToggle(context),
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isEnabled
              ? const Color(0xFFE91E63).withValues(alpha: 0.12)
              : c.surfaceRaised,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isEnabled
                ? const Color(0xFFE91E63)
                : c.border.withValues(alpha: 0.7),
            width: isEnabled ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.female_rounded,
              size: 20,
              color: isEnabled ? const Color(0xFFE91E63) : c.textMuted,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        'Female Captain Only',
                        style: TextStyle(
                          fontSize: layout.fontSize(12.5),
                          fontWeight: FontWeight.w700,
                          color: isEnabled ? const Color(0xFFE91E63) : c.textPrimary,
                        ),
                      ),
                      if (isEnabled) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE91E63),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'Women Only • Verified',
                            style: TextStyle(
                              fontSize: layout.fontSize(9),
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  Text(
                    isEnabled
                        ? 'Matching exclusively with verified female captains'
                        : 'Filter for verified female drivers across Car, Rikshaw & Bike',
                    style: TextStyle(
                      fontSize: layout.fontSize(10.5),
                      color: c.textMuted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Switch(
              value: isEnabled,
              activeThumbColor: const Color(0xFFE91E63),
              onChanged: (_) => _handleFemaleCaptainToggle(context),
            ),
          ],
        ),
      ),
    );
  }
}
