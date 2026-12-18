import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../../core/provider/custom_provider.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/design_tokens.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../domain/models/driver_profile_model.dart';
import '../../../domain/models/ride_model.dart';
import '../../../domain/models/ride_status.dart';
import '../../../domain/models/trip_economics_model.dart';
import '../../../domain/models/user_role.dart';
import '../../../domain/models/vehicle_type.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/driver_provider.dart';
import '../../../providers/location_provider.dart';
import '../../../providers/ride_provider.dart';
import '../../../services/driver_voice_offer_service.dart';
import '../../../services/ride_dispatch_service.dart';
import '../../widgets/trip_economics_sheet.dart';
import 'ride_offer_countdown_badge.dart';

/// Screen-independent top heads-up incoming ride card mounted at the app root.
///
/// Appears over any screen or tab (Passenger, Live Bids, Radar, Dashboard,
/// Profile, History, Chat) whenever an online driver has eligible incoming
/// `REQUESTED` rides and `DriverHomeScreen` Cockpit is not already displaying
/// the docked card. Never mounts a `NativePlatformMap` or `AdWidget`, and never
/// modifies `drivers/{uid}.isOnline` on Skip or Tuck.
class GlobalIncomingRideOverlay extends StatefulWidget {
  const GlobalIncomingRideOverlay({super.key});

  @override
  State<GlobalIncomingRideOverlay> createState() =>
      _GlobalIncomingRideOverlayState();
}

class _GlobalIncomingRideOverlayState extends State<GlobalIncomingRideOverlay> {
  final Set<String> _recordedViewedIds = <String>{};
  final Set<String> _hapticAlertedIds = <String>{};
  final Map<String, double> _sentOfferFareByRideId = <String, double>{};

  int _selectedIndex = 0;
  bool _isExpanded = false;
  bool _isTucked = false;
  bool _isCustomSheetOpen = false;
  bool _isAccepting = false;
  String? _inFlightRideId;

  @override
  void initState() {
    super.initState();
    MainShellScreen.isDriverCockpitVisible.addListener(_onCockpitVisChanged);
  }

  @override
  void dispose() {
    MainShellScreen.isDriverCockpitVisible.removeListener(_onCockpitVisChanged);
    super.dispose();
  }

  void _onCockpitVisChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  bool _isActiveTripStatus(RideStatus status) {
    return status == RideStatus.accepted ||
        status == RideStatus.driverArrived ||
        status == RideStatus.inProgress;
  }

