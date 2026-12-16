import 'dart:async';
import 'dart:math' as math;
import '../../core/utils/lru_memoizer.dart';
import '../../services/native/cloud_functions_client.dart';
import 'package:flutter/foundation.dart';
import '../../domain/models/cargo_details_model.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../domain/models/vehicle_type.dart';

class BidMatchOutlook {
  final double probability;
  final String tier; // 'high' | 'moderate' | 'low'
  final String label;
  final int suggestedBoostPkr;

  const BidMatchOutlook({
    required this.probability,
    required this.tier,
    required this.label,
    required this.suggestedBoostPkr,
  });
}

class SharedFareRecalculationResult {
  final List<SharedPassengerLeg> legs;
  final double totalDriverGross;
  final double totalFuelCost;
  final double totalMaintenanceCost;
  final double directCostFloor;
  final double driverNetProfit;

  const SharedFareRecalculationResult({
    required this.legs,
    required this.totalDriverGross,
    required this.totalFuelCost,
    required this.totalMaintenanceCost,
    required this.directCostFloor,
    required this.driverNetProfit,
  });
}

class _CachedEconomicsEntry {
  final TripEconomics economics;
  final DateTime cachedAt;
  const _CachedEconomicsEntry(this.economics, this.cachedAt);
}

/// Hybrid Cloud + Pure-Dart Trip Economics & Pricing Service.
///
/// Primary path invokes the Gen 2 `predictTripEconomics` Cloud Function
/// (3-second timeout, 2-minute in-memory quote cache) and falls back
/// seamlessly to calibrated Pakistani vehicle physics (`calculateDeterministicEconomics`)
/// whenever offline, unauthenticated, or timed out.
class PricingMLService {
  static final PricingMLService instance = PricingMLService._internal();
  factory PricingMLService() => instance;
  PricingMLService._internal();

  static const Duration _cacheTtl = Duration(minutes: 2);
  static const Duration _cloudTimeout = Duration(seconds: 3);

  final Map<String, _CachedEconomicsEntry> _quoteCache = {};
  final LruMemoizer<Object, TripEconomics> _deterministicCache =
      LruMemoizer<Object, TripEconomics>(
    maxEntries: 128,
    ttl: const Duration(minutes: 5),
  );
  @visibleForTesting
  LruMemoizer<Object, TripEconomics> get deterministicCacheForTesting =>
      _deterministicCache;
  String _activeModelVersion = 'cloud_v1';

  String get activeModelVersion => _activeModelVersion;

  /// Optional test hook to simulate Cloud Function responses, errors, or timeouts
  /// without requiring an initialized Firebase app.
  @visibleForTesting
  Future<Map<String, dynamic>?> Function(Map<String, dynamic> payload)?
      cloudCallerForTesting;

  @visibleForTesting
  void clearCacheForTesting() {
    _quoteCache.clear();
    _activeModelVersion = 'cloud_v1';
    cloudCallerForTesting = null;
  }

