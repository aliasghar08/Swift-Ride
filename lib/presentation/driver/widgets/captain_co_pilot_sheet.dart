import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../../../domain/models/demand_hotspot_model.dart';
import '../../../domain/models/vehicle_type.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/driver_khata_service.dart';
import '../../../services/native/native_audio_service.dart';
import '../../common/ai_consent_dialog.dart';
import '../../view_models/driver_view_model.dart';
import 'captain_rewards_sheet.dart';

class CoPilotRecommendedZone {
  final String name;
  final double lat;
  final double lng;
  final double distanceKm;
  final int repositionFuelCostPkr;
  final String demandLevel;
  final String reason;
  final int avgFarePkr;
  final String source;

  const CoPilotRecommendedZone({
    required this.name,
    required this.lat,
    required this.lng,
    required this.distanceKm,
    required this.repositionFuelCostPkr,
    required this.demandLevel,
    required this.reason,
    this.avgFarePkr = 260,
    this.source = 'predicted',
  });

  factory CoPilotRecommendedZone.fromMap(Map<dynamic, dynamic> map) {
    return CoPilotRecommendedZone(
      name: (map['name'] as String?) ?? 'Pickup Zone',
      lat: (map['lat'] as num?)?.toDouble() ?? 31.2681,
      lng: (map['lng'] as num?)?.toDouble() ?? 72.3181,
      distanceKm: (map['distanceKm'] as num?)?.toDouble() ?? 1.0,
      repositionFuelCostPkr:
          (map['repositionFuelCostPkr'] as num?)?.round() ?? 20,
      demandLevel: (map['demandLevel'] as String?) ?? 'MEDIUM',
      reason: (map['reason'] as String?) ?? 'High demand zone',
      avgFarePkr: (map['avgFarePkr'] as num?)?.round() ?? 260,
      source: (map['source'] as String?) ?? 'predicted',
    );
  }
}

enum CoPilotActionType {
  navigateZone,
  enableAutoAccept,
  enableSharedPooling,
  viewWaiverTarget,
}

class CoPilotActionItem {
  final CoPilotActionType type;
  final String title;
  final String subtitle;
  final String ctaLabel;
  final double? targetLat;
  final double? targetLng;
  final String? targetName;

  const CoPilotActionItem({
    required this.type,
    required this.title,
    required this.subtitle,
    required this.ctaLabel,
    this.targetLat,
    this.targetLng,
    this.targetName,
  });

  factory CoPilotActionItem.fromMap(Map<dynamic, dynamic> map) {
    final rawType = (map['type'] as String?) ?? 'NAVIGATE_ZONE';
    final type = switch (rawType) {
      'ENABLE_AUTO_ACCEPT' => CoPilotActionType.enableAutoAccept,
      'ENABLE_SHARED_POOLING' => CoPilotActionType.enableSharedPooling,
      'VIEW_WAIVER_TARGET' => CoPilotActionType.viewWaiverTarget,
      _ => CoPilotActionType.navigateZone,
    };
    return CoPilotActionItem(
      type: type,
      title: (map['title'] as String?) ?? 'Recommended Action',
      subtitle: (map['subtitle'] as String?) ?? '',
      ctaLabel: (map['ctaLabel'] as String?) ?? 'Apply',
      targetLat: (map['targetLat'] as num?)?.toDouble(),
      targetLng: (map['targetLng'] as num?)?.toDouble(),
      targetName: map['targetName'] as String?,
    );
  }
}

class CaptainCoPilotAdvice {
  final String headline;
  final List<CoPilotRecommendedZone> recommendedZones;
  final List<CoPilotActionItem> actionItems;
  final String romanUrduVoiceScript;
  final String source;

  const CaptainCoPilotAdvice({
    required this.headline,
    required this.recommendedZones,
    required this.actionItems,
    required this.romanUrduVoiceScript,
    this.source = 'heuristic',
  });