  @override
  Widget build(BuildContext context) {
    final authProv = CustomChangeNotifierProvider.maybeOf<AuthProvider>(context);
    final driverProv =
        CustomChangeNotifierProvider.maybeOf<DriverProvider>(context);
    final rideProv = CustomChangeNotifierProvider.maybeOf<RideProvider>(context);
    if (authProv == null || driverProv == null || rideProv == null) {
      return const SizedBox.shrink();
    }

    final currentUid = authProv.currentUser.id;
    if (!authProv.isAuthenticated ||
        currentUid.isEmpty ||
        authProv.activeRole == UserRole.admin) {
      return const SizedBox.shrink();
    }

    if (!driverProv.isOnline) {
      return const SizedBox.shrink();
    }

    // Ensure the dispatch stream stays active even if the user opened in
    // Passenger mode without visiting DriverHomeScreen first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      rideProv.watchAvailableRides();
    });

    if (MainShellScreen.isDriverCockpitVisible.value) {
      return const SizedBox.shrink();
    }

    if (rideProv.activeSos != null) {
      return const SizedBox.shrink();
    }

    final activeTrip = rideProv.currentRide;
    if (activeTrip != null &&
        activeTrip.driverId == currentUid &&
        _isActiveTripStatus(activeTrip.status)) {
      return const SizedBox.shrink();
    }

    final driver = driverProv.driverProfile;
    final eligible = rideProv
        .eligibleAvailableRidesFor(driver)
        .where(
          (r) =>
              r.status == RideStatus.requested &&
              r.riderId != currentUid &&
              r.riderId != driver.userId,
        )
        .toList();

    if (eligible.isEmpty) {
      return const SizedBox.shrink();
    }

    if (_selectedIndex >= eligible.length) {
      _selectedIndex = 0;
    }
    final req = eligible[_selectedIndex];

    // Record view & announce voice alert once per unseen ride when outside Cockpit.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_hapticAlertedIds.contains(req.id)) {
        _hapticAlertedIds.add(req.id);
        HapticFeedback.mediumImpact();
      }
      if (!_recordedViewedIds.contains(req.id)) {
        _recordedViewedIds.add(req.id);
        unawaited(rideProv.recordRideViewed(req.id, driverId: currentUid));
      }
      final vType = VehicleTypeX.fromString(driver.vehicle.type);
      final econ = TripEconomics.calculate(
        distanceKm: req.distanceKm,
        durationMin: req.durationMin,
        fare: req.offeredFare,
        vehicleType: vType,
        carModel: driver.vehicle.model,
        platformFeeRate: driverProv.effectivePlatformFeeRate,
      );
      final activeRegion =
          CustomChangeNotifierProvider.maybeOf<LocationProvider>(context)
              ?.activeRegion;
      DriverVoiceOfferService.instance.announceOfferIfEligible(
        req,
        netProfitPkr: econ.driverNetProfit,
        region: activeRegion,
      );
    });

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);
    final vType = VehicleTypeX.fromString(driver.vehicle.type);
    final econ = TripEconomics.calculate(
      distanceKm: req.distanceKm,
      durationMin: req.durationMin,
      fare: req.offeredFare,
      vehicleType: vType,
      carModel: driver.vehicle.model,
      platformFeeRate: driverProv.effectivePlatformFeeRate,
    );
    final aiEst = req.suggestedFare > 0 ? req.suggestedFare : req.offeredFare;
    final sentFare = _sentOfferFareByRideId[req.id];
    final isPaused =
        _isExpanded || _isCustomSheetOpen || (_isAccepting && _inFlightRideId == req.id);
    final fareText = CurrencyFormatter.format(req.offeredFare);

    return SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: GestureDetector(
              onVerticalDragEnd: (details) {
                final v = details.primaryVelocity ?? 0;
                if (v < -250 && !_isTucked) {
                  setState(() {
                    _isTucked = true;
                    _isExpanded = false;
                  });
                } else if (v > 250 && !_isTucked && !_isExpanded) {
                  setState(() => _isExpanded = true);
                }
              },
              child: AnimatedSlide(
                offset: Offset.zero,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: Material(
                  color: Colors.transparent,
                  child: _isTucked
                      ? _buildTuckedPill(
                          count: eligible.length,
                          fareText: fareText,
                          isDark: isDark,
                          c: c,
                        )
                      : _buildOverlayCard(
                          context: context,
                          req: req,
                          eligible: eligible,
                          vType: vType,
                          econ: econ,
                          aiEst: aiEst,
                          sentFare: sentFare,
                          isPaused: isPaused,
                          isDark: isDark,
                          c: c,
                          authProv: authProv,
                          driverProv: driverProv,
                          rideProv: rideProv,
                          driver: driver,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTuckedPill({
    required int count,
    required String fareText,
    required bool isDark,
    required AppColors c,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(24),
      onTap: () => setState(() => _isTucked = false),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xF7111827) : const Color(0xFAFFFFFF),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: AppTheme.emeraldGreen.withValues(alpha: 0.65),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.notifications_active_rounded,
              size: 16,
              color: AppTheme.emeraldGreen,
            ),
            const SizedBox(width: 8),
            Text(
              '$count Request${count == 1 ? '' : 's'} • $fareText',
              style: TextStyle(
                color: isDark ? Colors.white : c.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 18,
              color: isDark ? Colors.white70 : c.textSecondary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverlayCard({
    required BuildContext context,
    required RideModel req,
    required List<RideModel> eligible,
    required VehicleType vType,
    required TripEconomics econ,
    required double aiEst,
    required double? sentFare,
    required bool isPaused,
    required bool isDark,
    required AppColors c,
    required AuthProvider authProv,
    required DriverProvider driverProv,
    required RideProvider rideProv,
    required DriverProfile driver,
  }) {
    final surfaceColor =
        isDark ? const Color(0xF7111827) : const Color(0xFAFFFFFF);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.16)
        : Colors.black.withValues(alpha: 0.10);
    final fareText = CurrencyFormatter.format(req.offeredFare);
    final isInFlight = _isAccepting && _inFlightRideId == req.id;
    final canSmartBidAi = aiEst > req.offeredFare * 1.05;
    final minus20Fare = (req.offeredFare - 20).roundToDouble();
    final canStepDown20 = !canSmartBidAi && minus20Fare >= econ.costFloor;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header Row: Vehicle + Fare | Countdown | Skip | Expand
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    final nextExpanded = !_isExpanded;
                    setState(() => _isExpanded = nextExpanded);
                    if (nextExpanded) {
                      unawaited(
                        rideProv.touchRideActivity(req.id, asDriver: true),
                      );
                    }
                  },
                  child: Row(
                    children: [
                      Icon(
                        vType == VehicleType.bike
                            ? Icons.two_wheeler_rounded
                            : Icons.directions_car_rounded,
                        size: 17,
                        color: AppTheme.emeraldGreen,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '${switch (vType) { VehicleType.bike => 'Bike', VehicleType.rikshaw => 'Rickshaw', VehicleType.car => 'Car', VehicleType.sevenSeater => '7-Seater' }} • $fareText',
                          style: TextStyle(
                            color: isDark ? Colors.white : c.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 13.5,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _isExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 18,
                        color: isDark ? Colors.white70 : c.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
              RideOfferCountdownBadge(
                ride: req,
                clockOffsetMs: rideProv.clockOffsetMs,
                isPaused: isPaused,
                onExpired: () {
                  rideProv.declineIncomingRide(
                    req.id,
                    fallbackDemoDriverId: driver.userId,
                    reason: 'offer_timeout',
                  );
                },
              ),
              const SizedBox(width: 6),
              TextButton.icon(
                onPressed: isInFlight
                    ? null
                    : () => _handleSkip(rideProv, driver, req.id),
                icon: const Icon(Icons.close_rounded, size: 15),
                label: const Text('Skip'),
                style: TextButton.styleFrom(
                  foregroundColor: isDark ? Colors.white70 : c.textSecondary,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 32),
                ),
              ),
            ],
          ),

          const SizedBox(height: 4),
          Text(
            '${req.distanceKm.toStringAsFixed(1)} km • ${req.dropoff.address}',
            style: TextStyle(
              color: isDark ? Colors.white70 : c.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),

          if (_isExpanded) ...[
            if (eligible.length > 1) ...[
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: List.generate(eligible.length, (i) {
                    final item = eligible[i];
                    final selected = i == _selectedIndex;
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(
                          '#${i + 1} • ${CurrencyFormatter.format(item.offeredFare)}',
                          style: const TextStyle(fontSize: 11),
                        ),
                        selected: selected,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _selectedIndex = i),
                      ),
                    );
                  }),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              'Pickup: ${req.pickup.address}',
              style: TextStyle(
                color: isDark ? Colors.white : c.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 6),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                final navCtx = AppRouter.navigatorKey.currentContext;
                if (navCtx == null) return;
                TripEconomicsSheet.show(
                  navCtx,
                  economics: econ,
                  isDriverView: true,
                  acEnabled: vType != VehicleType.bike,
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: (aiEst > req.offeredFare * 1.15
                          ? AppTheme.amberWarning
                          : AppTheme.emeraldGreen)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'Net ${CurrencyFormatter.format(econ.driverNetProfit)} • '
                  'Fuel ${CurrencyFormatter.format(econ.fuelCost)} • '
                  'AI ${CurrencyFormatter.format(aiEst)} ›',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: aiEst > req.offeredFare * 1.15
                        ? AppTheme.amberWarning
                        : AppTheme.emeraldGreen,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ],

          const SizedBox(height: 8),
          if (sentFare != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Sent ${CurrencyFormatter.format(sentFare)} • Waiting',
                    style: const TextStyle(
                      color: AppTheme.amberWarning,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                OutlinedButton(
                  onPressed: isInFlight
                      ? null
                      : () => _openCustomCounterSheet(
                            req: req,
                            initialFare: sentFare,
                            rideProv: rideProv,
                            driver: driver,
                            driverName: authProv.currentUser.fullName,
                            authProv: authProv,
                          ),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 40),
                  ),
                  child: const Text('Edit'),
                ),
                const SizedBox(width: 6),
                ElevatedButton(
                  onPressed: isInFlight
                      ? null
                      : () => _handleAccept(
                            authProv: authProv,
                            rideProv: rideProv,
                            driver: driver,
                            req: req,
                            fare: req.offeredFare,
                          ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.emeraldGreen,
                    foregroundColor: Colors.black,
                    minimumSize: const Size(0, 40),
                  ),
                  child: Text(isInFlight ? 'Matching…' : 'Accept $fareText'),
                ),
              ],
            )
          else if (!_isExpanded)
            SizedBox(
              height: 44,
              child: ElevatedButton(
                onPressed: isInFlight
                    ? null
                    : () => _handleAccept(
                          authProv: authProv,
                          rideProv: rideProv,
                          driver: driver,
                          req: req,
                          fare: req.offeredFare,
                        ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.emeraldGreen,
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  isInFlight ? 'Matching…' : 'Accept $fareText',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            )
          else
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: SizedBox(
                    height: 48,
                    child: ElevatedButton(
                      onPressed: isInFlight
                          ? null
                          : () => _handleAccept(
                                authProv: authProv,
                                rideProv: rideProv,
                                driver: driver,
                                req: req,
                                fare: req.offeredFare,
                              ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.emeraldGreen,
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        isInFlight ? 'Matching…' : 'Accept $fareText',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
                if (canSmartBidAi || canStepDown20) ...[
                  const SizedBox(width: 6),
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: OutlinedButton(
                        onPressed: isInFlight
                            ? null
                            : () {
                                final bidFare = canSmartBidAi
                                    ? (aiEst / 5).round() * 5.0
                                    : minus20Fare;
                                unawaited(
                                  _submitCounter(
                                    rideProv: rideProv,
                                    driver: driver,
                                    driverName: authProv.currentUser.fullName,
                                    rideId: req.id,
                                    fare: bidFare,
                                  ),
                                );
                              },
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          canSmartBidAi
                              ? 'Bid ${CurrencyFormatter.format((aiEst / 5).round() * 5.0)}'
                              : '-Rs 20',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                SizedBox(
                  height: 48,
                  child: OutlinedButton(
                    onPressed: isInFlight
                        ? null
                        : () => _openCustomCounterSheet(
                              req: req,
                              initialFare: math.max(req.offeredFare, aiEst),
                              rideProv: rideProv,
                              driver: driver,
                              driverName: authProv.currentUser.fullName,
                              authProv: authProv,
                            ),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text(
                      'Custom',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _handleAccept({
    required AuthProvider authProv,
    required RideProvider rideProv,
    required DriverProfile driver,
    required RideModel req,
    required double fare,
  }) async {
    if (_isAccepting) return;
    setState(() {
      _isAccepting = true;
      _inFlightRideId = req.id;
    });
    try {
      final outcome = await rideProv.acceptRideAtomically(
        rideId: req.id,
        driver: driver,
        driverName: authProv.currentUser.fullName,
        acceptedFare: fare,
        expectedPhone: authProv.currentUser.phone,
        onRequiresReauth: authProv.markRequiresReauth,
      );
      if (!mounted) return;
      if (outcome == RideAcceptOutcome.accepted) {
        _sentOfferFareByRideId.remove(req.id);
        setState(() {
          _isExpanded = false;
          _isTucked = false;
        });
        authProv.switchRole(UserRole.driver);
        MainShellScreen.requestedDriverTab.value = 0;
        AppRouter.navigatorKey.currentState?.popUntil((r) => r.isFirst);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isAccepting = false;
          _inFlightRideId = null;
        });
      }
    }
  }

  void _handleSkip(RideProvider rideProv, DriverProfile driver, String rideId) {
    _sentOfferFareByRideId.remove(rideId);
    rideProv.declineIncomingRide(
      rideId,
      fallbackDemoDriverId: driver.userId,
      reason: 'driver_declined',
    );
    setState(() {
      _isExpanded = false;
      _selectedIndex = 0;
    });
  }

  Future<void> _submitCounter({
    required RideProvider rideProv,
    required DriverProfile driver,
    required String driverName,
    required String rideId,
    required double fare,
  }) async {
    setState(() {
      _isAccepting = true;
      _inFlightRideId = rideId;
    });
    try {
      final err = await rideProv.submitDriverCounterOffer(
        rideId: rideId,
        driver: driver,
        driverName: driverName,
        counterFare: fare,
      );
      if (mounted && err == null) {
        setState(() => _sentOfferFareByRideId[rideId] = fare);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isAccepting = false;
          _inFlightRideId = null;
        });
      }
    }
  }

  Future<void> _openCustomCounterSheet({
    required RideModel req,
    required double initialFare,
    required RideProvider rideProv,
    required DriverProfile driver,
    required String driverName,
    required AuthProvider authProv,
  }) async {
    final navCtx = AppRouter.navigatorKey.currentContext;
    if (navCtx == null) return;
    setState(() => _isCustomSheetOpen = true);
    unawaited(rideProv.touchRideActivity(req.id, asDriver: true));
    final controller =
        TextEditingController(text: initialFare.round().toString());
    try {
      await showModalBottomSheet<void>(
        context: navCtx,
        useRootNavigator: true,
        isScrollControlled: true,
        builder: (sheetCtx) {
          return StatefulBuilder(
            builder: (ctx, setSheetState) {
              final parsed =
                  (double.tryParse(controller.text.trim()) ?? initialFare)
                      .clamp(50.0, 50000.0);
              final willInstantMatch = parsed <= req.offeredFare;
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  16,
                  16,
                  MediaQuery.viewInsetsOf(ctx).bottom + 16,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Custom Offer',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: controller,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setSheetState(() {}),
                      decoration: const InputDecoration(
                        prefixText: 'PKR ',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [-50, -20, 20, 50].map((delta) {
                        return ActionChip(
                          label: Text('${delta > 0 ? '+' : ''}$delta'),
                          onPressed: () {
                            final next = (parsed + delta).clamp(50.0, 50000.0);
                            controller.text = next.round().toString();
                            setSheetState(() {});
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        if (willInstantMatch) {
                          await _handleAccept(
                            authProv: authProv,
                            rideProv: rideProv,
                            driver: driver,
                            req: req,
                            fare: req.offeredFare,
                          );
                        } else {
                          await _submitCounter(
                            rideProv: rideProv,
                            driver: driver,
                            driverName: driverName,
                            rideId: req.id,
                            fare: parsed,
                          );
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.emeraldGreen,
                        foregroundColor: Colors.black,
                        minimumSize: const Size.fromHeight(48),
                      ),
                      child: Text(
                        willInstantMatch
                            ? 'Accept ${CurrencyFormatter.format(req.offeredFare)}'
                            : 'Send ${CurrencyFormatter.format(parsed)}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } finally {
      controller.dispose();
      if (mounted) {
        setState(() => _isCustomSheetOpen = false);
      }
    }
  }
}