  /// Recalculates live step-down fares for all PIN-verified onboard passengers
  /// in a shared trip while enforcing the 1.18x direct cost floor and clamping
  /// every passenger's fare to <= their locked [SharedPassengerLeg.soloMaxFare].
  SharedFareRecalculationResult recalculateSharedLegFares({
    required List<SharedPassengerLeg> legs,
    required VehicleType vehicleType,
    required double fuelPricePerL,
    double detourKm = 0.0,
    double? fuelAverageKmPerL,
    double platformFeeRate = 0.02,
  }) {
    if (legs.isEmpty) {
      return const SharedFareRecalculationResult(
        legs: [],
        totalDriverGross: 0,
        totalFuelCost: 0,
        totalMaintenanceCost: 0,
        directCostFloor: 0,
        driverNetProfit: 0,
      );
    }

    final profile = VehiclePoolingProfile.forVehicle(vehicleType);
    final kmPerL = fuelAverageKmPerL ??
        (vehicleType == VehicleType.sevenSeater
            ? 11.5
            : (vehicleType == VehicleType.rikshaw ? 23.0 : 16.0));
    final wearPerKm = vehicleType == VehicleType.sevenSeater
        ? 5.0
        : (vehicleType == VehicleType.rikshaw ? 2.5 : 4.0);

    final verifiedLegs = legs.where((l) => l.pinVerified).toList();
    // If <= 1 passenger is PIN-verified onboard, everyone stays at 100% soloMaxFare.
    if (verifiedLegs.length <= 1) {
      final soloLegs = legs.map((l) {
        final dist = l.totalDistanceKm.clamp(0.5, 120.0);
        final cong = l.congestionRatio.clamp(1.0, 3.0);
        final roadMult = l.roadQuality == 0 ? 1.0 : (l.roadQuality == 1 ? 1.075 : 1.19);
        final acMult = l.acEnabled && vehicleType != VehicleType.rikshaw ? 1.065 : 1.0;
        final fuelShare = (dist / kmPerL) * (1.0 + (cong - 1.0) * 0.35) * roadMult * acMult * fuelPricePerL;
        final fee = (l.soloMaxFare * platformFeeRate * 10).round() / 10.0;
        return l.copyWith(
          currentFare: l.soloMaxFare,
          estimatedFuelSharePkr: (fuelShare * 10).round() / 10.0,
          platformFeePkr: fee,
          driverPayoutSharePkr: l.soloMaxFare - fee,
        );
      }).toList();
      final totalDist = soloLegs.first.totalDistanceKm.clamp(0.5, 120.0);
      final cong = soloLegs.first.congestionRatio.clamp(1.0, 3.0);
      final fuelCost = (totalDist / kmPerL) * (1.0 + (cong - 1.0) * 0.35) * fuelPricePerL;
      final maintCost = totalDist * wearPerKm * (1.0 + (cong - 1.0) * 0.50);
      final gross = soloLegs.fold<double>(0.0, (s, l) => s + l.currentFare);
      final fee = gross * platformFeeRate;
      return SharedFareRecalculationResult(
        legs: soloLegs,
        totalDriverGross: gross,
        totalFuelCost: fuelCost,
        totalMaintenanceCost: maintCost,
        directCostFloor: (fuelCost + maintCost) * 1.18,
        driverNetProfit: gross - fuelCost - maintCost - fee,
      );
    }

    final totalSeatsOnboard =
        verifiedLegs.fold<int>(0, (s, l) => s + l.bookedSeats).clamp(1, profile.maxPassengerSeats);
    final extraPassengers = (totalSeatsOnboard - 1).clamp(0, 6);

    final baseRouteKm = verifiedLegs
        .map((l) => l.soloDistanceKm + l.sharedDistanceKm)
        .reduce(math.max);
    final totalRouteKm = (baseRouteKm + detourKm.clamp(0.0, 15.0)).clamp(0.5, 150.0);

    final avgCongestion = verifiedLegs
            .map((l) => l.congestionRatio.clamp(1.0, 3.0))
            .reduce((a, b) => a + b) /
        verifiedLegs.length;
    final avgRoadMult = verifiedLegs
            .map((l) => l.roadQuality == 0 ? 1.0 : (l.roadQuality == 1 ? 1.075 : 1.19))
            .reduce((a, b) => a + b) /
        verifiedLegs.length;
    final anyAc = verifiedLegs.any((l) => l.acEnabled) && vehicleType != VehicleType.rikshaw;

    // Traffic idle drag + road surface + A/C load + 3.5% payload drag per extra seat
    final trafficFuelMult = 1.0 + (avgCongestion - 1.0) * 0.35;
    final trafficMaintMult = 1.0 + (avgCongestion - 1.0) * 0.50;
    final acMult = anyAc ? 1.065 : 1.0;
    final payloadPenalty = 1.0 + (extraPassengers * 0.035);

    final totalFuelLiters = (totalRouteKm / kmPerL) * trafficFuelMult * avgRoadMult * acMult * payloadPenalty;
    final totalFuelCost = totalFuelLiters * fuelPricePerL;
    final totalMaintCost = totalRouteKm * wearPerKm * trafficMaintMult;
    final directCostFloor = (totalFuelCost + totalMaintCost) * 1.18;

    final detourCost =
        ((detourKm / kmPerL) * trafficFuelMult * avgRoadMult * acMult * payloadPenalty * fuelPricePerL) +
            (detourKm * wearPerKm * trafficMaintMult);
    final multiStopUplift = profile.multiStopUplift;

    // Compute raw step-down per leg scaled by per-segment traffic & vehicle uplift
    final rawFares = <double>[];
    for (final leg in verifiedLegs) {
      final legTotalKm = math.max(0.5, leg.totalDistanceKm);
      final legTrafficFactor = 1.0 + (leg.congestionRatio.clamp(1.0, 3.0) - 1.0) * 0.12;
      final perKmSolo = (leg.soloMaxFare / legTotalKm) * legTrafficFactor;
      final soloPortion = leg.soloDistanceKm * perKmSolo;
      final sharedDivisor = 1.0 + (totalSeatsOnboard - 1) * 0.42;
      final sharedPortion = (leg.sharedDistanceKm * perKmSolo * multiStopUplift) / sharedDivisor;
      final detourShare = (detourCost * (leg.bookedSeats / totalSeatsOnboard)) * multiStopUplift;
      final raw = ((soloPortion + sharedPortion + detourShare) / 5.0).round() * 5.0;
      rawFares.add(raw.clamp(50.0, leg.soloMaxFare));
    }

    // Enforce 1.18x direct cost floor across combined trip using 1D DP over
    // 5-PKR increments (respecting each passenger's soloMaxFare ceiling).
    double sumFares = rawFares.fold(0.0, (s, v) => s + v);
    if (sumFares < directCostFloor) {
      final neededUnits = ((directCostFloor - sumFares) / 5.0).ceil();
      final caps = List<int>.generate(
        verifiedLegs.length,
        (i) => math.max(0, ((verifiedLegs[i].soloMaxFare - rawFares[i]) / 5.0).floor()),
      );
      final totalCap = caps.fold<int>(0, (s, c) => s + c);
      final targetUnits = math.min(neededUnits, totalCap);

      if (targetUnits > 0) {
        // 1D DP minimizing sum-of-squares step-up across verified passengers.
        const inf = 1 << 29;
        var dp = List<int>.filled(targetUnits + 1, inf);
        dp[0] = 0;
        final choices = List.generate(
          verifiedLegs.length,
          (_) => List<int>.filled(targetUnits + 1, 0),
        );

        for (var i = 0; i < verifiedLegs.length; i++) {
          final nextDp = List<int>.filled(targetUnits + 1, inf);
          final cap = caps[i];
          for (var u = 0; u <= targetUnits; u++) {
            if (dp[u] >= inf) continue;
            final maxAdd = math.min(cap, targetUnits - u);
            for (var add = 0; add <= maxAdd; add++) {
              final cost = dp[u] + add * add;
              if (cost < nextDp[u + add]) {
                nextDp[u + add] = cost;
                choices[i][u + add] = add;
              }
            }
          }
          dp = nextDp;
        }

        var rem = targetUnits;
        for (var i = verifiedLegs.length - 1; i >= 0; i--) {
          final add = choices[i][rem];
          rawFares[i] = math.min(verifiedLegs[i].soloMaxFare, rawFares[i] + add * 5.0);
          rem -= add;
        }
        sumFares = rawFares.fold(0.0, (s, v) => s + v);
      }
    }

    final updatedLegs = <SharedPassengerLeg>[];
    var vIdx = 0;
    for (final leg in legs) {
      if (!leg.pinVerified) {
        final fee = (leg.soloMaxFare * platformFeeRate * 10).round() / 10.0;
        updatedLegs.add(leg.copyWith(
          currentFare: leg.soloMaxFare,
          platformFeePkr: fee,
          driverPayoutSharePkr: leg.soloMaxFare - fee,
        ));
      } else {
        final fare = rawFares[vIdx++];
        final fuelShare = (totalFuelCost * (leg.bookedSeats / totalSeatsOnboard) * 10).round() / 10.0;
        final fee = (fare * platformFeeRate * 10).round() / 10.0;
        updatedLegs.add(leg.copyWith(
          currentFare: fare,
          estimatedFuelSharePkr: fuelShare,
          platformFeePkr: fee,
          driverPayoutSharePkr: fare - fee,
        ));
      }
    }

    final fee = sumFares * platformFeeRate;
    return SharedFareRecalculationResult(
      legs: updatedLegs,
      totalDriverGross: sumFares,
      totalFuelCost: totalFuelCost,
      totalMaintenanceCost: totalMaintCost,
      directCostFloor: directCostFloor,
      driverNetProfit: sumFares - totalFuelCost - totalMaintCost - fee,
    );
  }