  factory CaptainCoPilotAdvice.fromMap(Map<dynamic, dynamic> map) {
    final zonesRaw = (map['recommendedZones'] as List?) ?? const [];
    final actionsRaw = (map['actionItems'] as List?) ?? const [];
    return CaptainCoPilotAdvice(
      headline: (map['headline'] as String?) ?? 'Top pickup zones ready',
      recommendedZones: zonesRaw
          .whereType<Map>()
          .map((e) => CoPilotRecommendedZone.fromMap(e))
          .toList(),
      actionItems: actionsRaw
          .whereType<Map>()
          .map((e) => CoPilotActionItem.fromMap(e))
          .toList(),
      romanUrduVoiceScript: (map['romanUrduVoiceScript'] as String?) ??
          'Qareebi pickup zone ki taraf move karein.',
      source: (map['source'] as String?) ?? 'gemini',
    );
  }
}

class CaptainCoPilotService {
  static final CaptainCoPilotService instance = CaptainCoPilotService._();
  CaptainCoPilotService._();

  @visibleForTesting
  Future<Map<String, dynamic>?> Function(Map<String, dynamic> payload)?
      cloudCallerForTesting;

  @visibleForTesting
  Future<bool> Function()? consentCheckerForTesting;

  Future<bool> isConsentGranted() async {
    if (consentCheckerForTesting != null) {
      return consentCheckerForTesting!();
    }
    return AiConsentDialog.isConsentGranted();
  }

  Future<CaptainCoPilotAdvice> fetchAdvice({
    required double driverLat,
    required double driverLng,
    required VehicleType vehicleType,
    required bool isOnline,
    required int weeklyCompletedRides,
    required bool autoAcceptEnabled,
    List<DemandHotspot> hotspots = const [],
    double fuelPrice = 285.0,
  }) async {
    final hasConsent = await isConsentGranted();
    final khata = DriverKhataService().todayKhata;

    if (hasConsent) {
      final payload = <String, dynamic>{
        'driverLat': driverLat,
        'driverLng': driverLng,
        'vehicleType': vehicleType.name,
        'isOnline': isOnline,
        'idleMinutes': 0,
        'todayNetProfitPkr': khata.netCashProfit,
        'todayCompletedTrips': khata.completedTrips,
        'weeklyCompletedRides': weeklyCompletedRides,
        'autoAcceptEnabled': autoAcceptEnabled,
      };
      try {
        Map<String, dynamic>? raw;
        if (cloudCallerForTesting != null) {
          raw = await cloudCallerForTesting!(payload)
              .timeout(const Duration(seconds: 5));
        } else {
          final callable = FirebaseFunctions.instance
              .httpsCallable('getCaptainCoPilotAdvice');
          final res = await callable
              .call<dynamic>(payload)
              .timeout(const Duration(seconds: 5));
          if (res.data is Map) {
            raw = Map<String, dynamic>.from(res.data as Map);
          }
        }
        if (raw != null) {
          return CaptainCoPilotAdvice.fromMap(raw);
        }
      } catch (e) {
        debugPrint('[CaptainCoPilotService] Cloud fallback ($e)');
      }
    }

    return buildLocalHeuristicAdvice(
      driverLat: driverLat,
      driverLng: driverLng,
      vehicleType: vehicleType,
      weeklyCompletedRides: weeklyCompletedRides,
      autoAcceptEnabled: autoAcceptEnabled,
      hotspots: hotspots,
      fuelPrice: fuelPrice,
    );
  }

