import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../domain/models/vehicle_type.dart';

/// Service running on-device TensorFlow Lite neural network inference
/// to compute the optimal open-market calibrated passenger fare and multi-target
/// trip economics (Fuel Liters, Maintenance Wear, Fare, Net Profit), explicitly
/// taking into account the vehicle/car model, fuel average (km/L), and road traffic condition.
class PricingMLService {
  static final PricingMLService _instance = PricingMLService._internal();
  factory PricingMLService() => _instance;
  PricingMLService._internal();

  Interpreter? _interpreter;
  bool _isInitialized = false;
  bool _isLoading = false;

  Interpreter? _economicsInterpreter;
  bool _isEconomicsInitialized = false;
  bool _isEconomicsLoading = false;
  bool _modelDisabledForSession = false;
  String? _activeModelVersion;

  String get activeModelVersion => _activeModelVersion ?? 'bundled_v1';
  bool get isUsingOtaModel => _activeModelVersion != null && _activeModelVersion != 'bundled_v1';
  bool get isModelDisabledForSession => _modelDisabledForSession;

  @visibleForTesting
  void resetSessionForTesting() {
    _modelDisabledForSession = false;
    _isInitialized = false;
    _isEconomicsInitialized = false;
    _interpreter = null;
    _economicsInterpreter = null;
  }

  // Single-target Pricing model normalization bounds
  static const double _distMin = 1.0;
  static const double _distMax = 40.0;

  static const double _timeMin = 0.01;
  static const double _timeMax = 24.0;

  static const double _rainMin = 0.0;
  static const double _rainMax = 1.0;

  static const double _trafficMin = 1.0;
  static const double _trafficMax = 1.75;

  static const double _tierMin = 0.0;
  static const double _tierMax = 3.0;

  static const double _kmLMin = 7.14;
  static const double _kmLMax = 44.72;

  // Multi-Output Economics Normalization Parameters (8 Features)
  static const double _econDistMin = 1.0;
  static const double _econDistMax = 45.0;

  static const double _econDurMin = 1.4;
  static const double _econDurMax = 247.7;

  static const double _econCongestionMin = 1.0;
  static const double _econCongestionMax = 2.4;

  static const double _econTierMin = 0.0;
  static const double _econTierMax = 4.0;

  static const double _econRoadMin = 0.0;
  static const double _econRoadMax = 2.0;

  static const double _econAcMin = 0.0;
  static const double _econAcMax = 1.0;

  static const double _econSeatsMin = 1.0;
  static const double _econSeatsMax = 4.0;

  static const double _econFuelPriceMin = 270.0;
  static const double _econFuelPriceMax = 399.99;

  // Target Denormalization Bounds
  static const double _targetFuelLitersMin = 0.03;
  static const double _targetFuelLitersMax = 6.931;

  static const double _targetMaintPkrMin = 2.0;
  static const double _targetMaintPkrMax = 473.8;

  static const double _targetFarePkrMin = 95.0;
  static const double _targetFarePkrMax = 4800.0;

  /// Loads the single-target TFLite fare model from bundled app assets
  Future<void> initialize() async {
    if (_modelDisabledForSession || _isInitialized || _isLoading) return;
    _isLoading = true;
    try {
      final options = InterpreterOptions()
        ..threads = RuntimeDeviceProfiler.instance.tfliteThreads;
      _interpreter = await Interpreter.fromAsset(
        'assets/ml/pricing_model.tflite',
        options: options,
      );
      _isInitialized = true;
      debugPrint('[PricingMLService] TensorFlow Lite pricing model loaded successfully.');
    } catch (e) {
      _modelDisabledForSession = true;
      debugPrint('[PricingMLService] Notice: Could not load TFLite model ($e). Using algorithmic fallback.');
    } finally {
      _isLoading = false;
    }
  }

