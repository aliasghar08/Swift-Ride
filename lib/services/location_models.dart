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

enum VehicleMotionState { atRest, crawling, moving }

enum NetworkFusionReason {
  none,
  coldStart,
  atRestBatterySaver,
  urbanCanyonDropout,
  indoorMultipathAnchor,
}

class LocationUpdate {
  final double latitude;
  final double longitude;
  final double heading;
  final double speed;
  final double? accuracy;
  final String? provider;
  final bool isDeviceVibratingOrMoving;
  final String geohash;
  final DateTime timestamp;

  const LocationUpdate({
    required this.latitude,
    required this.longitude,
    required this.heading,
    this.speed = 0.0,
    this.accuracy,
    this.provider,
    this.isDeviceVibratingOrMoving = false,
    required this.geohash,
    required this.timestamp,
  });
}

enum LocationFetchStatus {
  ok,
  serviceDisabled,
  permissionDenied,
  permissionPermanentlyDenied,
  approximateOnly,
  timeout,
  error,
}

enum LocationIssueType {
  none,
  serviceDisabled,
  permissionDenied,
  permissionPermanentlyDenied,
  approximateOnly,
  hardwareOrTimeout,
}

class LocationIssue {
  final LocationIssueType type;
  final String title;
  final String message;

  const LocationIssue({
    required this.type,
    required this.title,
    required this.message,
  });

  static const LocationIssue none = LocationIssue(
    type: LocationIssueType.none,
    title: '',
    message: '',
  );

  bool get hasIssue => type != LocationIssueType.none;
}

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
  final bool isLocationEnabled;
  final bool isDeviceOnlyMode;
  final bool isGooglePlayServicesAvailable;
  final bool isPermissionPermanentlyDenied;
  final bool gpsProviderEnabled;
  final bool networkProviderEnabled;
  final bool hasFineLocation;
  final bool hasCoarseLocation;
  final bool hasCoarseOnlyLocation;
  final bool isApproximateOnly;
  final bool isIgnoringBatteryOptimizations;
  final bool isGoogleLocationAccuracyEnabled;
  final String oemFamily;
  final String manufacturerDisplayName;
  final bool iosReducedAccuracy;

  const OemLocationDiagnostics({
    this.manufacturer = '',
    this.model = '',
    this.sdkInt = 0,
    this.isTranssionXos = false,
    this.isAggressiveOem = false,
    this.isLocationEnabled = true,
    this.isDeviceOnlyMode = false,
    this.isGooglePlayServicesAvailable = true,
    this.isPermissionPermanentlyDenied = false,
    this.gpsProviderEnabled = true,
    this.networkProviderEnabled = true,
    this.hasFineLocation = true,
    this.hasCoarseLocation = true,
    this.hasCoarseOnlyLocation = false,
    this.isApproximateOnly = false,
    this.isIgnoringBatteryOptimizations = true,
    this.isGoogleLocationAccuracyEnabled = true,
    this.oemFamily = 'stock',
    this.manufacturerDisplayName = '',
    this.iosReducedAccuracy = false,
  });

  factory OemLocationDiagnostics.fromMap(Map<String, dynamic>? map) {
    if (map == null) return const OemLocationDiagnostics();
    final isApprox = (map['isApproximateOnly'] as bool?) ??
        (map['hasCoarseOnlyLocation'] as bool?) ??
        false;
    return OemLocationDiagnostics(
      manufacturer: (map['manufacturer'] as String?)?.toLowerCase().trim() ?? '',
      model: (map['model'] as String?) ?? '',
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      isTranssionXos: (map['isTranssionXos'] as bool?) ?? false,
      isAggressiveOem: (map['isAggressiveOem'] as bool?) ?? false,
      isLocationEnabled: (map['isLocationEnabled'] as bool?) ?? true,
      isDeviceOnlyMode: (map['isDeviceOnlyMode'] as bool?) ?? false,
      isGooglePlayServicesAvailable:
          (map['isGooglePlayServicesAvailable'] as bool?) ?? true,
      isPermissionPermanentlyDenied:
          (map['isPermissionPermanentlyDenied'] as bool?) ?? false,
      gpsProviderEnabled: (map['gpsProviderEnabled'] as bool?) ?? true,
      networkProviderEnabled: (map['networkProviderEnabled'] as bool?) ?? true,
      hasFineLocation: (map['hasFineLocation'] as bool?) ?? true,
      hasCoarseLocation: (map['hasCoarseLocation'] as bool?) ?? true,
      hasCoarseOnlyLocation: isApprox,
      isApproximateOnly: isApprox,
      isIgnoringBatteryOptimizations:
          (map['isIgnoringBatteryOptimizations'] as bool?) ?? true,
      isGoogleLocationAccuracyEnabled:
          (map['isGoogleLocationAccuracyEnabled'] as bool?) ?? true,
      oemFamily: (map['oemFamily'] as String?) ?? 'stock',
      manufacturerDisplayName: (map['manufacturerDisplayName'] as String?) ?? '',
      iosReducedAccuracy: (map['iosReducedAccuracy'] as bool?) ?? false,
    );
  }

  bool get isLocationCompletelyDisabled =>
      !isLocationEnabled || (!gpsProviderEnabled && !networkProviderEnabled);
}