  /// No-op compatibility initializers (weights now live server-side).
  Future<void> initialize() async {}
  Future<void> initializeEconomics({
    String? otaModelPath,
    Map<String, dynamic>? manifest,
  }) async {}

  /// Synchronous pure-Dart deterministic economics calculation using calibrated
  /// Pakistani vehicle mileage, wear rates, and the 1.18x direct cost floor.
  TripEconomics calculateDeterministicEconomics({
    required double distanceKm,
    required int durationMin,
    int? staticDurationMin,
    required VehicleType vehicleType,
    required int bookedSeats,
    required double fuelPrice,
    String? trafficLevel,
    String? carModel,
    CarEngineTier? carEngineTier,
    int roadCondition = 1,
    bool? acEnabled,
    double? fuelAverageKmPerL,
    double? platformFeeRate,
    int stopCount = 0,
    int extraWaitMin = 0,
  }) {
    final double validDist =
        (distanceKm.isNaN || distanceKm.isInfinite || distanceKm <= 0)
            ? 1.0
            : distanceKm.clamp(0.5, 80.0);
    final double validDur = (durationMin <= 0)
        ? math.max(3.0, validDist * 2.0)
        : durationMin.toDouble();
    final int clampedSeats = bookedSeats.clamp(1, vehicleType.seats);
    final double validFuelPrice =
        (fuelPrice.isNaN || fuelPrice.isInfinite || fuelPrice <= 0)
            ? 285.0
            : fuelPrice.clamp(200.0, 500.0);

    final double congestionRatio = _resolveCongestionRatio(
      validDur: validDur,
      staticDurationMin: staticDurationMin,
      trafficLevel: trafficLevel,
    );

    final _VehiclePhysics physics = _resolveVehiclePhysics(
      vehicleType: vehicleType,
      carModel: carModel,
      carEngineTier: carEngineTier,
      fuelAverageKmPerL: fuelAverageKmPerL,
    );

    final bool effectiveAc = acEnabled ??
        (vehicleType == VehicleType.car ||
            vehicleType == VehicleType.sevenSeater);
    final double validRoad = roadCondition.clamp(0, 2).toDouble();

    final int clampedStops = stopCount.clamp(0, 3);
    final int clampedWaitMin = extraWaitMin.clamp(0, 120);

    final memoKey = (
      (validDist * 10).round(),
      validDur.round(),
      (congestionRatio * 20).round(),
      vehicleType.name,
      validRoad.round(),
      effectiveAc,
      clampedSeats,
      validFuelPrice.round(),
      ((platformFeeRate ?? 0.02) * 1000).round(),
      carEngineTier?.name ?? (carModel ?? ''),
      clampedStops,
      clampedWaitMin,
      fuelAverageKmPerL?.round() ?? 0,
    );

    return _deterministicCache.getOrCompute(memoKey, () {
    final congestionFuelPenalty =
        1.0 + (congestionRatio - 1.0) * 0.23 + (clampedStops * 0.03);
    final roadFuelPenalty =
        validRoad == 0.0 ? 1.0 : (validRoad == 1.0 ? 1.075 : 1.19);
    final acFuelPenalty = effectiveAc
        ? (physics.tier == 2.0
            ? 1.176
            : (physics.tier == 3.0 ? 1.149 : 1.136))
        : 1.0;
    final seatFuelPenalty = 1.0 + (clampedSeats - 1) * 0.035;
    final effectiveKmL = physics.kmPerL /
        (congestionFuelPenalty *
            roadFuelPenalty *
            acFuelPenalty *
            seatFuelPenalty);
    final predictedFuelLiters = (validDist / effectiveKmL).clamp(0.03, 30.0);

    final roadWearMult =
        validRoad == 0.0 ? 1.0 : (validRoad == 1.0 ? 1.20 : 1.45);
    final congestionWearMult =
        1.0 + (congestionRatio - 1.0) * 0.35 + (clampedStops * 0.04);
    final predictedMaintPkr =
        (validDist * physics.wearPerKm * roadWearMult * congestionWearMult)
            .clamp(2.0, 5000.0);

    final baseFare = physics.tier == 0.0
        ? 45.0
        : (physics.tier == 1.0
            ? 80.0
            : (physics.tier == 2.0
                ? 100.0
                : (physics.tier == 3.0
                    ? 110.0
                    : (physics.tier == 5.0 ? 150.0 : 130.0))));
    final kmRate = physics.tier == 0.0
        ? 15.0
        : (physics.tier == 1.0
            ? 25.0
            : (physics.tier == 2.0
                ? 32.0
                : (physics.tier == 3.0
                    ? 36.0
                    : (physics.tier == 5.0 ? 52.0 : 46.0))));
    final minRate = physics.tier == 0.0
        ? 0.3
        : (physics.tier == 1.0
            ? 0.5
            : (physics.tier == 2.0
                ? 0.5
                : (physics.tier == 3.0
                    ? 0.6
                    : (physics.tier == 5.0 ? 1.2 : 1.0))));
    final acSurcharge = effectiveAc ? 1.065 : 1.0;
    final seatBoost =
        clampedSeats > 1 ? (1.0 + (clampedSeats - 1) * 0.04) : 1.0;
    final stopHandlingFee =
        clampedStops * (physics.tier == 0.0 ? 15.0 : 25.0);
    final waitAllowanceFee =
        clampedWaitMin * (physics.tier == 0.0 ? 4.0 : 8.0);
    final rawFare =
        (((baseFare + (validDist * kmRate) + (validDur * minRate)) *
                    acSurcharge) *
                seatBoost) +
            stopHandlingFee +
            waitAllowanceFee;

    final fuelCost =
        ((predictedFuelLiters * validFuelPrice) * 10).round() / 10.0;
    final maintenanceCost = (predictedMaintPkr * 10).round() / 10.0;
    final costFloorMultiplier =
        vehicleType == VehicleType.sevenSeater ? 1.35 : 1.18;
    final directCostFloor = (fuelCost + maintenanceCost) * costFloorMultiplier;
    final minFloor = physics.tier == 0.0
        ? 40.0
        : (physics.tier == 1.0
            ? 60.0
            : (physics.tier == 2.0
                ? 90.0
                : (physics.tier == 3.0
                    ? 100.0
                    : (physics.tier == 5.0 ? 140.0 : 120.0))));
    final safeFare = math.max(rawFare, math.max(directCostFloor, minFloor));
    final roundedFare = ((safeFare / 5.0).round() * 5.0).toDouble();

    final effectiveFeeRate = platformFeeRate ?? 0.02;
    final serviceFee = ((roundedFare * effectiveFeeRate) * 10).round() / 10.0;
    final driverTotalExpenses =
        ((fuelCost + maintenanceCost + serviceFee) * 10).round() / 10.0;
    final driverNetProfit = math.max(
      0.0,
      ((roundedFare - driverTotalExpenses) * 10).round() / 10.0,
    );
    final profitRate =
        validDur > 0 ? ((driverNetProfit / validDur) * 10).round() / 10.0 : 0.0;
    final effectiveMileage = validDist > 0 && predictedFuelLiters > 0
        ? ((validDist / predictedFuelLiters) * 10).round() / 10.0
        : physics.kmPerL;

    return TripEconomics(
      distanceKm: validDist,
      durationMin: validDur,
      totalFare: roundedFare,
      fuelPricePerL: validFuelPrice,
      fuelPriceSource: 'OGRA Live Rate Feed',
      isFuelPriceLive: true,
      vehicleMileageKmPerL: effectiveMileage,
      fuelConsumedLiters: (predictedFuelLiters * 100).round() / 100.0,
      fuelCost: fuelCost,
      maintenanceRatePerKm: physics.wearPerKm,
      maintenanceCost: maintenanceCost,
      serviceCharges: serviceFee,
      driverTotalExpenses: driverTotalExpenses,
      driverNetProfit: driverNetProfit,
      profitPerMinute: profitRate,
      bookedSeats: clampedSeats,
      totalSeats: vehicleType.seats,
      vehicleType: vehicleType,
      isPredictedFromGoogleMaps: true,
      trafficConditionNote: congestionRatio > 1.3
          ? 'Congested traffic flow (~${effectiveMileage.toStringAsFixed(1)} km/L)'
          : 'Normal traffic flow (~${effectiveMileage.toStringAsFixed(1)} km/L)',
      isAiPredicted: false,
      carEngineTier: physics.carEngineTier,
      acEnabled: effectiveAc,
      platformFeeRate: effectiveFeeRate,
      fastAcceptProbability: ((roundedFare - (fuelCost + maintenanceCost)) /
              math.max(fuelCost + maintenanceCost, 10.0))
          .clamp(0.05, 0.99),
    );
    });
  }