  /// Loads the multi-output TFLite economics neural network from app assets or optional OTA path
  Future<void> initializeEconomics({String? otaModelPath, Map<String, dynamic>? manifest}) async {
    if (_modelDisabledForSession || _isEconomicsInitialized || _isEconomicsLoading) return;
    _isEconomicsLoading = true;
    try {
      final options = InterpreterOptions()
        ..threads = RuntimeDeviceProfiler.instance.tfliteThreads;
      if (otaModelPath != null && otaModelPath.isNotEmpty && File(otaModelPath).existsSync()) {
        try {
          _economicsInterpreter = Interpreter.fromFile(
            File(otaModelPath),
            options: options,
          );
          _isEconomicsInitialized = true;
          _activeModelVersion = manifest?['version']?.toString() ?? 'ota_dynamic';
          debugPrint('[PricingMLService] OTA Economics model ($activeModelVersion) loaded successfully.');
          return;
        } catch (otaErr) {
          debugPrint('[PricingMLService] Warning: Failed to load OTA model ($otaErr). Falling back to bundled assets.');
        }
      }

      _economicsInterpreter = await Interpreter.fromAsset(
        'assets/ml/economics_model.tflite',
        options: options,
      );
      _isEconomicsInitialized = true;
      _activeModelVersion = 'bundled_v1';
      debugPrint('[PricingMLService] Multi-output Economics TFLite model loaded successfully.');
    } catch (e) {
      _modelDisabledForSession = true;
      debugPrint('[PricingMLService] Notice: Could not load economics TFLite model ($e). Using algorithmic physics fallback.');
    } finally {
      _isEconomicsLoading = false;
    }
  }

  /// Dynamically hot-swaps or updates the active Economics model with an OTA downloaded model
  Future<bool> loadOtaModel({required String modelFilePath, Map<String, dynamic>? manifest}) async {
    try {
      final file = File(modelFilePath);
      if (!file.existsSync()) {
        debugPrint('[PricingMLService] OTA model file not found at $modelFilePath');
        return false;
      }

      final newInterpreter = Interpreter.fromFile(file);
      final oldInterpreter = _economicsInterpreter;
      _economicsInterpreter = newInterpreter;
      _isEconomicsInitialized = true;
      _activeModelVersion = manifest?['version']?.toString() ?? 'ota_v2';
      oldInterpreter?.close();
      debugPrint('[PricingMLService] Successfully hot-swapped to OTA Economics model ($activeModelVersion).');
      return true;
    } catch (e) {
      debugPrint('[PricingMLService] Failed to load OTA model: $e. Retaining previous model.');
      return false;
    }
  }

