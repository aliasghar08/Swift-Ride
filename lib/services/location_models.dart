/// Shared location data types used by every platform implementation of
/// LocationService (io, web, stub).
library;

class NativeLocationPoint {
  final double latitude;
  final double longitude;
  final double heading;
  final double speed;
  final double altitude;
  final bool isMock;

  const NativeLocationPoint({
    required this.latitude,
    required this.longitude,
    this.heading = 0.0,
    this.speed = 0.0,
    this.altitude = 0.0,
    this.isMock = false,
  });
}

class LocationUpdate {
  final double latitude;
  final double longitude;
  final double heading;
  final double speed;
  final String geohash;
  final DateTime timestamp;

  const LocationUpdate({
    required this.latitude,
    required this.longitude,
    required this.heading,
    this.speed = 0.0,
    required this.geohash,
    required this.timestamp,
  });
}

enum LocationFetchStatus { ok, permissionDenied, timeout, error }

class LocationFetchResult {
  final LocationFetchStatus status;
  final NativeLocationPoint? point;
  const LocationFetchResult(this.status, [this.point]);

  bool get isOk => status == LocationFetchStatus.ok && point != null;
}

class OemLocationDiagnostics {
  final String manufacturer;
  final String model;
  final int sdkInt;
  final bool isTranssionXos;
  final bool isAggressiveOem;
  final bool gpsProviderEnabled;
  final bool networkProviderEnabled;
  final bool hasFineLocation;
  final bool hasCoarseLocation;
  final bool isApproximateOnly;
  final bool isIgnoringBatteryOptimizations;

  const OemLocationDiagnostics({
    this.manufacturer = '',
    this.model = '',
    this.sdkInt = 0,
    this.isTranssionXos = false,
    this.isAggressiveOem = false,
    this.gpsProviderEnabled = true,
    this.networkProviderEnabled = true,
    this.hasFineLocation = true,
    this.hasCoarseLocation = true,
    this.isApproximateOnly = false,
    this.isIgnoringBatteryOptimizations = true,
  });

  factory OemLocationDiagnostics.fromMap(Map<String, dynamic>? map) {
    if (map == null) return const OemLocationDiagnostics();
    return OemLocationDiagnostics(
      manufacturer: (map['manufacturer'] as String?)?.toLowerCase().trim() ?? '',
      model: (map['model'] as String?) ?? '',
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      isTranssionXos: (map['isTranssionXos'] as bool?) ?? false,
      isAggressiveOem: (map['isAggressiveOem'] as bool?) ?? false,
      gpsProviderEnabled: (map['gpsProviderEnabled'] as bool?) ?? true,
      networkProviderEnabled: (map['networkProviderEnabled'] as bool?) ?? true,
      hasFineLocation: (map['hasFineLocation'] as bool?) ?? true,
      hasCoarseLocation: (map['hasCoarseLocation'] as bool?) ?? true,
      isApproximateOnly: (map['isApproximateOnly'] as bool?) ?? false,
      isIgnoringBatteryOptimizations:
          (map['isIgnoringBatteryOptimizations'] as bool?) ?? true,
    );
  }

  bool get isLocationCompletelyDisabled =>
      !gpsProviderEnabled && !networkProviderEnabled;
}