  /// Predicts trip economics via the Gen 2 `predictTripEconomics` Cloud Function
  /// with a 2-minute cache and a strict 3-second timeout, falling back cleanly
  /// to [calculateDeterministicEconomics] (`isAiPredicted: false`) offline.
  static double calculateCargoSuggestedFare({
    required double distanceKm,
    required double durationMin,
    required double weightKg,
    bool isFragile = false,
    DeliverySpeedMode speedMode = DeliverySpeedMode.directExpress,
    double fuelPricePerL = 260.0,
  }) {
    final safeDist = distanceKm.isFinite && distanceKm > 0 ? distanceKm : 1.0;
    final safeDur = durationMin.isFinite && durationMin > 0 ? durationMin : (safeDist * 2.4);
    final safeWeight = weightKg.isFinite ? weightKg.clamp(0.1, 25.0) : 1.0;
    final fuelScale = (fuelPricePerL / 260.0).clamp(0.85, 1.35);

    final double base;
    final double perKm;
    final double perMin;
    if (safeWeight <= 5.0) {
      base = 80.0;
      perKm = 18.0;
      perMin = 2.5;
    } else if (safeWeight <= 12.0) {
      base = 110.0;
      perKm = 22.0;
      perMin = 3.0;
    } else {
      base = 160.0;
      perKm = 28.0;
      perMin = 3.5;
    }

    final fragileSurcharge = isFragile ? 40.0 : 0.0;
    final raw = base + (safeDist * perKm * fuelScale) + (safeDur * perMin) + fragileSurcharge;
    final discounted = speedMode == DeliverySpeedMode.routeSaverBatch ? raw * 0.80 : raw;
    final rounded = ((discounted / 10.0).round() * 10).toDouble();
    return rounded < 100.0 ? 100.0 : rounded;
  }