  static CaptainCoPilotAdvice buildLocalHeuristicAdvice({
    required double driverLat,
    required double driverLng,
    required VehicleType vehicleType,
    required int weeklyCompletedRides,
    required bool autoAcceptEnabled,
    List<DemandHotspot> hotspots = const [],
    double fuelPrice = 285.0,
  }) {
    final kmPerL = switch (vehicleType) {
      VehicleType.bike => 44.0,
      VehicleType.rikshaw => 23.0,
      VehicleType.sevenSeater => 11.0,
      VehicleType.car => 16.0,
    };

    final scored = <({CoPilotRecommendedZone zone, double netOpp})>[];
    for (final h in hotspots.where((e) => !e.isExpired)) {
      final distKm = math.max(
        0.2,
        ((h.distanceToKm(driverLat, driverLng) * 10).round() / 10.0),
      );
      final fuelCost = ((distKm / kmPerL) * fuelPrice).round();
      const avgFare = 260;
      final netOpp = avgFare * (0.7 + h.demandScore * 0.5) - fuelCost;
      scored.add((
        zone: CoPilotRecommendedZone(
          name: 'Hotspot Zone (${h.requestCount} requests)',
          lat: h.lat,
          lng: h.lng,
          distanceKm: distKm,
          repositionFuelCostPkr: fuelCost,
          demandLevel: h.demandScore >= 0.7
              ? 'HIGH'
              : (h.demandScore >= 0.5 ? 'MEDIUM' : 'STEADY'),
          reason: h.requestCount > 0
              ? '${h.requestCount} recent requests nearby'
              : 'Active demand zone',
          avgFarePkr: avgFare,
          source: 'live',
        ),
        netOpp: netOpp,
      ));
    }

    if (scored.isEmpty) {
      const defaultPriors = [
        (name: 'Jhang Saddar Chowk & Bazaar', lat: 31.2681, lng: 72.3181, fare: 260, score: 0.72),
        (name: 'Daewoo & General Bus Stand', lat: 31.2818, lng: 72.3342, fare: 340, score: 0.78),
        (name: 'DHQ Hospital & Medical Hub', lat: 31.2745, lng: 72.3264, fare: 240, score: 0.65),
      ];
      for (final p in defaultPriors) {
        final distKm = math.max(
          0.2,
          ((_haversineKm(driverLat, driverLng, p.lat, p.lng) * 10).round() /
              10.0),
        );
        final fuelCost = ((distKm / kmPerL) * fuelPrice).round();
        final netOpp = p.fare * (0.7 + p.score * 0.5) - fuelCost;
        scored.add((
          zone: CoPilotRecommendedZone(
            name: p.name,
            lat: p.lat,
            lng: p.lng,
            distanceKm: distKm,
            repositionFuelCostPkr: fuelCost,
            demandLevel: p.score >= 0.7 ? 'HIGH' : 'MEDIUM',
            reason: 'Peak commuter stand',
            avgFarePkr: p.fare,
            source: 'predicted',
          ),
          netOpp: netOpp,
        ));
      }
    }

    scored.sort((a, b) => b.netOpp.compareTo(a.netOpp));
    final topZones = scored.take(3).map((e) => e.zone).toList();
    final top = topZones.first;
    final ridesToWaiver = math.max(0, 15 - weeklyCompletedRides);

    final actions = <CoPilotActionItem>[
      CoPilotActionItem(
        type: CoPilotActionType.navigateZone,
        title: 'Move to ${top.name}',
        subtitle:
            '${top.distanceKm} km away · Est. fuel PKR ${top.repositionFuelCostPkr}',
        ctaLabel: 'Go Now',
        targetLat: top.lat,
        targetLng: top.lng,
        targetName: top.name,
      ),
      if (!autoAcceptEnabled)
        const CoPilotActionItem(
          type: CoPilotActionType.enableAutoAccept,
          title: 'Enable ±5% AI Auto-Accept',
          subtitle: 'Auto-lock fair rides during rush hour without tapping',
          ctaLabel: 'Enable Now',
        )
      else
        const CoPilotActionItem(
          type: CoPilotActionType.enableSharedPooling,
          title: 'Show Live Demand Hotspots',
          subtitle: 'AI Auto-Accept is active · Keep hotspot rings visible',
          ctaLabel: 'Toggle Map',
        ),
      if (ridesToWaiver > 0)
        CoPilotActionItem(
          type: CoPilotActionType.viewWaiverTarget,
          title: '$ridesToWaiver rides to 0% Fee Waiver',
          subtitle: 'Complete 15 weekly rides to unlock 0% platform fee waiver',
          ctaLabel: 'View Progress',
        ),
    ];

    return CaptainCoPilotAdvice(
      headline:
          'Best pickup opportunity ${top.distanceKm} km away at ${top.name}',
      recommendedZones: topZones,
      actionItems: actions,
      romanUrduVoiceScript:
          'Abhi ${top.name} par sawariyan zyada hain, ${top.distanceKm} kilometer door. Wahan jaayein aur AI Auto-Accept on karein taake ride miss na ho.',
      source: 'heuristic',
    );
  }

