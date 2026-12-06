import 'dart:math' as math;

/// Represents a live geographic demand cluster computed by Cloud Functions analytics.
class DemandHotspot {
  final String cellId;
  final String zoneName;
  final double lat;
  final double lng;
  final double demandScore;
  final double surgeMultiplier;
  final int requestCount;
  final int activeRequests;
  final int driverCount;
  final int competingDriversTotal;
  final Map<String, int> competingDriversByVehicle;
  final double opportunityScore;
  final String competitionLevel; // 'LOW' | 'MODERATE' | 'HIGH'
  final int avgFarePkr;
  final double radiusM;
  final DateTime updatedAt;
  final DateTime expiresAt;

  const DemandHotspot({
    required this.cellId,
    this.zoneName = 'Active Pickup Zone',
    required this.lat,
    required this.lng,
    required this.demandScore,
    this.surgeMultiplier = 1.0,
    this.requestCount = 0,
    this.activeRequests = 0,
    this.driverCount = 0,
    this.competingDriversTotal = 0,
    this.competingDriversByVehicle = const {},
    this.opportunityScore = 1.0,
    this.competitionLevel = 'MODERATE',
    this.avgFarePkr = 280,
    this.radiusM = 650.0,
    required this.updatedAt,
    required this.expiresAt,
  });

  /// Returns competing online drivers for [vehicleType] ('bike', 'rikshaw', 'car', 'sevenSeater').
  int competingDriversFor(String vehicleType) {
    final t = vehicleType.toLowerCase();
    if (t.contains('bike') || t.contains('moto')) return competingDriversByVehicle['bike'] ?? competingDriversTotal;
    if (t.contains('rik')) return competingDriversByVehicle['rikshaw'] ?? competingDriversTotal;
    if (t.contains('seven') || t.contains('7') || t.contains('van') || t.contains('mpv')) {
      return competingDriversByVehicle['van'] ?? competingDriversTotal;
    }
    return competingDriversByVehicle['car'] ?? competingDriversTotal;
  }

  bool get isExpired => DateTime.now().isAfter(expiresAt);
  bool get isHighDemand => demandScore >= 0.70;
  bool get isModerateDemand => demandScore >= 0.40 && demandScore < 0.70;

  /// Haversine distance in kilometers from a coordinate to this hotspot centroid.
  double distanceToKm(double fromLat, double fromLng) {
    const double earthRadiusKm = 6371.0;
    final dLat = _deg2rad(lat - fromLat);
    final dLng = _deg2rad(lng - fromLng);

    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_deg2rad(fromLat)) *
            math.cos(_deg2rad(lat)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusKm * c;
  }

  static double _deg2rad(double deg) => deg * (math.pi / 180.0);

  Map<String, dynamic> toMap() => {
        'cellId': cellId,
        'zoneName': zoneName,
        'lat': lat,
        'lng': lng,
        'demandScore': demandScore,
        'surgeMultiplier': surgeMultiplier,
        'requestCount': requestCount,
        'activeRequests': activeRequests,
        'driverCount': driverCount,
        'competingDriversTotal': competingDriversTotal,
        'competingDriversByVehicle': competingDriversByVehicle,
        'opportunityScore': opportunityScore,
        'competitionLevel': competitionLevel,
        'avgFarePkr': avgFarePkr,
        'radiusM': radiusM,
        'updatedAt': updatedAt.toIso8601String(),
        'expiresAt': expiresAt.toIso8601String(),
      };

  factory DemandHotspot.fromMap(Map<String, dynamic> map, {String? docId}) {
    final cellId = docId ?? map['cellId']?.toString() ?? '';
    final zoneName = map['zoneName']?.toString() ?? 'Active Pickup Zone';
    final lat = (map['lat'] as num?)?.toDouble() ?? 0.0;
    final lng = (map['lng'] as num?)?.toDouble() ?? 0.0;
    final demandScore = (map['demandScore'] as num?)?.toDouble() ?? 0.0;
    final surgeMultiplier = (map['surgeMultiplier'] as num?)?.toDouble() ?? 1.0;
    final requestCount = (map['requestCount'] as num?)?.toInt() ?? 0;
    final activeRequests = (map['activeRequests'] as num?)?.toInt() ?? requestCount;
    final driverCount = (map['driverCount'] as num?)?.toInt() ?? 0;
    final competingDriversTotal =
        (map['competingDriversTotal'] as num?)?.toInt() ?? driverCount;
    final rawByVehicle = map['competingDriversByVehicle'];
    final byVehicle = <String, int>{};
    if (rawByVehicle is Map) {
      rawByVehicle.forEach((k, v) {
        if (v is num) byVehicle[k.toString()] = v.toInt();
      });
    }
    final opportunityScore = (map['opportunityScore'] as num?)?.toDouble() ??
        (activeRequests / (competingDriversTotal > 0 ? competingDriversTotal : 1));
    final competitionLevel = (map['competitionLevel']?.toString() ??
            (opportunityScore >= 1.5
                ? 'LOW'
                : (opportunityScore >= 0.7 ? 'MODERATE' : 'HIGH')))
        .toUpperCase();
    final avgFarePkr = (map['avgFarePkr'] as num?)?.toInt() ?? 280;
    final radiusM = (map['radiusM'] as num?)?.toDouble() ?? 650.0;

    DateTime parseDate(dynamic v) {
      if (v == null) return DateTime.now();
      if (v is DateTime) return v;
      if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
      try {
        final dt = (v as dynamic).toDate();
        if (dt is DateTime) return dt;
      } catch (_) {}
      return DateTime.tryParse(v.toString()) ?? DateTime.now();
    }

    return DemandHotspot(
      cellId: cellId,
      zoneName: zoneName,
      lat: lat,
      lng: lng,
      demandScore: demandScore,
      surgeMultiplier: surgeMultiplier,
      requestCount: requestCount,
      activeRequests: activeRequests,
      driverCount: driverCount,
      competingDriversTotal: competingDriversTotal,
      competingDriversByVehicle: byVehicle,
      opportunityScore: opportunityScore,
      competitionLevel: competitionLevel,
      avgFarePkr: avgFarePkr,
      radiusM: radiusM,
      updatedAt: parseDate(map['updatedAt']),
      expiresAt: parseDate(map['expiresAt']),
    );
  }
}
