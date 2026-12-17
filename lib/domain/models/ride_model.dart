import 'cargo_details_model.dart';
import 'ride_status.dart';
import 'location_point_model.dart';
import 'vehicle_type.dart';

/// Live position of the driver assigned to a ride, mirrored onto the ride
/// document by the `updateDriverLocation` Cloud Function.
///
/// This is the ONLY legitimate source for a rider's driver marker. It is never
/// fabricated from the rider's own GPS.
class DriverTelemetry {
  final double latitude;
  final double longitude;
  final double heading;
  final double speed;
  final DateTime updatedAt;

  const DriverTelemetry({
    required this.latitude,
    required this.longitude,
    this.heading = 0.0,
    this.speed = 0.0,
    required this.updatedAt,
  });

  /// A fix older than this must not be rendered as "where your driver is".
  static const Duration staleAfter = Duration(seconds: 45);

  bool get isStale => DateTime.now().difference(updatedAt) > staleAfter;

  static DriverTelemetry? fromMap(Map<String, dynamic>? map) {
    if (map == null) return null;
    final lat = (map['lat'] as num?)?.toDouble();
    final lng = (map['lng'] as num?)?.toDouble();
    if (lat == null || lng == null) return null;

    final rawUpdated = map['updatedAt'];
    final updatedAt = rawUpdated is num
        ? DateTime.fromMillisecondsSinceEpoch(rawUpdated.toInt())
        : DateTime.tryParse(rawUpdated?.toString() ?? '') ?? DateTime.now();

    return DriverTelemetry(
      latitude: lat,
      longitude: lng,
      heading: (map['heading'] as num?)?.toDouble() ?? 0.0,
      speed: (map['speed'] as num?)?.toDouble() ?? 0.0,
      updatedAt: updatedAt,
    );
  }

  Map<String, dynamic> toMap() => {
        'lat': latitude,
        'lng': longitude,
        'heading': heading,
        'speed': speed,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
      };
}

/// Vehicle-specific corridor, overlap, and multi-stop uplift rules for shared pooling.
class VehiclePoolingProfile {
  final VehicleType vehicleType;
  final int maxPassengerSeats;
  final double maxDetourKm;
  final double minOverlapKm;
  final double multiStopUplift;

  const VehiclePoolingProfile({
    required this.vehicleType,
    required this.maxPassengerSeats,
    required this.maxDetourKm,
    required this.minOverlapKm,
    required this.multiStopUplift,
  });

  bool get isPoolingEnabled => maxPassengerSeats >= 2 && maxDetourKm > 0;

  static VehiclePoolingProfile forVehicle(VehicleType type, {String? cityName}) {
    final city = (cityName ?? '').trim().toLowerCase();
    final isMetro = city == 'lahore' || city == 'islamabad' || city == 'karachi';
    switch (type) {
      case VehicleType.bike:
        return const VehiclePoolingProfile(
          vehicleType: VehicleType.bike,
          maxPassengerSeats: 1,
          maxDetourKm: 0.0,
          minOverlapKm: 0.0,
          multiStopUplift: 1.0,
        );
      case VehicleType.rikshaw:
        return const VehiclePoolingProfile(
          vehicleType: VehicleType.rikshaw,
          maxPassengerSeats: 2,
          maxDetourKm: 0.8,
          minOverlapKm: 1.5,
          multiStopUplift: 1.08,
        );
      case VehicleType.sevenSeater:
        return VehiclePoolingProfile(
          vehicleType: VehicleType.sevenSeater,
          maxPassengerSeats: 6,
          maxDetourKm: isMetro ? 2.5 : 2.2,
          minOverlapKm: 2.5,
          multiStopUplift: 1.16,
        );
      case VehicleType.car:
        return const VehiclePoolingProfile(
          vehicleType: VehicleType.car,
          maxPassengerSeats: 4,
          maxDetourKm: 1.5,
          minOverlapKm: 2.0,
          multiStopUplift: 1.12,
        );
    }
  }
}

/// Represents an individual passenger leg in a shared / pooled trip.
class SharedPassengerLeg {
  final String passengerUid;
  final String rideId;
  final int bookedSeats;
  final double soloDistanceKm;
  final double sharedDistanceKm;
  final double soloMaxFare;
  final double currentFare;
  final bool pinVerified;
  final double congestionRatio;
  final int roadQuality;
  final bool acEnabled;
  final double estimatedFuelSharePkr;
  final double platformFeePkr;
  final double driverPayoutSharePkr;

  const SharedPassengerLeg({
    required this.passengerUid,
    this.rideId = '',
    this.bookedSeats = 1,
    required this.soloDistanceKm,
    required this.sharedDistanceKm,
    required this.soloMaxFare,
    required this.currentFare,
    this.pinVerified = false,
    this.congestionRatio = 1.0,
    this.roadQuality = 1,
    this.acEnabled = true,
    this.estimatedFuelSharePkr = 0.0,
    this.platformFeePkr = 0.0,
    this.driverPayoutSharePkr = 0.0,
  });