  static double _haversineKm(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const r = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLng = (lng2 - lng1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }
}

class CaptainCoPilotSheet extends StatefulWidget {
  final DriverViewModel viewModel;
  final DriverProvider driverProvider;
  final double driverLat;
  final double driverLng;
  final bool isOnline;
  final ValueChanged<CoPilotRecommendedZone> onNavigateToZone;
  final ValueChanged<String>? onSpeakVoice;

  const CaptainCoPilotSheet({
    super.key,
    required this.viewModel,
    required this.driverProvider,
    required this.driverLat,
    required this.driverLng,
    required this.isOnline,
    required this.onNavigateToZone,
    this.onSpeakVoice,
  });

  static Future<void> show(
    BuildContext context, {
    required DriverViewModel viewModel,
    required DriverProvider driverProvider,
    required double driverLat,
    required double driverLng,
    required bool isOnline,
    required ValueChanged<CoPilotRecommendedZone> onNavigateToZone,
    ValueChanged<String>? onSpeakVoice,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CaptainCoPilotSheet(
        viewModel: viewModel,
        driverProvider: driverProvider,
        driverLat: driverLat,
        driverLng: driverLng,
        isOnline: isOnline,
        onNavigateToZone: onNavigateToZone,
        onSpeakVoice: onSpeakVoice,
      ),
    );
  }

  @override
  State<CaptainCoPilotSheet> createState() => _CaptainCoPilotSheetState();
}

class _CaptainCoPilotSheetState extends State<CaptainCoPilotSheet> {
  CaptainCoPilotAdvice? _advice;
  bool _loading = true;
  bool _consentGranted = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final service = CaptainCoPilotService.instance;
    final granted = await service.isConsentGranted();
    final rawType =
        widget.driverProvider.driverProfile.vehicle.type.toLowerCase();
    final vehicleType = VehicleType.values.firstWhere(
      (v) => v.name.toLowerCase() == rawType,
      orElse: () => VehicleType.car,
    );
    final advice = await service.fetchAdvice(
      driverLat: widget.driverLat,
      driverLng: widget.driverLng,
      vehicleType: vehicleType,
      isOnline: widget.isOnline,
      weeklyCompletedRides:
          widget.driverProvider.driverProfile.weeklyCompletedRides,
      autoAcceptEnabled: widget.viewModel.autoAcceptAiValuedRides,
      hotspots: widget.viewModel.demandHotspots,
    );
    if (!mounted) return;
    setState(() {
      _consentGranted = granted;
      _advice = advice;
      _loading = false;
    });
  }

  Future<void> _handleOptIn() async {
    final allowed = await AiConsentDialog.ensureConsent(context);
    if (!mounted || !allowed) return;
    setState(() => _loading = true);
    await _load();
  }

