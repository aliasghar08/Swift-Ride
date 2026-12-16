import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/navigation_math.dart';
import '../../services/map_service.dart';
import '../../services/native_map_service.dart';
import '../../services/native/native_audio_service.dart';
import '../../services/native/native_device_service.dart';

/// Live Turn-by-Turn Navigation HUD overlay.
///
/// Provides:
/// - Real-time green/navy turn maneuver banner with lane & street guidance.
/// - Next turn distance & directional arrow icons.
/// - Live Speedometer & Traffic Congestion indicator.
/// - Floating "Re-center" pill when user drags the map away.
/// - 3D Driver Perspective vs 2D Overhead map toggle.
/// - Google Maps Live Traffic layer toggle with active indicator.
/// - Automated turn-by-turn voice announcements.
class LiveNavigationHud extends StatefulWidget {
  final bool isDriver;
  final RouteOption? activeRoute;
  final LatLng currentVehicleLocation;
  final double currentSpeedKmh;
  final double heading;
  final String destinationAddress;
  final double remainingDistanceKm;
  final double remainingDurationMin;
  final bool isMapPanned;
  final bool is3DMode;
  final bool isTrafficLayerActive;
  final VoidCallback onRecenter;
  final ValueChanged<bool> onToggle3D;
  final ValueChanged<bool> onToggleTraffic;
  final VoidCallback? onExitNavigation;
  final VoidCallback? onOffRoute;
  final double bottomControlsOffset;
  final double? accuracyMeters;
  final bool isOfferPreview;

  const LiveNavigationHud({
    super.key,
    required this.isDriver,
    required this.activeRoute,
    required this.currentVehicleLocation,
    required this.currentSpeedKmh,
    required this.heading,
    required this.destinationAddress,
    required this.remainingDistanceKm,
    required this.remainingDurationMin,
    required this.isMapPanned,
    required this.is3DMode,
    required this.isTrafficLayerActive,
    required this.onRecenter,
    required this.onToggle3D,
    required this.onToggleTraffic,
    this.onExitNavigation,
    this.onOffRoute,
    this.bottomControlsOffset = 260.0,
    this.accuracyMeters,
    this.isOfferPreview = false,
  });

  @override
  State<LiveNavigationHud> createState() => _LiveNavigationHudState();
}

class _LiveNavigationHudState extends State<LiveNavigationHud> {
  final NativeAudioService _audioService = NativeAudioService();
  final NativeDeviceService _deviceService = NativeDeviceService();

  bool _isVoiceMuted = false;
  int _currentStepIndex = 0;
  final MonotonicStepCursor _stepCursor = MonotonicStepCursor();
  List<LatLng>? _indexedPolyline;
  SpatialPolylineIndex? _spatialIndex;
  final Map<int, Set<int>> _spokenMilestones = {};
  int _consecutiveOffRouteUpdates = 0;
  bool _isOffRoute = false;