  double get totalDistanceKm => soloDistanceKm + sharedDistanceKm;
  double get savedPkr => (soloMaxFare - currentFare).clamp(0.0, soloMaxFare);

  SharedPassengerLeg copyWith({
    String? passengerUid,
    String? rideId,
    int? bookedSeats,
    double? soloDistanceKm,
    double? sharedDistanceKm,
    double? soloMaxFare,
    double? currentFare,
    bool? pinVerified,
    double? congestionRatio,
    int? roadQuality,
    bool? acEnabled,
    double? estimatedFuelSharePkr,
    double? platformFeePkr,
    double? driverPayoutSharePkr,
  }) {
    return SharedPassengerLeg(
      passengerUid: passengerUid ?? this.passengerUid,
      rideId: rideId ?? this.rideId,
      bookedSeats: bookedSeats ?? this.bookedSeats,
      soloDistanceKm: soloDistanceKm ?? this.soloDistanceKm,
      sharedDistanceKm: sharedDistanceKm ?? this.sharedDistanceKm,
      soloMaxFare: soloMaxFare ?? this.soloMaxFare,
      currentFare: currentFare ?? this.currentFare,
      pinVerified: pinVerified ?? this.pinVerified,
      congestionRatio: congestionRatio ?? this.congestionRatio,
      roadQuality: roadQuality ?? this.roadQuality,
      acEnabled: acEnabled ?? this.acEnabled,
      estimatedFuelSharePkr: estimatedFuelSharePkr ?? this.estimatedFuelSharePkr,
      platformFeePkr: platformFeePkr ?? this.platformFeePkr,
      driverPayoutSharePkr: driverPayoutSharePkr ?? this.driverPayoutSharePkr,
    );
  }

  Map<String, dynamic> toMap() => {
        'passengerUid': passengerUid,
        'rideId': rideId,
        'bookedSeats': bookedSeats,
        'soloDistanceKm': soloDistanceKm,
        'sharedDistanceKm': sharedDistanceKm,
        'soloMaxFare': soloMaxFare,
        'currentFare': currentFare,
        'pinVerified': pinVerified,
        'congestionRatio': congestionRatio,
        'roadQuality': roadQuality,
        'acEnabled': acEnabled,
        'estimatedFuelSharePkr': estimatedFuelSharePkr,
        'platformFeePkr': platformFeePkr,
        'driverPayoutSharePkr': driverPayoutSharePkr,
      };