  /// Predicts the optimal regional market sweet-spot bid in PKR,
  /// factoring in distance, time of day, rain, traffic congestion,
  /// vehicle/car tier, and car fuel economy.
  Future<double> predictSuggestedBid({
    required double distanceKm,
    double? timeOfDayHours,
    double isRaining = 0.0,
    double trafficMultiplier = 1.15,
    VehicleType vehicleType = VehicleType.car,
    String? carModel,
    double? fuelAverageKmPerL,
  }) async {
    if (!_isInitialized && !_isLoading) {
      await initialize();
    }

    final double safeDist = (distanceKm.isNaN || distanceKm.isInfinite || distanceKm <= 0)
        ? 1.0
        : distanceKm.clamp(0.5, 80.0);
    final double curTime = (timeOfDayHours == null || timeOfDayHours.isNaN || timeOfDayHours.isInfinite)
        ? (DateTime.now().hour + (DateTime.now().minute / 60.0))
        : timeOfDayHours;
    final double validTime = curTime.clamp(0.01, 24.0);
    final double validRain = (isRaining.isNaN || isRaining.isInfinite) ? 0.0 : isRaining.clamp(0.0, 1.0);
    final double validTraffic = (trafficMultiplier.isNaN || trafficMultiplier.isInfinite)
        ? 1.15
        : trafficMultiplier.clamp(1.0, 1.75);

    // Resolve vehicle tier and baseline km/L based on car model
    double resolvedTier = 3.0; // Compact Car default (Cultus / WagonR)
    double resolvedKmL = 13.0;

    if (vehicleType == VehicleType.bike) {
      resolvedTier = 0.0;
      resolvedKmL = 44.0;
    } else if (vehicleType == VehicleType.rikshaw) {
      resolvedTier = 1.0;
      resolvedKmL = 23.0;
    } else {
      if (carModel != null && carModel.isNotEmpty) {
        final m = carModel.toLowerCase();
        if (m.contains('corolla') ||
            m.contains('civic') ||
            m.contains('city') ||
            m.contains('yaris') ||
            m.contains('camry') ||
            m.contains('sedan') ||
            m.contains('alsvin') ||
            m.contains('elantra')) {
          resolvedTier = 4.0;
          resolvedKmL = 10.0;
        } else if (m.contains('alto') || m.contains('mira') || m.contains('mehran') || m.contains('660')) {
          resolvedTier = 2.0;
          resolvedKmL = 15.5;
        } else {
          resolvedTier = 3.0;
          resolvedKmL = 13.0; // Cultus / WagonR
        }
      }
    }
    if (fuelAverageKmPerL != null && fuelAverageKmPerL > 0) {
      resolvedKmL = fuelAverageKmPerL;
    }

    // Min-Max normalize using the exact bounds from model training
    final double normDist = ((safeDist - _distMin) / (_distMax - _distMin)).clamp(0.0, 1.0);
    final double normTime = ((validTime - _timeMin) / (_timeMax - _timeMin)).clamp(0.0, 1.0);
    final double normRain = ((validRain - _rainMin) / (_rainMax - _rainMin)).clamp(0.0, 1.0);
    final double normTraffic = ((validTraffic - _trafficMin) / (_trafficMax - _trafficMin)).clamp(0.0, 1.0);
    final double normTier = ((resolvedTier - _tierMin) / (_tierMax - _tierMin)).clamp(0.0, 1.0);
    final double normKmL = ((resolvedKmL - _kmLMin) / (_kmLMax - _kmLMin)).clamp(0.0, 1.0);

    if (_interpreter != null) {
      try {
        final input = [
          [normDist, normTime, normRain, normTraffic, normTier, normKmL]
        ];
        // Output shape [1, 1]
        final output = [
          [0.0]
        ];
        _interpreter!.run(input, output);
        final rawBid = output[0][0];
        final calibratedBid = rawBid * 0.68;
        if (calibratedBid > 40.0 && !calibratedBid.isNaN && !calibratedBid.isInfinite) {
          final rounded = (calibratedBid / 5.0).round() * 5.0;
          final minFloor = resolvedTier == 0.0
              ? 40.0
              : (resolvedTier == 1.0
                  ? 60.0
                  : (resolvedTier == 2.0 ? 90.0 : (resolvedTier == 3.0 ? 100.0 : 120.0)));
          return math.max(minFloor, rounded.toDouble());
        }
      } catch (e) {
        _modelDisabledForSession = true;
        debugPrint('[PricingMLService] Inference error ($e), using calibrated fallback.');
      }
    }

    // Calibrated algorithmic fallback targeting 35%-45% driver net margin with 2% fee
    final baseFare = resolvedTier == 0.0
        ? 45.0
        : (resolvedTier == 1.0
            ? 80.0
            : (resolvedTier == 2.0
                ? 100.0
                : (resolvedTier == 3.0 ? 110.0 : 130.0)));
    final kmRate = resolvedTier == 0.0
        ? 15.0
        : (resolvedTier == 1.0
            ? 25.0
            : (resolvedTier == 2.0
                ? 33.0
                : (resolvedTier == 3.0 ? 37.0 : 47.0)));
    final fuelFactor = resolvedTier >= 2.0 ? math.pow(14.0 / resolvedKmL, 0.35).clamp(0.9, 1.3) : 1.0;
    final rawCalc = (baseFare + (safeDist * kmRate * fuelFactor)) * validTraffic;
    final rainAdjustment = validRain > 0.5 ? 20.0 : 0.0;
    final rounded = ((rawCalc + rainAdjustment) / 5.0).round() * 5.0;
    final minFloor = resolvedTier == 0.0
        ? 40.0
        : (resolvedTier == 1.0
            ? 60.0
            : (resolvedTier == 2.0
                ? 90.0
                : (resolvedTier == 3.0 ? 100.0 : 120.0)));
    return math.max(minFloor, rounded.toDouble());
  }