  void _handleAction(CoPilotActionItem action) {
    switch (action.type) {
      case CoPilotActionType.navigateZone:
        final zone = _advice?.recommendedZones.firstOrNull;
        if (zone != null) {
          Navigator.of(context).pop();
          widget.onNavigateToZone(zone);
        }
        break;
      case CoPilotActionType.enableAutoAccept:
        widget.viewModel.setAutoAcceptMode(AutoAcceptMode.aiValuation);
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('AI Auto-Accept (±5%) enabled!'),
          ),
        );
        break;
      case CoPilotActionType.enableSharedPooling:
        if (!widget.viewModel.showHotspots) {
          widget.viewModel.toggleHotspots();
        }
        Navigator.of(context).pop();
        break;
      case CoPilotActionType.viewWaiverTarget:
        Navigator.of(context).pop();
        CaptainRewardsSheet.show(context, widget.driverProvider);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0F172A) : Colors.white;
    final textColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subColor = isDark ? Colors.white70 : const Color(0xFF475569);

    return Container(
      key: const Key('captain_co_pilot_sheet'),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.only(
        left: 18,
        right: 18,
        top: 12,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: subColor.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: AppTheme.accentTeal.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.psychology_rounded,
                    color: AppTheme.accentTeal,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Captain AI Co-Pilot',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: textColor,
                        ),
                      ),
                      if (_advice != null)
                        Text(
                          _advice!.headline,
                          style: TextStyle(fontSize: 12.5, color: subColor),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (_advice != null)
                  IconButton(
                    key: const Key('copilot_voice_sunein_btn'),
                    tooltip: 'Sunein (Voice Guide)',
                    icon: const Icon(
                      Icons.volume_up_rounded,
                      color: AppTheme.accentCyan,
                    ),
                    onPressed: () {
                      final script = _advice!.romanUrduVoiceScript;
                      if (widget.onSpeakVoice != null) {
                        widget.onSpeakVoice!(script);
                      } else {
                        NativeAudioService().speak(script);
                      }
                    },
                  ),
              ],
            ),
            const SizedBox(height: 14),

            // Inline 1-tap AI Data Sharing opt-in card
            if (!_consentGranted) ...[
              Container(
                key: const Key('copilot_inline_opt_in_card'),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.accentTeal.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: AppTheme.accentTeal.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.auto_awesome, color: AppTheme.accentTeal),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Turn on Cloud Gemini AI for live surge briefings & Roman Urdu voice tips.',
                        style: TextStyle(fontSize: 12.5, color: textColor),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: _handleOptIn,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.accentTeal,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                      ),
                      child: const Text(
                        'Enable AI Co-Pilot',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
            ],

            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_advice != null) ...[
              // Section A: Where Rides Are & Where to Go
              Text(
                'WHERE RIDES ARE • TOP ZONES',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: subColor,
                ),
              ),
              const SizedBox(height: 8),
              ...List.generate(_advice!.recommendedZones.length, (i) {
                final z = _advice!.recommendedZones[i];
                final badgeColor = z.demandLevel == 'HIGH'
                    ? AppTheme.emeraldGreen
                    : (z.demandLevel == 'MEDIUM'
                        ? AppTheme.amberWarning
                        : AppTheme.accentCyan);
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.05)
                        : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: subColor.withValues(alpha: 0.18),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    z.name,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                      color: textColor,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    z.demandLevel,
                                    style: TextStyle(
                                      color: badgeColor,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${z.distanceKm} km · Fuel ~PKR ${z.repositionFuelCostPkr} · ${z.reason}',
                              style: TextStyle(fontSize: 12, color: subColor),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        key: Key('copilot_go_now_$i'),
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onNavigateToZone(z);
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppTheme.primaryBlue,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text(
                          'Go Now',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),

              const SizedBox(height: 10),

              // Section B: What to Do Right Now
              Text(
                'WHAT TO DO RIGHT NOW',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: subColor,
                ),
              ),
              const SizedBox(height: 8),
              ...List.generate(_advice!.actionItems.length, (i) {
                final item = _advice!.actionItems[i];
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.04)
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.title,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                                color: textColor,
                              ),
                            ),
                            if (item.subtitle.isNotEmpty)
                              Text(
                                item.subtitle,
                                style: TextStyle(fontSize: 12, color: subColor),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: Key('copilot_action_$i'),
                        onPressed: () => _handleAction(item),
                        child: Text(
                          item.ctaLabel,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),

              const SizedBox(height: 6),

              // Section C: Roman Urdu Voice Briefing ("Sunein")
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  icon: const Icon(
                    Icons.record_voice_over_rounded,
                    color: AppTheme.accentCyan,
                  ),
                  label: Text(
                    'Sunein (Voice Guide)',
                    style: TextStyle(
                      color: textColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: () {
                    final script = _advice!.romanUrduVoiceScript;
                    if (widget.onSpeakVoice != null) {
                      widget.onSpeakVoice!(script);
                    } else {
                      NativeAudioService().speak(script);
                    }
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