  @override
  void didUpdateWidget(covariant LiveNavigationHud oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeRoute?.id != widget.activeRoute?.id) {
      _currentStepIndex = 0;
      _stepCursor.reset();
      _indexedPolyline = null;
      _spatialIndex = null;
      _spokenMilestones.clear();
      _consecutiveOffRouteUpdates = 0;
      _isOffRoute = false;
    }
    if (oldWidget.currentVehicleLocation != widget.currentVehicleLocation ||
        oldWidget.activeRoute?.id != widget.activeRoute?.id) {
      _updateNavigationProgress();
    }
  }

  @override
  void initState() {
    super.initState();
    _updateNavigationProgress(fromInit: true);
  }

  void _updateNavigationProgress({bool fromInit = false}) {
    final route = widget.activeRoute;
    if (route == null) return;

    // 1. Auto-advance step monotonically (O(1) bounded window [idx..idx+2])
    if (route.steps.isNotEmpty) {
      final stepEnds = route.steps
          .map((s) =>
              s.endLocation ??
              (s.stepPoints.isNotEmpty
                  ? s.stepPoints.last
                  : widget.currentVehicleLocation))
          .toList(growable: false);
      _currentStepIndex = _stepCursor.advance(
        widget.currentVehicleLocation,
        stepEnds,
        arrivalThresholdMeters: 30.0,
      );
    }

    // 2. Off-route check (> 55m from polyline for 2 consecutive updates)
    if (route.polylinePoints.length >= 2) {
      final distFromPoly = _minDistanceToPolylineMeters(
        widget.currentVehicleLocation,
        route.polylinePoints,
      );
      if (distFromPoly > 55.0) {
        _consecutiveOffRouteUpdates++;
        if (_consecutiveOffRouteUpdates >= 2 && !_isOffRoute) {
          _isOffRoute = true;
          if (!_isVoiceMuted) {
            _audioService.enqueueVoicePrompt(
              text: 'Off route. Recalculating.',
              priority: VoicePromptPriority.high,
            );
          }
          widget.onOffRoute?.call();
          if (!fromInit && mounted) setState(() {});
        }
      } else {
        _consecutiveOffRouteUpdates = 0;
        if (_isOffRoute) {
          _isOffRoute = false;
          if (!fromInit && mounted) setState(() {});
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.activeRoute;
    final nextStepInfo = _calculateNextStep(route, widget.currentVehicleLocation);
    final nextStep = nextStepInfo.step;
    final thenStep = nextStepInfo.thenStep;
    final distToStepMeters = nextStepInfo.distanceMeters;

    // Trigger voice announcement at 500m, 150m, and 30m milestones
    _maybeAnnounceStep(nextStepInfo);

    final trafficStatus = _getTrafficStatus(route);

    return Stack(
      children: [
        // 1. Top Navigation Card (Turn Guidance Bar + Next+Then + Off-Route)
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: RepaintBoundary(
            child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildTurnGuidanceBanner(
                    context,
                    nextStep: nextStep,
                    thenStep: thenStep,
                    distanceMeters: distToStepMeters,
                    trafficStatus: trafficStatus,
                  ),
                  if (_isOffRoute) ...[
                    const SizedBox(height: 6),
                    Container(
                      key: const Key('hud_off_route_banner'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF991B1B),
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.3),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.alt_route_rounded,
                            color: Colors.white,
                            size: 15,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Off route — Recalculating...',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        ),

        // 2. Floating Action Controls (Re-center, 3D/2D, Traffic Layer)
        AnimatedPositioned(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          right: 14,
          bottom: widget.bottomControlsOffset,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // Re-Center Navigation Floating Pill
              if (widget.isMapPanned) ...[
                _buildRecenterPill(context),
                const SizedBox(height: 12),
              ],

              // 3D / 2D Perspective Toggle
              _buildControlFab(
                heroTag: 'nav_3d_toggle',
                tooltip: widget.is3DMode ? 'Switch to 2D Map' : 'Switch to 3D Navigation',
                icon: widget.is3DMode ? Icons.view_in_ar_rounded : Icons.map_rounded,
                isActive: widget.is3DMode,
                activeColor: AppTheme.accentCyan,
                onPressed: () {
                  _deviceService.triggerHaptic('selection');
                  widget.onToggle3D(!widget.is3DMode);
                },
              ),
              const SizedBox(height: 10),

              // Traffic Layer Toggle
              _buildControlFab(
                heroTag: 'nav_traffic_toggle',
                tooltip: widget.isTrafficLayerActive ? 'Hide Live Traffic' : 'Show Live Traffic',
                icon: Icons.traffic_rounded,
                isActive: widget.isTrafficLayerActive,
                activeColor: Colors.amber,
                onPressed: () {
                  _deviceService.triggerHaptic('selection');
                  widget.onToggleTraffic(!widget.isTrafficLayerActive);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Top Navigation Turn Banner
  Widget _buildTurnGuidanceBanner(
    BuildContext context, {
    required RouteStep? nextStep,
    required RouteStep? thenStep,
    required double distanceMeters,
    required _TrafficStatus trafficStatus,
  }) {
    final maneuver = nextStep?.maneuver ?? 'STRAIGHT';
    final primaryInstruction =
        nextStep?.primaryAction ?? 'Head towards destination';
    final roadName = nextStep?.roadName ?? widget.destinationAddress;
    final landmarkCue = nextStep?.landmarkCue;
    final roundaboutExit = nextStep?.roundaboutExit;
    final highwayCode = nextStep?.highwayCode;
    final isToll = nextStep?.isToll ?? false;

    final distanceStr = MapService.formatDistance(distanceMeters);

    final safeSpeed = (widget.currentSpeedKmh.isNaN ||
            widget.currentSpeedKmh.isInfinite ||
            widget.currentSpeedKmh < 1.5)
        ? 0
        : widget.currentSpeedKmh.round().clamp(0, 180);
    final acc = widget.accuracyMeters;
    final gnssDotColor = (acc != null && acc > 25.0)
        ? Colors.white38
        : (acc != null && acc > 12.0)
            ? const Color(0xFFF59E0B)
            : const Color(0xFF10B981);

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0B1120), // SwiftRide Obsidian Telemetry
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: const Color(0xFF10B981).withValues(alpha: 0.45),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.48),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Procedural Vector Maneuver Indicator
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981).withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: const Color(0xFF10B981),
                    width: 2,
                  ),
                ),
                child: Center(
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: CustomPaint(
                      painter: _ManeuverVectorPainter(
                        maneuver: maneuver,
                        color: const Color(0xFF10B981),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // Distance & Next Street
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      distanceStr,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: 22,
                        letterSpacing: -0.5,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      primaryInstruction,
                      style: const TextStyle(
                        color: Color(0xFFE2E8F0),
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (roadName.isNotEmpty && roadName != primaryInstruction) ...[
                      Text(
                        roadName,
                        style: const TextStyle(
                          color: Color(0xFF06B6D4),
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    if (landmarkCue != null ||
                        roundaboutExit != null ||
                        highwayCode != null ||
                        isToll) ...[
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (roundaboutExit != null)
                            _buildCueBadge(
                              roundaboutExit,
                              AppTheme.accentCyan,
                              Icons.roundabout_left_rounded,
                            ),
                          if (highwayCode != null)
                            _buildCueBadge(
                              highwayCode,
                              const Color(0xFF10B981),
                              Icons.add_road_rounded,
                            ),
                          if (isToll)
                            _buildCueBadge(
                              'Toll',
                              const Color(0xFFF59E0B),
                              Icons.toll_rounded,
                            ),
                          if (landmarkCue != null)
                            _buildCueBadge(
                              landmarkCue,
                              const Color(0xFFFBBF24),
                              Icons.place_rounded,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              // Speedometer Chip & Voice Mute Toggle
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // Real-Time GNSS Speedometer or Offer Preview Pill
                  if (widget.isOfferPreview)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0B1120),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Text(
                        'Offer Preview • Est. ${widget.remainingDurationMin.round()} min',
                        style: const TextStyle(
                          color: Color(0xFF06B6D4),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  else
                    RepaintBoundary(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0B1120),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: safeSpeed > 0
                              ? const Color(0xFF10B981)
                              : Colors.white24,
                          width: 1.0,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            margin: const EdgeInsets.only(right: 5),
                            decoration: BoxDecoration(
                              color: gnssDotColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          Text(
                            '$safeSpeed',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          const SizedBox(width: 3),
                          const Text(
                            'km/h',
                            style: TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      ),
                    ),
                  const SizedBox(height: 6),

                  // Mute / Unmute Button
                  InkWell(
                    key: const Key('hud_voice_mute_toggle'),
                    onTap: () {
                      _deviceService.triggerHaptic('selection');
                      setState(() => _isVoiceMuted = !_isVoiceMuted);
                      if (_isVoiceMuted) _audioService.stop();
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        _isVoiceMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                        color: _isVoiceMuted ? Colors.white38 : AppTheme.accentCyan,
                        size: 20,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          if (thenStep != null) ...[
            const SizedBox(height: 8),
            Container(
              key: const Key('hud_then_banner'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Text(
                    'Then',
                    style: TextStyle(
                      color: AppTheme.accentCyan,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    _getManeuverIcon(thenStep.maneuver),
                    color: Colors.white,
                    size: 15,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${thenStep.primaryAction} in ${thenStep.formattedDistance}',
                      style: const TextStyle(
                        color: Color(0xFFE2E8F0),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 10),
          const Divider(height: 1, color: Colors.white12),
          const SizedBox(height: 8),

          // Bottom Bar: Remaining ETA, Remaining Distance & Live Traffic Status
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // Remaining Time & ETA
              Row(
                children: [
                  Text(
                    '${widget.remainingDurationMin.round()} min',
                    style: TextStyle(
                      color: trafficStatus.color,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '(${MapService.formatDistance(widget.remainingDistanceKm * 1000.0)})',
                    style: const TextStyle(
                      color: Color(0xFF94A3B8),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),

              // Live Traffic Delay Badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: trafficStatus.color.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: trafficStatus.color.withValues(alpha: 0.6),
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: trafficStatus.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      trafficStatus.label,
                      style: TextStyle(
                        color: trafficStatus.color,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Floating "Re-Center" button that pops up when user drags map
  Widget _buildRecenterPill(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          _deviceService.triggerHaptic('heavy');
          widget.onRecenter();
        },
        borderRadius: BorderRadius.circular(24),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: AppTheme.accentCyan,
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: AppTheme.accentCyan.withValues(alpha: 0.3),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.navigation_rounded,
                color: AppTheme.accentCyan,
                size: 18,
              ),
              SizedBox(width: 6),
              Text(
                'Re-center',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Floating Map Controller Button (3D and Traffic toggles)
  Widget _buildControlFab({
    required String heroTag,
    required String tooltip,
    required IconData icon,
    required bool isActive,
    required Color activeColor,
    required VoidCallback onPressed,
  }) {
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: FloatingActionButton.small(
        heroTag: heroTag,
        tooltip: tooltip,
        onPressed: onPressed,
        backgroundColor: const Color(0xFF0F172A),
        foregroundColor: isActive ? activeColor : Colors.white60,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Icon(icon, size: 20),
            if (isActive)
              Positioned(
                top: 4,
                right: 4,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: activeColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCueBadge(String text, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  /// Calculates the next upcoming turn step based on live GPS proximity
  _NextStepInfo _calculateNextStep(RouteOption? route, LatLng vehicleLoc) {
    if (route == null || route.steps.isEmpty) {
      return const _NextStepInfo(
        step: null,
        thenStep: null,
        distanceMeters: 450,
        stepIndex: 0,
      );
    }

    int idx = _currentStepIndex.clamp(0, route.steps.length - 1);
    final currentStep = route.steps[idx];
    final target = currentStep.endLocation ??
        (currentStep.stepPoints.isNotEmpty
            ? currentStep.stepPoints.last
            : currentStep.startLocation);

    double distMeters;
    if (target != null) {
      distMeters = _distanceMeters(vehicleLoc, target);
    } else {
      distMeters = currentStep.effectiveDistanceMeters;
    }

    final thenStep =
        (idx + 1 < route.steps.length) ? route.steps[idx + 1] : null;

    return _NextStepInfo(
      step: currentStep,
      thenStep: thenStep,
      distanceMeters: distMeters > 0 ? distMeters : currentStep.effectiveDistanceMeters,
      stepIndex: idx,
    );
  }

  void _maybeAnnounceStep(_NextStepInfo info) {
    if (_isVoiceMuted || info.step == null) return;
    final spoken = _spokenMilestones.putIfAbsent(info.stepIndex, () => <int>{});
    final dist = info.distanceMeters;

    int? milestone;
    if (dist <= 30 && !spoken.contains(30)) {
      milestone = 30;
    } else if (dist <= 150 && dist > 30 && !spoken.contains(150)) {
      milestone = 150;
    } else if (dist <= 500 && dist > 150 && !spoken.contains(500)) {
      milestone = 500;
    }

    if (milestone != null) {
      spoken.add(milestone);
      final spokenDist = MapService.formatSpokenDistance(dist);
      _audioService.enqueueVoicePrompt(
        text: 'In $spokenDist, ${info.step!.primaryAction}',
        priority: dist <= 40
            ? VoicePromptPriority.high
            : VoicePromptPriority.normal,
      );
    }
  }

  double _minDistanceToPolylineMeters(LatLng p, List<LatLng> polyline) {
    if (polyline.length > 80 && !identical(_indexedPolyline, polyline)) {
      _indexedPolyline = polyline;
      _spatialIndex = SpatialPolylineIndex(polyline);
    }
    return distanceToPolylineMeters(
      p,
      polyline,
      spatialIndex: polyline.length > 80 ? _spatialIndex : null,
    );
  }

  _TrafficStatus _getTrafficStatus(RouteOption? route) {
    if (route == null) {
      return const _TrafficStatus(
        label: 'Fastest Route',
        color: AppTheme.emeraldGreen,
      );
    }

    final delay =
        (route.durationMin - route.staticDurationMin).clamp(0.0, 999.0);
    final isCongested = route.trafficLevel == 'HEAVY' ||
        route.trafficLevel == 'SLOW' ||
        delay >= 2.0;
    if (delay >= 5.0 || route.trafficLevel == 'HEAVY') {
      return _TrafficStatus(
        label: 'Heavy Traffic (+${delay.round()}m)',
        color: const Color(0xFFEF4444), // Red
      );
    } else if (isCongested) {
      return _TrafficStatus(
        label: 'Moderate (+${delay.round()}m)',
        color: const Color(0xFFF59E0B), // Amber
      );
    } else {
      return const _TrafficStatus(
        label: 'Normal Traffic',
        color: AppTheme.emeraldGreen,
      );
    }
  }

  IconData _getManeuverIcon(String maneuver) {
    final m = maneuver.toUpperCase();
    if (m.contains('LEFT')) {
      if (m.contains('SLIGHT')) return Icons.turn_slight_left_rounded;
      if (m.contains('SHARP')) return Icons.turn_sharp_left_rounded;
      if (m.contains('U_TURN') || m.contains('UTURN')) return Icons.u_turn_left_rounded;
      return Icons.turn_left_rounded;
    }
    if (m.contains('RIGHT')) {
      if (m.contains('SLIGHT')) return Icons.turn_slight_right_rounded;
      if (m.contains('SHARP')) return Icons.turn_sharp_right_rounded;
      if (m.contains('U_TURN') || m.contains('UTURN')) return Icons.u_turn_right_rounded;
      return Icons.turn_right_rounded;
    }
    if (m.contains('ROUNDABOUT')) return Icons.roundabout_left_rounded;
    if (m.contains('FORK') || m.contains('RAMP') || m.contains('MERGE')) {
      return Icons.call_split_rounded;
    }
    if (m.contains('ARRIVE')) return Icons.flag_rounded;
    return Icons.straight_rounded;
  }

  double _distanceMeters(LatLng p1, LatLng p2) {
    const r = 6371000.0;
    final dLat = (p2.latitude - p1.latitude) * math.pi / 180.0;
    final dLng = (p2.longitude - p1.longitude) * math.pi / 180.0;
    final lat1 = p1.latitude * math.pi / 180.0;
    final lat2 = p2.latitude * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.sin(dLng / 2) * math.sin(dLng / 2) * math.cos(lat1) * math.cos(lat2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return r * c;
  }
}

class _NextStepInfo {
  final RouteStep? step;
  final RouteStep? thenStep;
  final double distanceMeters;
  final int stepIndex;

  const _NextStepInfo({
    required this.step,
    required this.thenStep,
    required this.distanceMeters,
    required this.stepIndex,
  });
}

class _TrafficStatus {
  final String label;
  final Color color;

  const _TrafficStatus({
    required this.label,
    required this.color,
  });
}

/// Procedural Vienna-Convention-style directional arrow painter for maneuver cues.
class _ManeuverVectorPainter extends CustomPainter {
  final String maneuver;
  final Color color;

  const _ManeuverVectorPainter({
    required this.maneuver,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final m = maneuver.toLowerCase();
    final path = Path();

    if (m.contains('uturn') || m.contains('u-turn')) {
      path.moveTo(w * 0.72, h * 0.85);
      path.lineTo(w * 0.72, h * 0.38);
      path.arcToPoint(
        Offset(w * 0.28, h * 0.38),
        radius: Radius.circular(w * 0.22),
        clockwise: false,
      );
      path.lineTo(w * 0.28, h * 0.72);
      canvas.drawPath(path, stroke);
      _drawArrowHead(canvas, Offset(w * 0.28, h * 0.72), math.pi / 2, stroke);
    } else if (m.contains('roundabout')) {
      canvas.drawCircle(Offset(w * 0.5, h * 0.55), w * 0.22, stroke);
      path.moveTo(w * 0.5, h * 0.88);
      path.lineTo(w * 0.5, h * 0.77);
      path.moveTo(w * 0.5, h * 0.33);
      path.lineTo(w * 0.5, h * 0.14);
      canvas.drawPath(path, stroke);
      _drawArrowHead(canvas, Offset(w * 0.5, h * 0.14), -math.pi / 2, stroke);
    } else if (m.contains('left')) {
      final isSlight = m.contains('slight');
      path.moveTo(w * 0.55, h * 0.85);
      path.lineTo(w * 0.55, h * 0.45);
      if (isSlight) {
        path.lineTo(w * 0.25, h * 0.18);
        canvas.drawPath(path, stroke);
        _drawArrowHead(canvas, Offset(w * 0.25, h * 0.18), -math.pi * 0.75, stroke);
      } else {
        path.lineTo(w * 0.18, h * 0.45);
        canvas.drawPath(path, stroke);
        _drawArrowHead(canvas, Offset(w * 0.18, h * 0.45), math.pi, stroke);
      }
    } else if (m.contains('right')) {
      final isSlight = m.contains('slight');
      path.moveTo(w * 0.45, h * 0.85);
      path.lineTo(w * 0.45, h * 0.45);
      if (isSlight) {
        path.lineTo(w * 0.75, h * 0.18);
        canvas.drawPath(path, stroke);
        _drawArrowHead(canvas, Offset(w * 0.75, h * 0.18), -math.pi * 0.25, stroke);
      } else {
        path.lineTo(w * 0.82, h * 0.45);
        canvas.drawPath(path, stroke);
        _drawArrowHead(canvas, Offset(w * 0.82, h * 0.45), 0.0, stroke);
      }
    } else if (m.contains('arrive') || m.contains('destination')) {
      canvas.drawCircle(Offset(w * 0.5, h * 0.38), w * 0.16, stroke);
      path.moveTo(w * 0.5, h * 0.54);
      path.lineTo(w * 0.5, h * 0.85);
      canvas.drawPath(path, stroke);
    } else {
      // Straight / continue
      path.moveTo(w * 0.5, h * 0.85);
      path.lineTo(w * 0.5, h * 0.16);
      canvas.drawPath(path, stroke);
      _drawArrowHead(canvas, Offset(w * 0.5, h * 0.16), -math.pi / 2, stroke);
    }
  }

  void _drawArrowHead(Canvas canvas, Offset tip, double angle, Paint paint) {
    const headLen = 6.5;
    const spread = 0.55;
    final p1 = Offset(
      tip.dx - headLen * math.cos(angle - spread),
      tip.dy - headLen * math.sin(angle - spread),
    );
    final p2 = Offset(
      tip.dx - headLen * math.cos(angle + spread),
      tip.dy - headLen * math.sin(angle + spread),
    );
    final head = Path()
      ..moveTo(p1.dx, p1.dy)
      ..lineTo(tip.dx, tip.dy)
      ..lineTo(p2.dx, p2.dy);
    canvas.drawPath(head, paint);
  }

  @override
  bool shouldRepaint(covariant _ManeuverVectorPainter oldDelegate) {
    return oldDelegate.maneuver != maneuver || oldDelegate.color != color;
  }
}