  /// Calculates combined net payout vs incremental fuel cost for accepting a 2nd batch parcel.
  static ({
    double combinedGrossPkr,
    double incrementalFuelPkr,
    double combinedNetProfitPkr,
  }) calculateBatchIncrementalEconomics({
    required double firstOrderFarePkr,
    required double secondOrderFarePkr,
    required double baseRouteDistanceKm,
    required double detourDistanceKm,
    required VehicleType vehicleType,
    double fuelPricePerL = 260.0,
  }) {
    final kmPerL = vehicleType == VehicleType.bike
        ? 45.0
        : (vehicleType == VehicleType.rikshaw ? 28.0 : 14.0);
    final totalFuelPkr = ((baseRouteDistanceKm + detourDistanceKm) / kmPerL) * fuelPricePerL;
    final incrementalFuelPkr = (detourDistanceKm / kmPerL) * fuelPricePerL;
    final combinedGrossPkr = firstOrderFarePkr + secondOrderFarePkr;
    final combinedNetProfitPkr = combinedGrossPkr - totalFuelPkr;
    return (
      combinedGrossPkr: combinedGrossPkr,
      incrementalFuelPkr: double.parse(incrementalFuelPkr.toStringAsFixed(1)),
      combinedNetProfitPkr: double.parse(combinedNetProfitPkr.toStringAsFixed(1)),
    );
  }