  factory SharedPassengerLeg.fromMap(Map<String, dynamic> map) {
    final soloMax = (map['soloMaxFare'] as num?)?.toDouble() ?? 0.0;
    final curr = (map['currentFare'] as num?)?.toDouble() ?? soloMax;
    return SharedPassengerLeg(
      passengerUid: map['passengerUid']?.toString() ?? '',
      rideId: map['rideId']?.toString() ?? '',
      bookedSeats: (map['bookedSeats'] as num?)?.toInt() ?? 1,
      soloDistanceKm: (map['soloDistanceKm'] as num?)?.toDouble() ?? 0.0,
      sharedDistanceKm: (map['sharedDistanceKm'] as num?)?.toDouble() ?? 0.0,
      soloMaxFare: soloMax,
      currentFare: soloMax > 0 ? curr.clamp(0.0, soloMax) : curr,
      pinVerified: map['pinVerified'] == true,
      congestionRatio: (map['congestionRatio'] as num?)?.toDouble() ?? 1.0,
      roadQuality: (map['roadQuality'] as num?)?.toInt() ?? 1,
      acEnabled: map['acEnabled'] as bool? ?? true,
      estimatedFuelSharePkr: (map['estimatedFuelSharePkr'] as num?)?.toDouble() ?? 0.0,
      platformFeePkr: (map['platformFeePkr'] as num?)?.toDouble() ?? 0.0,
      driverPayoutSharePkr: (map['driverPayoutSharePkr'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// A single intermediate transit stop in a multi-stop ride (`Pickup -> Stop 1 -> ... -> Drop-off`).
class RideStop {
  final int stopIndex;
  final LocationPoint location;
  final String status; // 'pending' | 'arrived' | 'completed' | 'skipped'
  final DateTime? arrivedAt;
  final DateTime? completedAt;
  final int waitDurationSec;

  const RideStop({
    required this.stopIndex,
    required this.location,
    this.status = 'pending',
    this.arrivedAt,
    this.completedAt,
    this.waitDurationSec = 0,
  });

  bool get isPending => status == 'pending';
  bool get isArrived => status == 'arrived';
  bool get isCompleted => status == 'completed';
  bool get isSkipped => status == 'skipped';

  RideStop copyWith({
    int? stopIndex,
    LocationPoint? location,
    String? status,
    DateTime? arrivedAt,
    DateTime? completedAt,
    int? waitDurationSec,
  }) {
    return RideStop(
      stopIndex: stopIndex ?? this.stopIndex,
      location: location ?? this.location,
      status: status ?? this.status,
      arrivedAt: arrivedAt ?? this.arrivedAt,
      completedAt: completedAt ?? this.completedAt,
      waitDurationSec: waitDurationSec ?? this.waitDurationSec,
    );
  }

  Map<String, dynamic> toMap() => {
        'stopIndex': stopIndex,
        'location': location.toMap(),
        'status': status,
        if (arrivedAt != null) 'arrivedAt': arrivedAt!.toIso8601String(),
        if (completedAt != null) 'completedAt': completedAt!.toIso8601String(),
        'waitDurationSec': waitDurationSec,
      };

  factory RideStop.fromMap(Map<String, dynamic> map, {int? fallbackIndex}) {
    final rawLoc = map['location'];
    final location = rawLoc is Map
        ? LocationPoint.fromMap(Map<String, dynamic>.from(rawLoc))
        : const LocationPoint(latitude: 0.0, longitude: 0.0, address: '');
    final rawStatus = map['status']?.toString() ?? 'pending';
    const validStatuses = {'pending', 'arrived', 'completed', 'skipped'};
    return RideStop(
      stopIndex: RideModel._parseInt(map['stopIndex'], fallbackIndex ?? 0),
      location: location,
      status: validStatuses.contains(rawStatus) ? rawStatus : 'pending',
      arrivedAt: RideModel._parseNullableDateTime(map['arrivedAt']),
      completedAt: RideModel._parseNullableDateTime(map['completedAt']),
      waitDurationSec: RideModel._parseInt(map['waitDurationSec'], 0),
    );
  }
}

class RideModel {
  final String id;
  final String riderId;
  final String? driverId;
  final RideStatus status;
  final LocationPoint pickup;
  final LocationPoint dropoff;
  final double offeredFare;
  final double? acceptedFare;
  final double suggestedFare;
  final double distanceKm;
  final double durationMin;
  final double commissionAmount; // 2% always
  final String? paymentIntentId;
  final String paymentStatus;

  /// Identifier of the rail the rider chose (see [PaymentRail.id]). Null until
  /// the rider picks one; the server defaults to cash.
  final String? paymentMethod;
  final bool digitalPaymentConfirmedByPassenger;
  final bool digitalPaymentConfirmedByDriver;
  final List<String> safetyFlags;
  final String? shareToken;
  final String? trackingToken;
  final String pin;
  final DateTime createdAt;
  final DateTime? completedAt;
  final DriverTelemetry? driverLocation;
  final String vehicleType;
  final int bookedSeats;
  final String? seatPreference;
  final double? maxAutoAcceptFare;
  final bool isAutoNegotiateEnabled;
  final double? cashReceived;
  final double? changeDue;
  final bool femaleDriverOnly;
  final String? riderGender;
  final String? parentPoolRideId;
  final int remainingSeats;
  final List<Map<String, dynamic>> waypoints;
  final double soloMaxFare;
  final double currentEffectiveFare;
  final List<SharedPassengerLeg> activeLegs;
  final bool isShared;
  final double? lastFareDropPkr;
  final int coPassengersCount;
  final List<RideStop> stops;
  final int currentStopIndex;
  final String bookingType; // 'ride' | 'cargo'
  final CargoDetails? cargoDetails;
  final bool isScheduled;
  final DateTime? scheduledAt;
  final bool isIntercity;
  final String? corridorTag;
  final int? notifiedDriverCount;
  final int? dispatchTier;
  final double? dispatchRadiusKm;
  final DateTime? lastPropagatedAt;
  final String? pickupNote;

  /// Default Time-To-Live (in seconds) for an incoming ride request before auto-discard.
  static const int defaultTtlSeconds = 180;

  final DateTime? expiresAt;
  final int ttlSeconds;
  final DateTime? lastPassengerActivityAt;
  final DateTime? lastDriverActivityAt;
  final int inactivityTimeoutSec;
  final DateTime? maxExpiresAt;
  final List<String> declinedByDrivers;
  final List<String> viewedByDrivers;
  final String? discardReason;
  final DateTime? expiredAt;
  final String? cancelledBy;
  final String? cancelReason;

  static bool isValidScheduledTime(DateTime scheduledAt, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    final diff = scheduledAt.difference(ref);
    return diff >= const Duration(minutes: 25) && diff <= const Duration(days: 7);
  }

  bool get isCargo => bookingType == 'cargo';
  String? get effectiveTrackingToken =>
      (trackingToken != null && trackingToken!.isNotEmpty)
          ? trackingToken
          : (shareToken != null && shareToken!.isNotEmpty ? shareToken : null);
  String? get publicTrackingUrl => effectiveTrackingToken != null
      ? 'https://swift-ride-5ab75.web.app/track?token=$effectiveTrackingToken'
      : null;

  int get totalSeats => VehicleTypeX.fromString(vehicleType).seats;
  int get emptySeats => (remainingSeats > 0 ? remainingSeats : (totalSeats - bookedSeats)).clamp(0, totalSeats);
  bool get hasEmptySeats => emptySeats > 0 || bookedSeats < totalSeats;
  bool get isPooled => parentPoolRideId != null || waypoints.isNotEmpty || activeLegs.length > 1;
  double get totalSavedPkr => (soloMaxFare - currentEffectiveFare).clamp(0.0, soloMaxFare);
  bool get hasStops => stops.isNotEmpty;
  bool get hasPendingStops => currentStopIndex < stops.length;
  RideStop? get activeStop =>
      (currentStopIndex >= 0 && currentStopIndex < stops.length) ? stops[currentStopIndex] : null;
  List<RideStop> get upcomingStops =>
      currentStopIndex < stops.length ? stops.sublist(currentStopIndex) : const [];

  /// Number of unique captains who have viewed this ride request.
  int get viewedDriverCount => viewedByDrivers.length;

  /// Effective expiration timestamp incorporating activity-lease extensions
  /// up to [maxExpiresAt] (falls back to `createdAt + ttlSeconds` for legacy docs).
  DateTime get effectiveExpiresAt {
    final base = expiresAt ?? createdAt.add(Duration(seconds: ttlSeconds));
    final leaseSec = inactivityTimeoutSec > 0 ? inactivityTimeoutSec : ttlSeconds;
    DateTime candidate = base;
    DateTime? latestActivity;
    if (lastPassengerActivityAt != null && lastDriverActivityAt != null) {
      latestActivity = lastPassengerActivityAt!.isAfter(lastDriverActivityAt!)
          ? lastPassengerActivityAt
          : lastDriverActivityAt;
    } else {
      latestActivity = lastPassengerActivityAt ?? lastDriverActivityAt;
    }
    if (latestActivity != null) {
      final activityLease = latestActivity.add(Duration(seconds: leaseSec));
      if (activityLease.isAfter(candidate)) {
        candidate = activityLease;
      }
    }
    if (maxExpiresAt != null && candidate.isAfter(maxExpiresAt!)) {
      return maxExpiresAt!;
    }
    return candidate;
  }

  /// Remaining milliseconds before this ride expires, calibrated by [clockOffsetMs].
  int remainingMs({int clockOffsetMs = 0}) {
    if (status != RideStatus.requested) return 0;
    final adjustedNowMs = DateTime.now().millisecondsSinceEpoch + clockOffsetMs;
    final diff = effectiveExpiresAt.millisecondsSinceEpoch - adjustedNowMs;
    return diff > 0 ? diff : 0;
  }

  /// Returns true when the ride has expired according to [clockOffsetMs].
  bool isExpired({int clockOffsetMs = 0}) {
    if (status == RideStatus.expired) return true;
    if (status != RideStatus.requested) return false;
    final adjustedNowMs = DateTime.now().millisecondsSinceEpoch + clockOffsetMs;
    return adjustedNowMs >= effectiveExpiresAt.millisecondsSinceEpoch;
  }

  /// Returns true if a driver client should discard this ride from the incoming offer queue.
  bool isDiscardedForDriver(String driverId, {int clockOffsetMs = 0}) {
    if (status != RideStatus.requested) return true;
    if (driverId.isNotEmpty && declinedByDrivers.contains(driverId)) return true;
    return isExpired(clockOffsetMs: clockOffsetMs);
  }

  const RideModel({
    required this.id,
    required this.riderId,
    this.driverId,
    this.status = RideStatus.requested,
    required this.pickup,
    required this.dropoff,
    required this.offeredFare,
    this.acceptedFare,
    required this.suggestedFare,
    required this.distanceKm,
    required this.durationMin,
    this.commissionAmount = 0.0,
    this.paymentIntentId,
    this.paymentStatus = 'pending',
    this.paymentMethod,
    this.digitalPaymentConfirmedByPassenger = false,
    this.digitalPaymentConfirmedByDriver = false,
    this.safetyFlags = const [],
    this.shareToken,
    this.trackingToken,
    required this.pin,
    required this.createdAt,
    this.completedAt,
    this.driverLocation,
    this.vehicleType = 'car',
    this.bookedSeats = 1,
    this.seatPreference,
    this.maxAutoAcceptFare,
    this.isAutoNegotiateEnabled = false,
    this.cashReceived,
    this.changeDue,
    this.femaleDriverOnly = false,
    this.riderGender,
    this.parentPoolRideId,
    int? remainingSeats,
    this.waypoints = const [],
    double? soloMaxFare,
    double? currentEffectiveFare,
    this.activeLegs = const [],
    this.isShared = false,
    this.lastFareDropPkr,
    this.coPassengersCount = 0,
    this.stops = const [],
    this.currentStopIndex = 0,
    this.bookingType = 'ride',
    this.cargoDetails,
    this.isScheduled = false,
    this.scheduledAt,
    this.isIntercity = false,
    this.corridorTag,
    this.notifiedDriverCount,
    this.dispatchTier,
    this.dispatchRadiusKm,
    this.lastPropagatedAt,
    this.pickupNote,
    this.expiresAt,
    this.ttlSeconds = defaultTtlSeconds,
    this.lastPassengerActivityAt,
    this.lastDriverActivityAt,
    this.inactivityTimeoutSec = defaultTtlSeconds,
    this.maxExpiresAt,
    this.declinedByDrivers = const [],
    this.viewedByDrivers = const [],
    this.discardReason,
    this.expiredAt,
    this.cancelledBy,
    this.cancelReason,
  })  : remainingSeats = remainingSeats ?? (4 - bookedSeats),
        soloMaxFare = soloMaxFare ?? (acceptedFare ?? offeredFare),
        currentEffectiveFare = currentEffectiveFare ?? (soloMaxFare ?? (acceptedFare ?? offeredFare));

  /// Effective fare: live step-down fare when shared, or accepted/offered fare.
  double get fare => currentEffectiveFare > 0 ? currentEffectiveFare : (acceptedFare ?? offeredFare);

  RideModel copyWith({
    String? id,
    String? riderId,
    String? driverId,
    RideStatus? status,
    LocationPoint? pickup,
    LocationPoint? dropoff,
    double? offeredFare,
    double? acceptedFare,
    double? suggestedFare,
    double? distanceKm,
    double? durationMin,
    double? commissionAmount,
    String? paymentIntentId,
    String? paymentStatus,
    String? paymentMethod,
    bool? digitalPaymentConfirmedByPassenger,
    bool? digitalPaymentConfirmedByDriver,
    List<String>? safetyFlags,
    String? shareToken,
    String? trackingToken,
    String? pin,
    DateTime? createdAt,
    DateTime? completedAt,
    DriverTelemetry? driverLocation,
    String? vehicleType,
    int? bookedSeats,
    String? seatPreference,
    double? maxAutoAcceptFare,
    bool? isAutoNegotiateEnabled,
    double? cashReceived,
    double? changeDue,
    bool? femaleDriverOnly,
    String? riderGender,
    String? parentPoolRideId,
    int? remainingSeats,
    List<Map<String, dynamic>>? waypoints,
    double? soloMaxFare,
    double? currentEffectiveFare,
    List<SharedPassengerLeg>? activeLegs,
    bool? isShared,
    double? lastFareDropPkr,
    int? coPassengersCount,
    List<RideStop>? stops,
    int? currentStopIndex,
    String? bookingType,
    CargoDetails? cargoDetails,
    bool? isScheduled,
    DateTime? scheduledAt,
    bool? isIntercity,
    String? corridorTag,
    int? notifiedDriverCount,
    int? dispatchTier,
    double? dispatchRadiusKm,
    DateTime? lastPropagatedAt,
    String? pickupNote,
    DateTime? expiresAt,
    int? ttlSeconds,
    DateTime? lastPassengerActivityAt,
    DateTime? lastDriverActivityAt,
    int? inactivityTimeoutSec,
    DateTime? maxExpiresAt,
    List<String>? declinedByDrivers,
    List<String>? viewedByDrivers,
    String? discardReason,
    DateTime? expiredAt,
    String? cancelledBy,
    String? cancelReason,
  }) {
    return RideModel(
      id: id ?? this.id,
      riderId: riderId ?? this.riderId,
      driverId: driverId ?? this.driverId,
      status: status ?? this.status,
      pickup: pickup ?? this.pickup,
      dropoff: dropoff ?? this.dropoff,
      offeredFare: offeredFare ?? this.offeredFare,
      acceptedFare: acceptedFare ?? this.acceptedFare,
      suggestedFare: suggestedFare ?? this.suggestedFare,
      distanceKm: distanceKm ?? this.distanceKm,
      durationMin: durationMin ?? this.durationMin,
      commissionAmount: commissionAmount ?? this.commissionAmount,
      paymentIntentId: paymentIntentId ?? this.paymentIntentId,
      paymentStatus: paymentStatus ?? this.paymentStatus,
      paymentMethod: paymentMethod ?? this.paymentMethod,
      digitalPaymentConfirmedByPassenger:
          digitalPaymentConfirmedByPassenger ??
              this.digitalPaymentConfirmedByPassenger,
      digitalPaymentConfirmedByDriver:
          digitalPaymentConfirmedByDriver ?? this.digitalPaymentConfirmedByDriver,
      safetyFlags: safetyFlags ?? this.safetyFlags,
      shareToken: shareToken ?? this.shareToken,
      trackingToken: trackingToken ?? this.trackingToken,
      pin: pin ?? this.pin,
      createdAt: createdAt ?? this.createdAt,
      completedAt: completedAt ?? this.completedAt,
      driverLocation: driverLocation ?? this.driverLocation,
      vehicleType: vehicleType ?? this.vehicleType,
      bookedSeats: bookedSeats ?? this.bookedSeats,
      seatPreference: seatPreference ?? this.seatPreference,
      maxAutoAcceptFare: maxAutoAcceptFare ?? this.maxAutoAcceptFare,
      isAutoNegotiateEnabled: isAutoNegotiateEnabled ?? this.isAutoNegotiateEnabled,
      cashReceived: cashReceived ?? this.cashReceived,
      changeDue: changeDue ?? this.changeDue,
      femaleDriverOnly: femaleDriverOnly ?? this.femaleDriverOnly,
      riderGender: riderGender ?? this.riderGender,
      parentPoolRideId: parentPoolRideId ?? this.parentPoolRideId,
      remainingSeats: remainingSeats ?? this.remainingSeats,
      waypoints: waypoints ?? this.waypoints,
      soloMaxFare: soloMaxFare ?? this.soloMaxFare,
      currentEffectiveFare: currentEffectiveFare ?? this.currentEffectiveFare,
      activeLegs: activeLegs ?? this.activeLegs,
      isShared: isShared ?? this.isShared,
      lastFareDropPkr: lastFareDropPkr ?? this.lastFareDropPkr,
      coPassengersCount: coPassengersCount ?? this.coPassengersCount,
      stops: stops ?? this.stops,
      currentStopIndex: currentStopIndex ?? this.currentStopIndex,
      bookingType: bookingType ?? this.bookingType,
      cargoDetails: cargoDetails ?? this.cargoDetails,
      isScheduled: isScheduled ?? this.isScheduled,
      scheduledAt: scheduledAt ?? this.scheduledAt,
      isIntercity: isIntercity ?? this.isIntercity,
      corridorTag: corridorTag ?? this.corridorTag,
      notifiedDriverCount: notifiedDriverCount ?? this.notifiedDriverCount,
      dispatchTier: dispatchTier ?? this.dispatchTier,
      dispatchRadiusKm: dispatchRadiusKm ?? this.dispatchRadiusKm,
      lastPropagatedAt: lastPropagatedAt ?? this.lastPropagatedAt,
      pickupNote: pickupNote ?? this.pickupNote,
      expiresAt: expiresAt ?? this.expiresAt,
      ttlSeconds: ttlSeconds ?? this.ttlSeconds,
      lastPassengerActivityAt:
          lastPassengerActivityAt ?? this.lastPassengerActivityAt,
      lastDriverActivityAt: lastDriverActivityAt ?? this.lastDriverActivityAt,
      inactivityTimeoutSec: inactivityTimeoutSec ?? this.inactivityTimeoutSec,
      maxExpiresAt: maxExpiresAt ?? this.maxExpiresAt,
      declinedByDrivers: declinedByDrivers ?? this.declinedByDrivers,
      viewedByDrivers: viewedByDrivers ?? this.viewedByDrivers,
      discardReason: discardReason ?? this.discardReason,
      expiredAt: expiredAt ?? this.expiredAt,
      cancelledBy: cancelledBy ?? this.cancelledBy,
      cancelReason: cancelReason ?? this.cancelReason,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'riderId': riderId,
        'driverId': driverId,
        'status': status.toDbString(),
        'pickup': pickup.toMap(),
        'dropoff': dropoff.toMap(),
        'offeredFare': offeredFare,
        'acceptedFare': acceptedFare,
        'suggestedFare': suggestedFare,
        'distanceKm': distanceKm,
        'durationMin': durationMin,
        'commissionAmount': commissionAmount,
        'paymentIntentId': paymentIntentId,
        'paymentStatus': paymentStatus,
        'paymentMethod': paymentMethod,
        'digitalPaymentConfirmedByPassenger': digitalPaymentConfirmedByPassenger,
        'digitalPaymentConfirmedByDriver': digitalPaymentConfirmedByDriver,
        'safetyFlags': safetyFlags,
        'shareToken': shareToken,
        if (trackingToken != null) 'trackingToken': trackingToken,
        'pin': pin,
        'createdAt': createdAt.toIso8601String(),
        'completedAt': completedAt?.toIso8601String(),
        'vehicleType': vehicleType,
        'bookedSeats': bookedSeats,
        if (seatPreference != null) 'seatPreference': seatPreference,
        if (maxAutoAcceptFare != null) 'maxAutoAcceptFare': maxAutoAcceptFare,
        'isAutoNegotiateEnabled': isAutoNegotiateEnabled,
        if (cashReceived != null) 'cashReceived': cashReceived,
        if (changeDue != null) 'changeDue': changeDue,
        if (driverLocation != null) 'driverLocation': driverLocation!.toMap(),
        'femaleDriverOnly': femaleDriverOnly,
        if (riderGender != null) 'riderGender': riderGender,
        if (parentPoolRideId != null) 'parentPoolRideId': parentPoolRideId,
        'remainingSeats': remainingSeats,
        'waypoints': waypoints,
        'soloMaxFare': soloMaxFare,
        'currentEffectiveFare': currentEffectiveFare,
        'activeLegs': activeLegs.map((l) => l.toMap()).toList(),
        'isShared': isShared,
        if (lastFareDropPkr != null) 'lastFareDropPkr': lastFareDropPkr,
        'coPassengersCount': coPassengersCount,
        if (stops.isNotEmpty) 'stops': stops.map((s) => s.toMap()).toList(),
        if (stops.isNotEmpty || currentStopIndex > 0) 'currentStopIndex': currentStopIndex,
        'bookingType': bookingType,
        if (cargoDetails != null) 'cargoDetails': cargoDetails!.toMap(),
        'isScheduled': isScheduled,
        if (scheduledAt != null) 'scheduledAt': scheduledAt!.toIso8601String(),
        'isIntercity': isIntercity,
        if (corridorTag != null) 'corridorTag': corridorTag,
        if (pickupNote != null && pickupNote!.trim().isNotEmpty) 'pickupNote': pickupNote!.trim(),
        if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
        'ttlSeconds': ttlSeconds,
        if (lastPassengerActivityAt != null)
          'lastPassengerActivityAt': lastPassengerActivityAt!.toIso8601String(),
        if (lastDriverActivityAt != null)
          'lastDriverActivityAt': lastDriverActivityAt!.toIso8601String(),
        'inactivityTimeoutSec': inactivityTimeoutSec,
        if (maxExpiresAt != null) 'maxExpiresAt': maxExpiresAt!.toIso8601String(),
        if (declinedByDrivers.isNotEmpty) 'declinedByDrivers': declinedByDrivers,
        if (viewedByDrivers.isNotEmpty) 'viewedByDrivers': viewedByDrivers,
        if (discardReason != null) 'discardReason': discardReason,
        if (expiredAt != null) 'expiredAt': expiredAt!.toIso8601String(),
        if (cancelledBy != null) 'cancelledBy': cancelledBy,
        if (cancelReason != null) 'cancelReason': cancelReason,
      };

  static double _parseDouble(dynamic val, [double fallback = 0.0]) {
    if (val == null) return fallback;
    if (val is num) return val.toDouble();
    if (val is String) {
      return double.tryParse(val) ?? fallback;
    }
    return fallback;
  }

  static double? _parseNullableDouble(dynamic val) {
    if (val == null) return null;
    if (val is num) return val.toDouble();
    if (val is String) {
      return double.tryParse(val);
    }
    return null;
  }

  static int _parseInt(dynamic val, [int fallback = 0]) {
    if (val == null) return fallback;
    if (val is num) return val.toInt();
    if (val is String) {
      return int.tryParse(val) ?? (double.tryParse(val)?.toInt() ?? fallback);
    }
    return fallback;
  }

  static DateTime? _parseNullableDateTime(dynamic val) {
    if (val == null) return null;
    if (val is DateTime) return val;
    try {
      final dt = (val as dynamic).toDate();
      if (dt is DateTime) return dt;
    } catch (_) {}
    if (val is num) {
      return DateTime.fromMillisecondsSinceEpoch(val.toInt());
    }
    return DateTime.tryParse(val.toString());
  }

  static DateTime _parseDateTime(dynamic val) {
    return _parseNullableDateTime(val) ?? DateTime.now();
  }

  factory RideModel.fromMap(Map<String, dynamic> map, {String? docId}) {
    return RideModel(
      id: docId ?? map['id']?.toString() ?? '',
      riderId: map['riderId']?.toString() ?? '',
      driverId: map['driverId']?.toString(),
      status: RideStatus.fromString(map['status']),
      pickup: () {
        try {
          if (map['pickup'] is Map) {
            return LocationPoint.fromMap(Map<String, dynamic>.from(map['pickup'] as Map));
          }
        } catch (_) {}
        return const LocationPoint(latitude: 0.0, longitude: 0.0, address: '');
      }(),
      dropoff: () {
        try {
          if (map['dropoff'] is Map) {
            return LocationPoint.fromMap(Map<String, dynamic>.from(map['dropoff'] as Map));
          }
        } catch (_) {}
        return const LocationPoint(latitude: 0.0, longitude: 0.0, address: '');
      }(),
      offeredFare: _parseDouble(map['offeredFare']),
      acceptedFare: _parseNullableDouble(map['acceptedFare']),
      suggestedFare: _parseDouble(map['suggestedFare']),
      distanceKm: _parseDouble(map['distanceKm']),
      durationMin: _parseDouble(map['durationMin']),
      commissionAmount: _parseDouble(map['commissionAmount']),
      paymentIntentId: map['paymentIntentId']?.toString(),
      paymentStatus: map['paymentStatus']?.toString() ?? 'pending',
      paymentMethod: map['paymentMethod']?.toString(),
      digitalPaymentConfirmedByPassenger:
          map['digitalPaymentConfirmedByPassenger'] == true,
      digitalPaymentConfirmedByDriver:
          map['digitalPaymentConfirmedByDriver'] == true,
      safetyFlags: (map['safetyFlags'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      shareToken: map['shareToken']?.toString(),
      trackingToken: map['trackingToken']?.toString(),
      pin: map['pin']?.toString() ?? '1234',
      createdAt: _parseDateTime(map['createdAt']),
      completedAt: _parseNullableDateTime(map['completedAt']),
      driverLocation: DriverTelemetry.fromMap(
        map['driverLocation'] is Map
            ? Map<String, dynamic>.from(map['driverLocation'] as Map)
            : null,
      ),
      vehicleType: map['vehicleType']?.toString() ?? 'car',
      bookedSeats: _parseInt(map['bookedSeats'], 1),
      seatPreference: map['seatPreference'] as String?,
      maxAutoAcceptFare: _parseNullableDouble(map['maxAutoAcceptFare']),
      isAutoNegotiateEnabled: map['isAutoNegotiateEnabled'] == true,
      cashReceived: _parseNullableDouble(map['cashReceived']),
      changeDue: _parseNullableDouble(map['changeDue']),
      femaleDriverOnly: map['femaleDriverOnly'] == true,
      riderGender: map['riderGender'] as String?,
      parentPoolRideId: map['parentPoolRideId'] as String?,
      remainingSeats: _parseInt(map['remainingSeats'], 4 - _parseInt(map['bookedSeats'], 1)),
      waypoints: (map['waypoints'] as List<dynamic>?)
              ?.map((e) => Map<String, dynamic>.from(e as Map))
              .toList() ??
          const [],
      soloMaxFare: _parseNullableDouble(map['soloMaxFare']),
      currentEffectiveFare: _parseNullableDouble(map['currentEffectiveFare']),
      activeLegs: (map['activeLegs'] as List<dynamic>?)
              ?.map((e) => SharedPassengerLeg.fromMap(Map<String, dynamic>.from(e as Map)))
              .toList() ??
          const [],
      isShared: map['isShared'] == true,
      lastFareDropPkr: _parseNullableDouble(map['lastFareDropPkr']),
      coPassengersCount: _parseInt(map['coPassengersCount'], 0),
      stops: () {
        final rawStops = map['stops'];
        if (rawStops is! List) return const <RideStop>[];
        final parsed = <RideStop>[];
        for (int i = 0; i < rawStops.length; i++) {
          final item = rawStops[i];
          if (item is Map) {
            parsed.add(RideStop.fromMap(Map<String, dynamic>.from(item), fallbackIndex: i));
          }
        }
        return parsed;
      }(),
      currentStopIndex: _parseInt(map['currentStopIndex'], 0),
      bookingType: map['bookingType']?.toString() == 'cargo' ? 'cargo' : 'ride',
      cargoDetails: map['cargoDetails'] is Map
          ? CargoDetails.fromMap(Map<String, dynamic>.from(map['cargoDetails'] as Map))
          : null,
      isScheduled: map['isScheduled'] == true,
      scheduledAt: _parseNullableDateTime(map['scheduledAt']),
      isIntercity: map['isIntercity'] == true,
      corridorTag: map['corridorTag']?.toString(),
      notifiedDriverCount: map['notifiedDriverCount'] != null
          ? _parseInt(map['notifiedDriverCount'], 0)
          : null,
      dispatchTier: map['dispatchTier'] != null
          ? _parseInt(map['dispatchTier'], 1)
          : null,
      dispatchRadiusKm: _parseNullableDouble(map['dispatchRadiusKm']),
      lastPropagatedAt: _parseNullableDateTime(map['lastPropagatedAt']),
      pickupNote: map['pickupNote']?.toString(),
      expiresAt: _parseNullableDateTime(map['expiresAt']),
      ttlSeconds: _parseInt(map['ttlSeconds'], defaultTtlSeconds),
      lastPassengerActivityAt:
          _parseNullableDateTime(map['lastPassengerActivityAt']),
      lastDriverActivityAt: _parseNullableDateTime(map['lastDriverActivityAt']),
      inactivityTimeoutSec:
          _parseInt(map['inactivityTimeoutSec'], defaultTtlSeconds),
      maxExpiresAt: _parseNullableDateTime(map['maxExpiresAt']),
      declinedByDrivers: (map['declinedByDrivers'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      viewedByDrivers: (map['viewedByDrivers'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      discardReason: map['discardReason']?.toString(),
      expiredAt: _parseNullableDateTime(map['expiredAt']),
      cancelledBy: map['cancelledBy']?.toString(),
      cancelReason: map['cancelReason']?.toString(),
    );
  }
}