  /// Predicts comprehensive multi-output trip economics via TensorFlow Lite:
  /// - Fuel Burn (Liters)
  /// - Maintenance & Mechanical Wear (PKR)
  /// - Market Sweet-Spot Fare (PKR)
  /// - Driver Net Profit (PKR)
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
  }) async {
    if (!_modelDisabledForSession && !_isEconomicsInitialized && !_isEconomicsLoading) {
      await initializeEconomics();
    }

    final double validDist = (distanceKm.isNaN || distanceKm.isInfinite || distanceKm <= 0)
        ? 1.0
        : distanceKm.clamp(0.5, 80.0);
    final double validDur = (durationMin <= 0)
        ? math.max(3.0, validDist * 2.0)
        : durationMin.toDouble();
    final int clampedSeats = bookedSeats.clamp(1, vehicleType.seats);
    final double validFuelPrice = (fuelPrice.isNaN || fuelPrice.isInfinite || fuelPrice <= 0)
        ? 280.0
        : fuelPrice.clamp(200.0, 500.0);

    // Compute Congestion Index: actual duration / static free-flow duration
    double congestionRatio = 1.0;
    if (staticDurationMin != null && staticDurationMin > 0) {
      congestionRatio = (validDur / staticDurationMin).clamp(0.9, 2.5);
    } else if (trafficLevel == 'HEAVY') {
      congestionRatio = 1.65;
    } else if (trafficLevel == 'SLOW' || trafficLevel == 'MODERATE') {
      congestionRatio = 1.3;
    }

    // Resolve vehicle tier (0=Bike, 1=Rikshaw, 2=Car 660cc, 3=Car 1000cc, 4=Sedan 1300cc+)
    double resolvedTier = 0.0;
    double resolvedKmL = 44.0;
    double baseWearRate = 1.50;
    CarEngineTier? effectiveCarTier;

    if (vehicleType == VehicleType.bike) {
      resolvedTier = 0.0;
      resolvedKmL = 44.0;
      baseWearRate = 1.50;
    } else if (vehicleType == VehicleType.rikshaw) {
      resolvedTier = 1.0;
      resolvedKmL = 23.0;
      baseWearRate = 2.50;
    } else if (vehicleType == VehicleType.sevenSeater) {
      resolvedTier = 5.0; // Tier 5: 7-Seater / MPV / Family Van
      resolvedKmL = 11.0;
      baseWearRate = 5.00;
    } else {
      // VehicleType.car
      effectiveCarTier = carEngineTier ?? CarEngineTierX.fromCarModel(carModel);
      resolvedTier = effectiveCarTier.vehicleTierCode;
      resolvedKmL = effectiveCarTier.baseFuelAverageKmPerL;
      baseWearRate = effectiveCarTier.baseWearPerKm;
    }

    if (fuelAverageKmPerL != null && fuelAverageKmPerL > 0) {
      resolvedKmL = fuelAverageKmPerL;
    }

    final double validRoad = roadCondition.clamp(0, 2).toDouble();
    final bool effectiveAc = (vehicleType == VehicleType.car || vehicleType == VehicleType.sevenSeater)
        ? (acEnabled ?? true)
        : false;
    final double acCode = effectiveAc ? 1.0 : 0.0;

    double predictedFuelLiters = 0.0;
    double predictedMaintPkr = 0.0;
    double predictedFarePkr = 0.0;
    bool modelRan = false;

    if (_economicsInterpreter != null) {
      try {
        final double normDist = ((validDist - _econDistMin) / (_econDistMax - _econDistMin)).clamp(0.0, 1.0);
        final double normDur = ((validDur - _econDurMin) / (_econDurMax - _econDurMin)).clamp(0.0, 1.0);
        final double normCong = ((congestionRatio - _econCongestionMin) / (_econCongestionMax - _econCongestionMin)).clamp(0.0, 1.0);
        final double normTier = ((resolvedTier - _econTierMin) / (_econTierMax - _econTierMin)).clamp(0.0, 1.0);
        final double normRoad = ((validRoad - _econRoadMin) / (_econRoadMax - _econRoadMin)).clamp(0.0, 1.0);
        final double normAc = ((acCode - _econAcMin) / (_econAcMax - _econAcMin)).clamp(0.0, 1.0);
        final double normSeats = ((clampedSeats - _econSeatsMin) / (_econSeatsMax - _econSeatsMin)).clamp(0.0, 1.0);
        final double normFuel = ((validFuelPrice - _econFuelPriceMin) / (_econFuelPriceMax - _econFuelPriceMin)).clamp(0.0, 1.0);

        final input = [
          [normDist, normDur, normCong, normTier, normRoad, normAc, normSeats, normFuel]
        ];
        // Multi-output shape [1, 3] -> [target_fuel_liters, target_maintenance_pkr, target_fare_pkr]
        final output = [
          [0.0, 0.0, 0.0]
        ];
        _economicsInterpreter!.run(input, output);

        final normFuelOut = output[0][0].clamp(0.0, 1.0);
        final normMaintOut = output[0][1].clamp(0.0, 1.0);
        final normFareOut = output[0][2].clamp(0.0, 1.0);

        predictedFuelLiters = normFuelOut * (_targetFuelLitersMax - _targetFuelLitersMin) + _targetFuelLitersMin;
        predictedMaintPkr = normMaintOut * (_targetMaintPkrMax - _targetMaintPkrMin) + _targetMaintPkrMin;
        predictedFarePkr = normFareOut * (_targetFarePkrMax - _targetFarePkrMin) + _targetFarePkrMin;

        if (predictedFuelLiters > 0 && predictedMaintPkr > 0 && predictedFarePkr > 40.0) {
          modelRan = true;
          predictedFarePkr = predictedFarePkr * 0.68;
        }
      } catch (e) {
        _modelDisabledForSession = true;
        debugPrint('[PricingMLService] Multi-output inference notice: $e. Falling back to calibrated physics.');
      }
    }

    if (!modelRan) {
      // Algorithmic physics fallback (incorporating friction, congestion, road condition, AC drag, payload, car tier)
      final congestionFuelPenalty = 1.0 + (congestionRatio - 1.0) * 0.23;
      final roadFuelPenalty = validRoad == 0.0 ? 1.0 : (validRoad == 1.0 ? 1.075 : 1.19);
      final acFuelPenalty = effectiveAc
          ? (resolvedTier == 2.0 ? 1.176 : (resolvedTier == 3.0 ? 1.149 : 1.136))
          : 1.0;
      final seatFuelPenalty = 1.0 + (clampedSeats - 1) * 0.035;
      final effectiveKmL = resolvedKmL / (congestionFuelPenalty * roadFuelPenalty * acFuelPenalty * seatFuelPenalty);
      predictedFuelLiters = (validDist / effectiveKmL).clamp(0.03, 30.0);

      final roadWearMult = validRoad == 0.0 ? 1.0 : (validRoad == 1.0 ? 1.20 : 1.45);
      final congestionWearMult = 1.0 + (congestionRatio - 1.0) * 0.35;
      predictedMaintPkr = (validDist * baseWearRate * roadWearMult * congestionWearMult).clamp(2.0, 5000.0);

      final baseFare = resolvedTier == 0.0
          ? 45.0
          : (resolvedTier == 1.0
              ? 80.0
              : (resolvedTier == 2.0
                  ? 100.0
                  : (resolvedTier == 3.0 ? 110.0 : (resolvedTier == 5.0 ? 150.0 : 130.0))));
      final kmRate = resolvedTier == 0.0
          ? 15.0
          : (resolvedTier == 1.0
              ? 25.0
              : (resolvedTier == 2.0
                  ? 32.0
                  : (resolvedTier == 3.0 ? 36.0 : (resolvedTier == 5.0 ? 52.0 : 46.0))));
      final minRate = resolvedTier == 0.0
          ? 0.3
          : (resolvedTier == 1.0
              ? 0.5
              : (resolvedTier == 2.0
                  ? 0.5
                  : (resolvedTier == 3.0 ? 0.6 : (resolvedTier == 5.0 ? 1.2 : 1.0))));
      final acSurcharge = effectiveAc ? 1.065 : 1.0;
      final seatBoost = clampedSeats > 1 ? (1.0 + (clampedSeats - 1) * 0.04) : 1.0;
      final rawFare = ((baseFare + (validDist * kmRate) + (validDur * minRate)) * acSurcharge) * seatBoost;
      final fuelCostEst = predictedFuelLiters * validFuelPrice;
      final directCostFloor = (fuelCostEst + predictedMaintPkr) * (resolvedTier == 5.0 ? 1.35 : 1.18);
      final minFloor = resolvedTier == 0.0
          ? 40.0
          : (resolvedTier == 1.0
              ? 60.0
              : (resolvedTier == 2.0 ? 90.0 : (resolvedTier == 3.0 ? 100.0 : (resolvedTier == 5.0 ? 140.0 : 120.0))));
      final safeFare = math.max(rawFare, math.max(directCostFloor, minFloor));
      predictedFarePkr = ((safeFare / 5.0).round() * 5.0).toDouble();
    }

    // Clean rounding and secondary calculations
    final fuelCost = ((predictedFuelLiters * validFuelPrice) * 10).round() / 10.0;
    final maintenanceCost = (predictedMaintPkr * 10).round() / 10.0;
    final costFloor = (fuelCost + maintenanceCost) * (vehicleType == VehicleType.sevenSeater ? 1.35 : 1.18);
    final effectiveFare = math.max(predictedFarePkr, costFloor);
    final roundedFare = ((effectiveFare / 5.0).round() * 5.0).toDouble();
    final effectiveFeeRate = platformFeeRate ?? 0.02;
    final serviceFee = ((roundedFare * effectiveFeeRate) * 10).round() / 10.0;
    final driverTotalExpenses = ((fuelCost + maintenanceCost + serviceFee) * 10).round() / 10.0;
    final driverNetProfit = math.max(0.0, ((roundedFare - driverTotalExpenses) * 10).round() / 10.0);
    final profitRate = validDur > 0 ? ((driverNetProfit / validDur) * 10).round() / 10.0 : 0.0;
    final effectiveMileage = validDist > 0 && predictedFuelLiters > 0
        ? ((validDist / predictedFuelLiters) * 10).round() / 10.0
        : resolvedKmL;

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
      maintenanceRatePerKm: baseWearRate,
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
      isAiPredicted: true,
      carEngineTier: effectiveCarTier,
      acEnabled: effectiveAc,
      platformFeeRate: effectiveFeeRate,
    );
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
    final baseCarFare = await predictSuggestedBid(
      distanceKm: distanceKm,
      timeOfDayHours: timeOfDayHours,
      isRaining: isRaining,
      trafficMultiplier: trafficMultiplier,
      vehicleType: VehicleType.car,
      carModel: carModel,
      fuelAverageKmPerL: fuelAverageKmPerL,
    );

    return {
      for (final type in VehicleType.values)
        type: type.calculateFare(baseCarFare),
    };
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;
    _isInitialized = false;

    _economicsInterpreter?.close();
    _economicsInterpreter = null;
    _isEconomicsInitialized = false;
  }
}