  Future<TripEconomics> predictTripEconomics({
    required double distanceKm,
    required int durationMin,
    int? staticDurationMin,
    required VehicleType vehicleType,
    required int bookedSeats,
    required double fuelPrice,
    String? trafficLevel,
    String? carModel,
    CarEngineTier? carEngineTier,
    int roadCondition = 1,
    bool? acEnabled,
    double? fuelAverageKmPerL,
    double? platformFeeRate,
    double? pickupLat,
    double? pickupLng,
    int stopCount = 0,
    int extraWaitMin = 0,
    int? hourOfDay,
    double approachDistanceKm = 0.0,
  }) async {
    final baseline = calculateDeterministicEconomics(
      distanceKm: distanceKm,
      durationMin: durationMin,
      staticDurationMin: staticDurationMin,
      vehicleType: vehicleType,
      bookedSeats: bookedSeats,
      fuelPrice: fuelPrice,
      trafficLevel: trafficLevel,
      carModel: carModel,
      carEngineTier: carEngineTier,
      roadCondition: roadCondition,
      acEnabled: acEnabled,
      fuelAverageKmPerL: fuelAverageKmPerL,
      platformFeeRate: platformFeeRate,
      stopCount: stopCount,
      extraWaitMin: extraWaitMin,
    );

    final congestionRatio = _resolveCongestionRatio(
      validDur: baseline.durationMin,
      staticDurationMin: staticDurationMin,
      trafficLevel: trafficLevel,
    );
    final physics = _resolveVehiclePhysics(
      vehicleType: vehicleType,
      carModel: carModel,
      carEngineTier: carEngineTier,
      fuelAverageKmPerL: fuelAverageKmPerL,
    );
    final effectiveAc = baseline.acEnabled ?? false;
    final validRoad = roadCondition.clamp(0, 2);

    final cacheKey = [
      baseline.distanceKm.toStringAsFixed(1),
      baseline.durationMin.round(),
      congestionRatio.toStringAsFixed(2),
      physics.tier.toStringAsFixed(0),
      validRoad,
      effectiveAc ? 1 : 0,
      baseline.bookedSeats,
      baseline.fuelPricePerL.round(),
    ].join('|');

    final cached = _quoteCache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.cachedAt) < _cacheTtl) {
      return cached.economics;
    }

    final payload = <String, dynamic>{
      'distanceKm': baseline.distanceKm,
      'durationMin': baseline.durationMin,
      'congestionRatio': congestionRatio,
      'vehicleTier': physics.tier,
      'roadCondition': validRoad,
      'acEnabled': effectiveAc ? 1 : 0,
      'bookedSeats': baseline.bookedSeats,
      'fuelPrice': baseline.fuelPricePerL,
      if (pickupLat != null && pickupLng != null) ...{
        'pickupLat': pickupLat,
        'pickupLng': pickupLng,
      },
      'hourOfDay': hourOfDay ?? DateTime.now().hour,
      'approachDistanceKm': approachDistanceKm,
    };

    try {
      Map<String, dynamic>? response;
      if (cloudCallerForTesting != null) {
        response = await cloudCallerForTesting!(payload).timeout(_cloudTimeout);
      } else {
        final result = await CloudFunctionsClient.instance.call<dynamic>(
          'predictTripEconomics',
          payload,
          _cloudTimeout,
        );
        if (result is Map) {
          response = Map<String, dynamic>.from(result);
        }
      }

      if (response == null) return baseline;

      final fuelLiters =
          ((response['predictedFuelLiters'] as num?)?.toDouble() ??
                  baseline.fuelConsumedLiters)
              .clamp(0.03, 50.0);
      final maintPkr =
          ((response['predictedMaintenancePkr'] as num?)?.toDouble() ??
                  baseline.maintenanceCost)
              .clamp(2.0, 5000.0);
      final serverFuelPrice =
          (response['fuelPrice'] as num?)?.toDouble() ?? baseline.fuelPricePerL;
      final rawServerFare =
          (response['predictedFarePkr'] as num?)?.toDouble() ??
              baseline.totalFare;
      final serverVersion = response['modelVersion'] as String?;
      if (serverVersion != null && serverVersion.isNotEmpty) {
        _activeModelVersion = serverVersion;
      }

      final fuelCost =
          ((fuelLiters * serverFuelPrice) * 10).round() / 10.0;
      final maintenanceCost = (maintPkr * 10).round() / 10.0;
      final costFloorMult =
          vehicleType == VehicleType.sevenSeater ? 1.35 : 1.18;
      final costFloor = (fuelCost + maintenanceCost) * costFloorMult;
      final safeFare = math.max(rawServerFare, costFloor);
      final roundedFare = ((safeFare / 5.0).round() * 5.0).toDouble();

      final effectiveFeeRate = platformFeeRate ?? 0.02;
      final serviceFee =
          ((roundedFare * effectiveFeeRate) * 10).round() / 10.0;
      final driverTotalExpenses =
          ((fuelCost + maintenanceCost + serviceFee) * 10).round() / 10.0;
      final driverNetProfit = math.max(
        0.0,
        ((roundedFare - driverTotalExpenses) * 10).round() / 10.0,
      );
      final profitRate = baseline.durationMin > 0
          ? ((driverNetProfit / baseline.durationMin) * 10).round() / 10.0
          : 0.0;
      final effectiveMileage = baseline.distanceKm > 0 && fuelLiters > 0
          ? ((baseline.distanceKm / fuelLiters) * 10).round() / 10.0
          : physics.kmPerL;

      final cloudEconomics = TripEconomics(
        distanceKm: baseline.distanceKm,
        durationMin: baseline.durationMin,
        totalFare: roundedFare,
        fuelPricePerL: serverFuelPrice,
        fuelPriceSource: 'OGRA Live Rate Feed',
        isFuelPriceLive: true,
        vehicleMileageKmPerL: effectiveMileage,
        fuelConsumedLiters: (fuelLiters * 100).round() / 100.0,
        fuelCost: fuelCost,
        maintenanceRatePerKm: physics.wearPerKm,
        maintenanceCost: maintenanceCost,
        serviceCharges: serviceFee,
        driverTotalExpenses: driverTotalExpenses,
        driverNetProfit: driverNetProfit,
        profitPerMinute: profitRate,
        bookedSeats: baseline.bookedSeats,
        totalSeats: vehicleType.seats,
        vehicleType: vehicleType,
        isPredictedFromGoogleMaps: true,
        trafficConditionNote: baseline.trafficConditionNote,
        isAiPredicted: (response['isAiPredicted'] as bool?) ?? true,
        carEngineTier: physics.carEngineTier,
        acEnabled: effectiveAc,
        platformFeeRate: effectiveFeeRate,
        fastAcceptProbability:
            (response['fastAcceptProbability'] as num?)?.toDouble() ??
                baseline.fastAcceptProbability,
      );

      _quoteCache[cacheKey] =
          _CachedEconomicsEntry(cloudEconomics, DateTime.now());
      return cloudEconomics;
    } on TimeoutException catch (e) {
      debugPrint('[PricingMLService] Cloud timeout ($e), using Dart fallback.');
      return baseline;
    } on AppFunctionException catch (e) {
      debugPrint(
        '[PricingMLService] Cloud error (${e.code}), using Dart fallback.',
      );
      return baseline;
    } catch (e) {
      debugPrint('[PricingMLService] Cloud fallback ($e).');
      return baseline;
    }
  }

  /// Synchronous/async calibrated fare bid prediction using deterministic physics.
  Future<double> predictSuggestedBid({
    required double distanceKm,
    double? timeOfDayHours,
    double isRaining = 0.0,
    double trafficMultiplier = 1.15,
    VehicleType vehicleType = VehicleType.car,
    String? carModel,
    CarEngineTier? carEngineTier,
    double? fuelAverageKmPerL,
  }) async {
    final validDist =
        (distanceKm.isNaN || distanceKm.isInfinite || distanceKm <= 0)
            ? 1.0
            : distanceKm.clamp(0.5, 80.0);
    final validTraffic = (trafficMultiplier.isNaN ||
            trafficMultiplier.isInfinite ||
            trafficMultiplier <= 0)
        ? 1.15
        : trafficMultiplier.clamp(0.8, 3.0);
    final validRain =
        (isRaining.isNaN || isRaining.isInfinite || isRaining <= 0)
            ? 0.0
            : isRaining.clamp(0.0, 1.0);
    final estDur = math.max(3, (validDist * 2.0 * validTraffic).round());
    final econ = calculateDeterministicEconomics(
      distanceKm: validDist,
      durationMin: estDur,
      vehicleType: vehicleType,
      bookedSeats: 1,
      fuelPrice: 285.0,
      carModel: carModel,
      carEngineTier: carEngineTier,
      fuelAverageKmPerL: fuelAverageKmPerL,
    );
    final weatherMult = validRain > 0 ? 1.08 : 1.0;
    final bidFloor = vehicleType == VehicleType.bike
        ? 70.0
        : (vehicleType == VehicleType.rikshaw ? 90.0 : 120.0);
    final adjusted = math.max(bidFloor, econ.totalFare * weatherMult);
    return ((adjusted / 5.0).round() * 5.0).toDouble();
  }

  /// Computes the sweet-spot fare for all vehicle categories given route distance.
  Future<Map<VehicleType, double>> computeFaresForAllVehicles({
    required double distanceKm,
    double? timeOfDayHours,
    double isRaining = 0.0,
    double trafficMultiplier = 1.15,
    String? carModel,
    double? fuelAverageKmPerL,
  }) async {
    final results = <VehicleType, double>{};
    for (final vt in VehicleType.values) {
      results[vt] = await predictSuggestedBid(
        distanceKm: distanceKm,
        timeOfDayHours: timeOfDayHours,
        isRaining: isRaining,
        trafficMultiplier: trafficMultiplier,
        vehicleType: vt,
        carModel: carModel,
        fuelAverageKmPerL: fuelAverageKmPerL,
      );
    }
    return results;
  }

  static double _resolveCongestionRatio({
    required double validDur,
    int? staticDurationMin,
    String? trafficLevel,
  }) {
    if (staticDurationMin != null && staticDurationMin > 0) {
      return (validDur / staticDurationMin).clamp(0.9, 2.5);
    }
    if (trafficLevel == 'HEAVY') return 1.65;
    if (trafficLevel == 'SLOW' || trafficLevel == 'MODERATE') return 1.3;
    return 1.0;
  }

  static _VehiclePhysics _resolveVehiclePhysics({
    required VehicleType vehicleType,
    String? carModel,
    CarEngineTier? carEngineTier,
    double? fuelAverageKmPerL,
  }) {
    double tier = 0.0;
    double kmL = 44.0;
    double wear = 1.50;
    CarEngineTier? effectiveCarTier;

    if (vehicleType == VehicleType.bike) {
      tier = 0.0;
      kmL = 44.0;
      wear = 1.50;
    } else if (vehicleType == VehicleType.rikshaw) {
      tier = 1.0;
      kmL = 23.0;
      wear = 2.50;
    } else if (vehicleType == VehicleType.sevenSeater) {
      tier = 5.0;
      kmL = 11.0;
      wear = 5.00;
    } else {
      effectiveCarTier = carEngineTier ?? CarEngineTierX.fromCarModel(carModel);
      tier = effectiveCarTier.vehicleTierCode;
      kmL = effectiveCarTier.baseFuelAverageKmPerL;
      wear = effectiveCarTier.baseWearPerKm;
    }

    if (fuelAverageKmPerL != null && fuelAverageKmPerL > 3.0) {
      kmL = fuelAverageKmPerL;
    }

    return _VehiclePhysics(
      tier: tier,
      kmPerL: kmL,
      wearPerKm: wear,
      carEngineTier: effectiveCarTier,
    );
  }

  /// Synchronously evaluates live bid match probability relative to [baselineEconomics]
  /// (or [sweetSpotFarePkr]) as the Passenger adjusts their proposed fare.
  static BidMatchOutlook evaluateBidMatchOutlook({
    required double proposedFarePkr,
    TripEconomics? baselineEconomics,
    double? sweetSpotFarePkr,
    double? fastAcceptProbability,
    double? costFloorPkr,
  }) {
    final fallbackFloor = costFloorPkr ?? baselineEconomics?.costFloor ?? 50.0;
    final rawSweetSpot = sweetSpotFarePkr ?? baselineEconomics?.totalFare ?? 0.0;
    final sweetSpot = rawSweetSpot > 0
        ? rawSweetSpot
        : math.max(50.0, fallbackFloor * 1.15);
    final baseProb = (fastAcceptProbability ??
            baselineEconomics?.fastAcceptProbability ??
            0.72)
        .clamp(0.15, 0.95);
    final deltaRatio =
        sweetSpot > 0 ? (proposedFarePkr - sweetSpot) / sweetSpot : 0.0;
    final adjusted = (baseProb + deltaRatio * 1.15).clamp(0.08, 0.98);

    if (adjusted >= 0.70) {
      return BidMatchOutlook(
        probability: adjusted,
        tier: 'high',
        label: 'High match chance • ~1–3 min',
        suggestedBoostPkr: 0,
      );
    }
    if (adjusted >= 0.42) {
      return BidMatchOutlook(
        probability: adjusted,
        tier: 'moderate',
        label: 'Moderate match chance • ~3–6 min',
        suggestedBoostPkr: 0,
      );
    }
    return BidMatchOutlook(
      probability: adjusted,
      tier: 'low',
      label: 'Low match chance • +PKR 25 boosts speed',
      suggestedBoostPkr: 25,
    );
  }
}

class _VehiclePhysics {
  final double tier;
  final double kmPerL;
  final double wearPerKm;
  final CarEngineTier? carEngineTier;

  const _VehiclePhysics({
    required this.tier,
    required this.kmPerL,
    required this.wearPerKm,
    this.carEngineTier,
  });
}
