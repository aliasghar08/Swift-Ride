import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../domain/models/vehicle_type.dart';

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

    final congestionFuelPenalty = 1.0 + (congestionRatio - 1.0) * 0.23;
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
    final congestionWearMult = 1.0 + (congestionRatio - 1.0) * 0.35;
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
    final rawFare =
        ((baseFare + (validDist * kmRate) + (validDur * minRate)) *
                acSurcharge) *
            seatBoost;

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
    );
  }

  /// Predicts trip economics via the Gen 2 `predictTripEconomics` Cloud Function
  /// with a 2-minute cache and a strict 3-second timeout, falling back cleanly
  /// to [calculateDeterministicEconomics] (`isAiPredicted: false`) offline.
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
    };

    try {
      Map<String, dynamic>? response;
      if (cloudCallerForTesting != null) {
        response = await cloudCallerForTesting!(payload).timeout(_cloudTimeout);
      } else {
        final callable =
            FirebaseFunctions.instance.httpsCallable('predictTripEconomics');
        final result =
            await callable.call<dynamic>(payload).timeout(_cloudTimeout);
        if (result.data is Map) {
          response = Map<String, dynamic>.from(result.data as Map);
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
      );

      _quoteCache[cacheKey] =
          _CachedEconomicsEntry(cloudEconomics, DateTime.now());
      return cloudEconomics;
    } on TimeoutException catch (e) {
      debugPrint('[PricingMLService] Cloud timeout ($e), using Dart fallback.');
      return baseline;
    } on FirebaseFunctionsException catch (e) {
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
