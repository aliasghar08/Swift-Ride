import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/services/runtime_device_profiler.dart';
import '../core/utils/async_queues.dart';
import '../core/utils/geohash_util.dart';
import '../core/utils/lru_memoizer.dart';
import 'android_map_poi_service.dart';
import 'coordinate_parser.dart';
import 'ios_map_poi_service.dart';
import 'platform_map_poi_service.dart';
import 'polyline_service.dart';

/// Structured address returned from native platform geocoding engines.
class NativeGeocodedAddress {
  final String formattedAddress;
  final String title;
  final String subtitle;
  final String plotNumber;
  final String street;
  final String neighborhood;
  final String city;
  final String provider;
  final bool isGranular;
  final double confidence;
  final double distanceMeters;
  final String quarantinedCity;

  const NativeGeocodedAddress({
    required this.formattedAddress,
    this.title = '',
    this.subtitle = '',
    this.plotNumber = '',
    this.street = '',
    this.neighborhood = '',
    this.city = '',
    this.provider = '',
    this.isGranular = false,
    this.confidence = 0.0,
    this.distanceMeters = 0.0,
    this.quarantinedCity = '',
  });

  factory NativeGeocodedAddress.fromMap(Map<dynamic, dynamic> map) {
    return NativeGeocodedAddress(
      formattedAddress: (map['formattedAddress'] as String?) ?? '',
      title: (map['title'] as String?) ?? '',
      subtitle: (map['subtitle'] as String?) ?? '',
      plotNumber: (map['plotNumber'] as String?) ?? '',
      street: (map['street'] as String?) ?? '',
      neighborhood: (map['neighborhood'] as String?) ?? '',
      city: (map['city'] as String?) ?? '',
      provider: (map['provider'] as String?) ?? '',
      isGranular: (map['isGranular'] as bool?) ?? false,
      confidence: ((map['confidence'] as num?) ?? 0.0).toDouble(),
      distanceMeters: ((map['distanceMeters'] as num?) ?? 0.0).toDouble(),
      quarantinedCity: (map['quarantinedCity'] as String?) ?? '',
    );
  }

  Map<String, dynamic> toMap() => {
        'formattedAddress': formattedAddress,
        'title': title,
        'subtitle': subtitle,
        'plotNumber': plotNumber,
        'street': street,
        'neighborhood': neighborhood,
        'city': city,
        'provider': provider,
        'isGranular': isGranular,
        'confidence': confidence,
        'distanceMeters': distanceMeters,
        'quarantinedCity': quarantinedCity,
      };
}

/// Representation of geographical coordinates (latitude, longitude).
class LatLng {
  final double latitude;
  final double longitude;

  const LatLng(this.latitude, this.longitude);

  Map<String, dynamic> toJson() => {
        'latitude': latitude,
        'longitude': longitude,
      };

  factory LatLng.fromJson(Map<String, dynamic> json) => LatLng(
        (json['latitude'] as num).toDouble(),
        (json['longitude'] as num).toDouble(),
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LatLng &&
          runtimeType == other.runtimeType &&
          (latitude - other.latitude).abs() < 1e-7 &&
          (longitude - other.longitude).abs() < 1e-7;

  @override
  int get hashCode => Object.hash(
        (latitude * 1e5).round(),
        (longitude * 1e5).round(),
      );

  @override
  String toString() => 'LatLng($latitude, $longitude)';
}

/// Lightweight Google Maps Point-of-Interest payload emitted on native POI tap.
class MapPoi {
  final String placeId;
  final String name;
  final LatLng location;

  const MapPoi({
    required this.placeId,
    required this.name,
    required this.location,
  });

  static MapPoi? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final placeId = (raw['placeId'] as String?)?.trim() ?? '';
    final name = (raw['name'] as String?)?.trim() ?? '';
    final lat = (raw['latitude'] as num?)?.toDouble();
    final lng = (raw['longitude'] as num?)?.toDouble();
    if (placeId.isEmpty || name.isEmpty || lat == null || lng == null) {
      return null;
    }
    return MapPoi(
      placeId: placeId,
      name: name,
      location: LatLng(lat, lng),
    );
  }

  Map<String, dynamic> toJson() => {
        'placeId': placeId,
        'name': name,
        'latitude': location.latitude,
        'longitude': location.longitude,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MapPoi &&
          runtimeType == other.runtimeType &&
          placeId == other.placeId &&
          name == other.name &&
          location == other.location;

  @override
  int get hashCode => Object.hash(placeId, name, location);
}

/// Bounding box defined by southwest and northeast [LatLng] coordinates.
class LatLngBounds {
  final LatLng southwest;
  final LatLng northeast;

  const LatLngBounds({required this.southwest, required this.northeast});

  bool contains(LatLng point) {
    return point.latitude >= southwest.latitude &&
        point.latitude <= northeast.latitude &&
        point.longitude >= southwest.longitude &&
        point.longitude <= northeast.longitude;
  }

  Map<String, dynamic> toJson() => {
        'southwest': southwest.toJson(),
        'northeast': northeast.toJson(),
      };
}

/// Represents the camera viewpoint over the native map.
class CameraPosition {
  final LatLng target;
  final double zoom;
  final double tilt;
  final double bearing;

  const CameraPosition({
    required this.target,
    this.zoom = 14.0,
    this.tilt = 0.0,
    this.bearing = 0.0,
  });

  Map<String, dynamic> toMap() => {
        'target': target.toJson(),
        'zoom': zoom,
        'tilt': tilt,
        'bearing': bearing,
      };

  @override
  String toString() =>
      'CameraPosition(target: $target, zoom: $zoom, tilt: $tilt, bearing: $bearing)';
}

/// Encapsulates instructions to update the native camera viewport.
class CameraUpdate {
  final Map<String, dynamic> _params;
  CameraUpdate._(this._params);

  static CameraUpdate newLatLng(LatLng latLng) => CameraUpdate._({
        'type': 'newLatLng',
        'target': latLng.toJson(),
      });

  static CameraUpdate newLatLngZoom(LatLng latLng, double zoom) =>
      CameraUpdate._({
        'type': 'newLatLngZoom',
        'target': latLng.toJson(),
        'zoom': zoom,
      });

  static CameraUpdate newLatLngBounds(LatLngBounds bounds, double padding) =>
      CameraUpdate._({
        'type': 'newLatLngBounds',
        'southwest': bounds.southwest.toJson(),
        'northeast': bounds.northeast.toJson(),
        'padding': padding,
      });

  static CameraUpdate newCameraPosition(CameraPosition position) =>
      CameraUpdate._({
        'type': 'newCameraPosition',
        'target': position.target.toJson(),
        'zoom': position.zoom,
        'tilt': position.tilt,
        'bearing': position.bearing,
      });

  static CameraUpdate zoomTo(double zoom) => CameraUpdate._({
        'type': 'zoomTo',
        'zoom': zoom,
      });

  Map<String, dynamic> toJson() => _params;
}

/// Identifier for map markers.
@immutable
class MarkerId {
  final String value;
  const MarkerId(this.value);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkerId &&
          runtimeType == other.runtimeType &&
          value == other.value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'MarkerId($value)';
}

/// Description of marker icons (stock color hues, default pins, or custom bytes).
class BitmapDescriptor {
  final dynamic _data;
  const BitmapDescriptor._(this._data);

  static const double hueRed = 0.0;
  static const double hueOrange = 30.0;
  static const double hueYellow = 60.0;
  static const double hueGreen = 120.0;
  static const double hueCyan = 180.0;
  static const double hueAzure = 210.0;
  static const double hueBlue = 240.0;
  static const double hueViolet = 270.0;
  static const double hueMagenta = 300.0;
  static const double hueRose = 330.0;

  static BitmapDescriptor defaultMarkerWithHue(double hue) =>
      BitmapDescriptor._({'type': 'hue', 'hue': hue});

  static const BitmapDescriptor defaultMarker =
      BitmapDescriptor._({'type': 'default'});

  static BitmapDescriptor bytes(Uint8List bytes) =>
      BitmapDescriptor._({'type': 'bytes', 'bytes': bytes});

  dynamic get rawData => _data;
}

/// Info window displayed when tapping a native marker.
class InfoWindow {
  final String? title;
  final String? snippet;
  final VoidCallback? onTap;

  const InfoWindow({this.title, this.snippet, this.onTap});

  static const InfoWindow noText = InfoWindow();
}

/// Represents an interactive marker on the native map view.
class Marker {
  final MarkerId markerId;
  final LatLng position;
  final BitmapDescriptor icon;
  final Offset anchor;
  final double rotation;
  final bool flat;
  final InfoWindow infoWindow;
  final int zIndex;
  final int zIndexInt;
  final VoidCallback? onTap;

  const Marker({
    required this.markerId,
    required this.position,
    this.icon = BitmapDescriptor.defaultMarker,
    this.anchor = const Offset(0.5, 1.0),
    this.rotation = 0.0,
    this.flat = false,
    this.infoWindow = InfoWindow.noText,
    this.zIndex = 0,
    int? zIndexInt,
    this.onTap,
  }) : zIndexInt = zIndexInt ?? zIndex;

  Map<String, dynamic> toJson() => {
        'id': markerId.value,
        'latitude': position.latitude,
        'longitude': position.longitude,
        'title': infoWindow.title ?? '',
        'snippet': infoWindow.snippet ?? '',
        'rotation': rotation,
        'anchorX': anchor.dx,
        'anchorY': anchor.dy,
        'zIndex': zIndexInt,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Marker &&
          runtimeType == other.runtimeType &&
          markerId == other.markerId &&
          position == other.position &&
          rotation == other.rotation &&
          zIndexInt == other.zIndexInt &&
          infoWindow.title == other.infoWindow.title;

  @override
  int get hashCode =>
      Object.hash(markerId, position, rotation, zIndexInt, infoWindow.title);
}

/// Identifier for map polylines.
@immutable
class PolylineId {
  final String value;
  const PolylineId(this.value);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PolylineId &&
          runtimeType == other.runtimeType &&
          value == other.value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'PolylineId($value)';
}

/// Pattern item for dashed/dotted native lines.
class PatternItem {
  final String type;
  final double length;
  const PatternItem.dash(this.length) : type = 'dash';
  const PatternItem.gap(this.length) : type = 'gap';
  const PatternItem.dot()
      : type = 'dot',
        length = 0.0;
}

/// Cap style for native line endpoints.
class Cap {
  static const roundCap = Cap._('round');
  static const squareCap = Cap._('square');
  static const buttCap = Cap._('butt');
  final String type;
  const Cap._(this.type);
}

/// Joint type for line corners.
class JointType {
  static const round = JointType._('round');
  static const bevel = JointType._('bevel');
  static const miter = JointType._('miter');
  final String type;
  const JointType._(this.type);
}

/// Represents a route polyline on the native map view.
class Polyline {
  final PolylineId polylineId;
  final List<LatLng> points;
  final Color color;
  final int width;
  final int zIndex;
  final int zIndexInt;
  final bool geodesic;
  final List<PatternItem>? patterns;
  final Cap? startCap;
  final Cap? endCap;
  final JointType? jointType;

  const Polyline({
    required this.polylineId,
    required this.points,
    this.color = const Color(0xFF000000),
    this.width = 5,
    this.zIndex = 0,
    int? zIndexInt,
    this.geodesic = false,
    this.patterns,
    this.startCap,
    this.endCap,
    this.jointType,
  }) : zIndexInt = zIndexInt ?? zIndex;

  Map<String, dynamic> toJson() => {
        'id': polylineId.value,
        'color': color.toARGB32(),
        'width': width.toDouble(),
        'points': points
            .map((p) => {
                  'latitude': p.latitude,
                  'longitude': p.longitude,
                })
            .toList(),
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Polyline &&
          runtimeType == other.runtimeType &&
          polylineId == other.polylineId &&
          listEquals(points, other.points) &&
          color == other.color &&
          width == other.width;

  @override
  int get hashCode => Object.hash(polylineId, points.length, color, width);
}

/// Identifier for map circles.
@immutable
class CircleId {
  final String value;
  const CircleId(this.value);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CircleId &&
          runtimeType == other.runtimeType &&
          value == other.value;

  @override
  int get hashCode => value.hashCode;
}

/// Represents a circular radius overlay on the native map view.
class Circle {
  final CircleId circleId;
  final LatLng center;
  final double radius;
  final Color fillColor;
  final Color strokeColor;
  final int strokeWidth;

  const Circle({
    required this.circleId,
    required this.center,
    required this.radius,
    this.fillColor = const Color(0x00000000),
    this.strokeColor = const Color(0xFF000000),
    this.strokeWidth = 1,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Circle &&
          runtimeType == other.runtimeType &&
          circleId == other.circleId;

  @override
  int get hashCode => circleId.hashCode;
}

enum MapType { none, normal, satellite, terrain, hybrid }

/// Controller communicating with an active native platform map view instance.
class NativeMapController {
  final int viewId;
  final MethodChannel _channel;
  final PlatformMapPoiService _poiService;
  ValueChanged<MapPoi>? onPoiTap;

  NativeMapController(
    this.viewId, {
    this.onPoiTap,
    PlatformMapPoiService? poiService,
  })  : _channel = MethodChannel('com.swiftride.app/native_map_view_$viewId'),
        _poiService = poiService ?? _resolvePlatformPoiService();

  static PlatformMapPoiService _resolvePlatformPoiService() {
    if (!kIsWeb) {
      try {
        if (Platform.isIOS) return const IosMapPoiService();
      } catch (_) {}
    }
    return const AndroidMapPoiService();
  }

  /// Parses an incoming `"onPoiTap"` MethodChannel payload into a [MapPoi].
  static MapPoi? parsePoiEvent(dynamic arguments) => MapPoi.fromMap(arguments);

  /// Dispatches incoming native MethodChannel events (including `"onPoiTap"`).
  bool handleMethodCall(MethodCall call) {
    if (call.method == 'onPoiTap') {
      final poi = _poiService.parsePoiEvent(call.arguments);
      if (poi != null) {
        onPoiTap?.call(poi);
        return true;
      }
    }
    return false;
  }

  Future<bool> animateCamera(dynamic update, {double? zoom}) async {
    try {
      if (update is LatLng) {
        final args = <String, dynamic>{
          'latitude': update.latitude,
          'longitude': update.longitude,
        };
        if (zoom != null) args['zoom'] = zoom;
        final res = await _channel.invokeMethod<bool>('animateCamera', args);
        return res ?? false;
      } else if (update is CameraPosition) {
        final res = await _channel.invokeMethod<bool>('animateCamera', {
          'latitude': update.target.latitude,
          'longitude': update.target.longitude,
          'zoom': update.zoom,
          'tilt': update.tilt,
          'bearing': update.bearing,
        });
        return res ?? false;
      } else if (update is CameraUpdate) {
        final params = update.toJson();
        final type = params['type'] as String?;
        if (type == 'newLatLng' || type == 'newLatLngZoom') {
          final target = params['target'] as Map<String, dynamic>;
          final args = <String, dynamic>{
            'latitude': target['latitude'],
            'longitude': target['longitude'],
          };
          if (params['zoom'] != null) args['zoom'] = params['zoom'];
          final res = await _channel.invokeMethod<bool>('animateCamera', args);
          return res ?? false;
        } else if (type == 'newCameraPosition') {
          final target = params['target'] as Map<String, dynamic>;
          final args = <String, dynamic>{
            'latitude': target['latitude'],
            'longitude': target['longitude'],
            if (params['zoom'] != null) 'zoom': params['zoom'],
            if (params['tilt'] != null) 'tilt': params['tilt'],
            if (params['bearing'] != null) 'bearing': params['bearing'],
          };
          final res = await _channel.invokeMethod<bool>('animateCamera', args);
          return res ?? false;
        } else if (type == 'newLatLngBounds') {
          final sw = params['southwest'] as Map<String, dynamic>;
          final ne = params['northeast'] as Map<String, dynamic>;
          final centerLat = ((sw['latitude'] as num) + (ne['latitude'] as num)) / 2;
          final centerLng =
              ((sw['longitude'] as num) + (ne['longitude'] as num)) / 2;
          final res = await _channel.invokeMethod<bool>('animateCamera', {
            'latitude': centerLat,
            'longitude': centerLng,
            'zoom': 14.5,
          });
          return res ?? false;
        } else if (type == 'zoomTo') {
          final res = await _channel.invokeMethod<bool>('animateCamera', {
            'zoom': params['zoom'],
          });
          return res ?? false;
        }
      }
      return false;
    } catch (e) {
      debugPrint('[NativeMapController] animateCamera failed: $e');
      return false;
    }
  }

  final ConflatedTaskSlot<
      ({
        LatLng target,
        double bearing,
        double zoom,
        double tilt,
        double? topPadding,
        double? bottomPadding,
        int durationMs,
      }),
      bool> _followCameraSlot = ConflatedTaskSlot();

  bool _isMapReady = false;
  ({
    LatLng target,
    double bearing,
    double zoom,
    double? tilt,
    double? topPadding,
    double? bottomPadding,
    int durationMs,
    bool force,
  })? _pendingFollowPose;

  LatLng? _lastFollowTarget;
  double? _lastFollowBearing;
  double? _lastFollowZoom;
  double? _lastFollowTilt;
  double? _lastFollowTopPadding;
  double? _lastFollowBottomPadding;

  /// Marks the underlying native map ready and replays any queued Driving Mode camera.
  void markMapReady() {
    _isMapReady = true;
    final pending = _pendingFollowPose;
    _pendingFollowPose = null;
    if (pending != null) {
      unawaited(
        followNavigation(
          target: pending.target,
          bearing: pending.bearing,
          zoom: pending.zoom,
          tilt: pending.tilt,
          topPadding: pending.topPadding,
          bottomPadding: pending.bottomPadding,
          durationMs: pending.durationMs,
          force: pending.force,
        ),
      );
    }
  }

  /// Computes driving-mode `topPadding` from [screenHeight] and [bottomPadding]
  /// so Google Maps' padded center places the vehicle puck in the lower third
  /// (~62-66% down in portrait) while clamping safely on short/landscape screens.
  static double computeDrivingTopPadding({
    required double screenHeight,
    required double bottomPadding,
  }) {
    if (screenHeight < 420.0) return 0.0;
    final maxTop = math.max(110.0, screenHeight - bottomPadding - 180.0);
    return (bottomPadding + screenHeight * 0.24).clamp(110.0, maxTop);
  }

  /// Computes initial look-ahead bearing along [polylinePoints] from [origin]
  /// so stationary drivers entering Driving Mode align along the road ahead.
  static double? computeLookAheadBearing(
    LatLng origin,
    List<LatLng> polylinePoints, {
    double minAheadMeters = 25.0,
  }) {
    if (polylinePoints.isEmpty) return null;
    var bestIdx = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < polylinePoints.length; i++) {
      final d = GeohashUtil.distanceKm(
        origin.latitude,
        origin.longitude,
        polylinePoints[i].latitude,
        polylinePoints[i].longitude,
      );
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    LatLng? ahead;
    for (var i = bestIdx; i < polylinePoints.length; i++) {
      final dMeters = GeohashUtil.distanceKm(
            origin.latitude,
            origin.longitude,
            polylinePoints[i].latitude,
            polylinePoints[i].longitude,
          ) *
          1000.0;
      if (dMeters >= minAheadMeters) {
        ahead = polylinePoints[i];
        break;
      }
    }
    ahead ??= polylinePoints.last;
    final distMeters = GeohashUtil.distanceKm(
          origin.latitude,
          origin.longitude,
          ahead.latitude,
          ahead.longitude,
        ) *
        1000.0;
    if (distMeters < 2.0) return null;
    final lat1 = origin.latitude * math.pi / 180.0;
    final lat2 = ahead.latitude * math.pi / 180.0;
    final dLng = (ahead.longitude - origin.longitude) * math.pi / 180.0;
    final y = math.sin(dLng) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
    return ((math.atan2(y, x) * 180.0 / math.pi) + 360.0) % 360.0;
  }

  /// Returns adaptive 3D camera, building, gesture, and polyline vertex budgets
  /// for the active [DevicePerformanceTier].
  static ({
    double tilt,
    bool buildingsEnabled,
    bool indoorEnabled,
    bool tiltGesturesEnabled,
    bool rotateGesturesEnabled,
    int maxPolylinePoints,
  }) navigationCameraConfig(DevicePerformanceTier tier) {
    return switch (tier) {
      DevicePerformanceTier.ultra => (
          tilt: 48.0,
          buildingsEnabled: true,
          indoorEnabled: true,
          tiltGesturesEnabled: true,
          rotateGesturesEnabled: true,
          maxPolylinePoints: 400,
        ),
      DevicePerformanceTier.balanced => (
          tilt: 35.0,
          buildingsEnabled: false,
          indoorEnabled: true,
          tiltGesturesEnabled: true,
          rotateGesturesEnabled: true,
          maxPolylinePoints: 200,
        ),
      DevicePerformanceTier.survival => (
          tilt: 32.0,
          buildingsEnabled: false,
          indoorEnabled: false,
          tiltGesturesEnabled: true,
          rotateGesturesEnabled: true,
          maxPolylinePoints: 100,
        ),
    };
  }

  static double _shortestBearingDeltaDeg(double a, double b) {
    return (((b - a + 540.0) % 360.0) - 180.0).abs();
  }

  /// Applies runtime 3D building, indoor, and gesture settings for the active
  /// [RuntimeDeviceProfiler] tier.
  Future<bool> applyNavigationTierConfig([DevicePerformanceTier? tierOverride]) async {
    final cfg = navigationCameraConfig(tierOverride ?? RuntimeDeviceProfiler.instance.tier);
    try {
      final res = await _channel.invokeMethod<bool>('setMapConfig', {
        'buildingsEnabled': cfg.buildingsEnabled,
        'indoorEnabled': cfg.indoorEnabled,
        'tiltGesturesEnabled': cfg.tiltGesturesEnabled,
        'rotateGesturesEnabled': cfg.rotateGesturesEnabled,
      });
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 3D navigation perspective follow camera with movement/bearing deadband
  /// (`< 3.0 m` AND `< 4.0°`, bypassed when [force] is true) and single-slot
  /// conflation so rapid GPS ticks never flood or cancel in-flight animations.
  Future<bool> followNavigation({
    required LatLng target,
    required double bearing,
    double zoom = 17.5,
    double? tilt,
    double? topPadding,
    double? bottomPadding,
    int durationMs = 280,
    bool force = false,
  }) async {
    if (!_isMapReady && !Platform.environment.containsKey('FLUTTER_TEST')) {
      _pendingFollowPose = (
        target: target,
        bearing: bearing,
        zoom: zoom,
        tilt: tilt,
        topPadding: topPadding,
        bottomPadding: bottomPadding,
        durationMs: durationMs,
        force: force,
      );
      return true;
    }

    final effectiveTilt =
        tilt ?? navigationCameraConfig(RuntimeDeviceProfiler.instance.tier).tilt;

    final prevTarget = _lastFollowTarget;
    final prevBearing = _lastFollowBearing;
    if (!force && prevTarget != null && prevBearing != null) {
      final movedMeters = GeohashUtil.distanceKm(
            prevTarget.latitude,
            prevTarget.longitude,
            target.latitude,
            target.longitude,
          ) *
          1000.0;
      final bearingDelta = _shortestBearingDeltaDeg(prevBearing, bearing);
      final sameZoom = _lastFollowZoom == zoom;
      final sameTilt = _lastFollowTilt == effectiveTilt;
      final sameTopPad = _lastFollowTopPadding == topPadding;
      final samePad = _lastFollowBottomPadding == bottomPadding;
      if (movedMeters < 3.0 &&
          bearingDelta < 4.0 &&
          sameZoom &&
          sameTilt &&
          sameTopPad &&
          samePad) {
        return false;
      }
    }

    try {
      return await _followCameraSlot.submit(
        (
          target: target,
          bearing: bearing,
          zoom: zoom,
          tilt: effectiveTilt,
          topPadding: topPadding,
          bottomPadding: bottomPadding,
          durationMs: durationMs,
        ),
        (pose) async {
          _lastFollowTarget = pose.target;
          _lastFollowBearing = pose.bearing;
          _lastFollowZoom = pose.zoom;
          _lastFollowTilt = pose.tilt;
          _lastFollowTopPadding = pose.topPadding;
          _lastFollowBottomPadding = pose.bottomPadding;

          final args = <String, dynamic>{
            'latitude': pose.target.latitude,
            'longitude': pose.target.longitude,
            'zoom': pose.zoom,
            'tilt': pose.tilt,
            'bearing': pose.bearing,
            'durationMs': pose.durationMs,
            if (pose.topPadding != null)
              'paddingTop': pose.topPadding!.round(),
            if (pose.bottomPadding != null)
              'paddingBottom': pose.bottomPadding!.round(),
          };
          final res = await _channel.invokeMethod<bool>('animateCamera', args);
          return res ?? false;
        },
      );
    } on ConflatedSupersededException {
      return false;
    } catch (e) {
      debugPrint('[NativeMapController] followNavigation failed: $e');
      return false;
    }
  }

  Future<void> moveCamera(dynamic update) => animateCamera(update);

  @visibleForTesting
  static List<Marker> filterMarkersForTier(
    Set<Marker> markers, {
    required bool isSurvival,
  }) {
    if (!isSurvival) return markers.toList();
    int driverMarkerCount = 0;
    return markers.where((m) {
      final id = m.markerId.value.toLowerCase();
      if (id.startsWith('driver_') || id.contains('nearby_driver')) {
        driverMarkerCount++;
        return driverMarkerCount <= 8;
      }
      return true;
    }).toList();
  }

  Future<void> setMarkers(Set<Marker> markers) async {
    try {
      final isSurvival =
          RuntimeDeviceProfiler.instance.tier == DevicePerformanceTier.survival;
      final filteredMarkers =
          filterMarkersForTier(markers, isSurvival: isSurvival);

      final list = filteredMarkers.map((m) {
        return {
          'id': m.markerId.value,
          'latitude': m.position.latitude,
          'longitude': m.position.longitude,
          'title': m.infoWindow.title ?? '',
          'rotation': m.rotation,
          'hue': _markerHue(m),
          'zIndex': m.zIndexInt,
        };
      }).toList();

      await _channel.invokeMethod('setMarkers', {'markers': list});
    } catch (e) {
      debugPrint('[NativeMapController] setMarkers failed: $e');
    }
  }

  Future<void> clearMarkers() async {
    try {
      await _channel.invokeMethod('clearMarkers');
    } catch (e) {
      debugPrint('[NativeMapController] clearMarkers failed: $e');
    }
  }

  double _markerHue(Marker m) {
    final id = m.markerId.value.toLowerCase();
    if (id.contains('pickup')) return 120.0; // Green
    if (id.contains('dropoff')) return 0.0; // Red
    if (id.contains('driver')) return 195.0; // Cyan
    return 210.0; // Blue default
  }

  Future<void> setPolylines(Set<Polyline> polylines) async {
    try {
      final maxPts = RuntimeDeviceProfiler.instance.maxPolylinePoints;
      final list = <Map<String, dynamic>>[];
      for (final p in polylines) {
        final decimated = await PolylineSimplifier.decimateAsync(p.points, maxPts);
        list.add(
          Polyline(
            polylineId: p.polylineId,
            points: decimated,
            color: p.color,
            width: p.width,
            geodesic: p.geodesic,
            patterns: p.patterns,
            zIndex: p.zIndex,
          ).toJson(),
        );
      }
      await _channel.invokeMethod('setPolylines', {'polylines': list});
    } catch (e) {
      debugPrint('[NativeMapController] setPolylines failed: $e');
    }
  }

  Future<void> setBuildingsEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod('setBuildingsEnabled', {'enabled': enabled});
    } catch (e) {
      debugPrint('[NativeMapController] setBuildingsEnabled failed: $e');
    }
  }

  Future<void> setMyLocationEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod('setMyLocationEnabled', {'enabled': enabled});
    } catch (e) {
      debugPrint('[NativeMapController] setMyLocationEnabled failed: $e');
    }
  }

  Future<void> setTrafficEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod('setTrafficEnabled', {'enabled': enabled});
    } catch (e) {
      debugPrint('[NativeMapController] setTrafficEnabled failed: $e');
    }
  }

  Future<void> setMapStyle(String? jsonStyle) async {
    if (jsonStyle == null) return;
    try {
      await _channel.invokeMethod('setMapStyle', {'style': jsonStyle});
    } catch (e) {
      debugPrint('[NativeMapController] setMapStyle failed: $e');
    }
  }

  /// Sets native map padding so the Google attribution logo remains visible above
  /// bottom sheets and [ReservedBottomAdBar].
  Future<void> setPadding(EdgeInsets padding) =>
      _poiService.applyViewportPadding(_channel, padding);

  Future<void> onPause() async {
    try {
      await _channel.invokeMethod('onPause');
    } catch (_) {}
  }

  Future<void> onResume() async {
    try {
      await _channel.invokeMethod('onResume');
    } catch (_) {}
  }

  Future<void> onLowMemory() async {
    try {
      await _channel.invokeMethod('onLowMemory');
    } catch (_) {}
  }

  void dispose() {
    _followCameraSlot.cancel();
    onPoiTap = null;
  }
}

/// Backwards compatibility alias
typedef GoogleMapController = NativeMapController;

List<LatLng> _decimatePolylineIsolate(({List<LatLng> points, int maxPoints}) args) =>
    PolylineSimplifier.decimate(args.points, args.maxPoints);

class PolylineSimplifier {
  static final LruMemoizer<Object, List<LatLng>> _decimateCache =
      LruMemoizer<Object, List<LatLng>>(maxEntries: 32);

  /// Offloads Douglas-Peucker decimation to a background isolate when the
  /// polyline exceeds 300 points so low-end UI threads stay jank-free.
  static Future<List<LatLng>> decimateAsync(List<LatLng> points, int maxPoints) {
    if (points.length <= 300 || points.length <= maxPoints || maxPoints < 2) {
      return Future.value(decimate(points, maxPoints));
    }
    return compute(_decimatePolylineIsolate, (points: points, maxPoints: maxPoints));
  }

  /// Culls far off-screen polyline vertices outside a bounding box around
  /// [center] for long intercity routes (> 50 km) before running decimation.
  static List<LatLng> cullToViewport(
    List<LatLng> points, {
    required LatLng center,
    double radiusDeg = 0.25,
  }) {
    if (points.length < 40) return points;
    final minLat = center.latitude - radiusDeg;
    final maxLat = center.latitude + radiusDeg;
    final minLng = center.longitude - radiusDeg;
    final maxLng = center.longitude + radiusDeg;

    final out = <LatLng>[points.first];
    for (int i = 1; i < points.length - 1; i++) {
      final p = points[i];
      if (p.latitude >= minLat &&
          p.latitude <= maxLat &&
          p.longitude >= minLng &&
          p.longitude <= maxLng) {
        out.add(p);
      }
    }
    out.add(points.last);
    return out.length >= 2 ? out : points;
  }

  /// Simplifies a polyline to at most [maxPoints] vertices using Douglas-Peucker
  /// decimation (with iterative tolerance escalation if needed).
  static List<LatLng> decimate(List<LatLng> points, int maxPoints) {
    if (points.length <= maxPoints || maxPoints < 2) return points;

    final memoKey = (
      points.length,
      points.first.latitude,
      points.first.longitude,
      points.last.latitude,
      points.last.longitude,
      maxPoints,
    );
    return _decimateCache.getOrCompute(memoKey, () {
      double tolerance = 0.00005; // ~5m
      var simplified = _douglasPeucker(points, tolerance);
      while (simplified.length > maxPoints && tolerance < 0.05) {
        tolerance *= 1.8;
        simplified = _douglasPeucker(points, tolerance);
      }
      if (simplified.length <= maxPoints) return simplified;

      // Uniform stride fallback preserving start and end
      final out = <LatLng>[points.first];
      final step = (simplified.length - 1) / (maxPoints - 1);
      for (int i = 1; i < maxPoints - 1; i++) {
        out.add(simplified[(i * step).round()]);
      }
      out.add(points.last);
      return out;
    });
  }

  static List<LatLng> _douglasPeucker(List<LatLng> pts, double epsilon) {
    if (pts.length < 3) return pts;

    final keep = List<bool>.filled(pts.length, false);
    keep[0] = true;
    keep[pts.length - 1] = true;

    // Explicit LIFO stack of inclusive [startIdx, endIdx] spans.
    final stack = <(int, int)>[(0, pts.length - 1)];

    while (stack.isNotEmpty) {
      final (startIdx, endIdx) = stack.removeLast();
      if (endIdx - startIdx < 2) continue;

      double maxDist = 0.0;
      int splitIdx = startIdx;
      final start = pts[startIdx];
      final end = pts[endIdx];

      for (int i = startIdx + 1; i < endIdx; i++) {
        final d = _perpendicularDist(pts[i], start, end);
        if (d > maxDist) {
          maxDist = d;
          splitIdx = i;
        }
      }

      if (maxDist > epsilon) {
        keep[splitIdx] = true;
        stack.add((startIdx, splitIdx));
        stack.add((splitIdx, endIdx));
      }
    }

    final result = <LatLng>[];
    for (int i = 0; i < pts.length; i++) {
      if (keep[i]) result.add(pts[i]);
    }
    return result;
  }

  static double _perpendicularDist(LatLng p, LatLng a, LatLng b) {
    final dx = b.longitude - a.longitude;
    final dy = b.latitude - a.latitude;
    if (dx == 0 && dy == 0) {
      final px = p.longitude - a.longitude;
      final py = p.latitude - a.latitude;
      return math.sqrt(px * px + py * py);
    }
    final num = (dy * p.longitude -
            dx * p.latitude +
            b.longitude * a.latitude -
            b.latitude * a.longitude)
        .abs();
    return num / math.sqrt(dy * dy + dx * dx);
  }
}

/// Service interacting with native platform MethodChannels for
/// Map utilities, location telemetry, and reverse geocoding.
class NativeMapService {
  NativeMapService._();
  static final NativeMapService instance = NativeMapService._();

  static const MethodChannel _mapChannel =
      MethodChannel('com.dartnexuslab.swiftride/map');
  static const MethodChannel _altMapChannel =
      MethodChannel('com.swiftride.app/map');

  static const MethodChannel _locationChannel =
      MethodChannel('com.dartnexuslab.swiftride/location');
  static const MethodChannel _altLocationChannel =
      MethodChannel('com.swiftride.app/location');

  static Future<T?> _invokeWithFallback<T>(
    MethodChannel primary,
    MethodChannel fallback,
    String method, [
    dynamic arguments,
  ]) async {
    try {
      return await primary.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      try {
        return await fallback.invokeMethod<T>(method, arguments);
      } catch (_) {
        return null;
      }
    } catch (e) {
      try {
        return await fallback.invokeMethod<T>(method, arguments);
      } catch (_) {
        return null;
      }
    }
  }

  /// Checks if location permission is granted by the native OS.
  Future<bool> checkLocationPermissions() async {
    final res = await _invokeWithFallback<bool>(
      _locationChannel,
      _altLocationChannel,
      'checkLocationPermissions',
    );
    return res ?? false;
  }

  /// Requests location permissions asynchronously from the native OS.
  Future<bool> requestLocationPermissions() async {
    final res = await _invokeWithFallback<bool>(
      _locationChannel,
      _altLocationChannel,
      'requestLocationPermissions',
    );
    return res ?? false;
  }

  /// Fetches the latest genuine GPS position from native location services.
  Future<LatLng?> getCurrentLocation() async {
    final map = await _invokeWithFallback<Map<dynamic, dynamic>>(
      _locationChannel,
      _altLocationChannel,
      'getCurrentLocation',
    );
    if (map != null && map.containsKey('latitude') && map.containsKey('longitude')) {
      final lat = (map['latitude'] as num).toDouble();
      final lng = (map['longitude'] as num).toDouble();
      return LatLng(lat, lng);
    }
    return null;
  }

  /// Performs reverse geocoding via native Geocoder (Android) or CLGeocoder (iOS).
  Future<String?> reverseGeocode(double latitude, double longitude) async {
    // 1. Try structured detailed geocode first
    try {
      final detailed = await reverseGeocodeDetailed(latitude, longitude);
      if (detailed != null && detailed.formattedAddress.isNotEmpty) {
        return detailed.formattedAddress;
      }
    } catch (_) {}

    final res = await _invokeWithFallback<String>(
      _locationChannel,
      _altLocationChannel,
      'reverseGeocode',
      {'latitude': latitude, 'longitude': longitude},
    );
    return res;
  }

  /// Performs structured reverse geocoding returning plot, street, landmark, and provider.
  Future<NativeGeocodedAddress?> reverseGeocodeDetailed(
    double latitude,
    double longitude,
  ) async {
    final map = await _invokeWithFallback<Map<dynamic, dynamic>>(
      _locationChannel,
      _altLocationChannel,
      'reverseGeocodeDetailed',
      {'latitude': latitude, 'longitude': longitude},
    );
    if (map != null) {
      return NativeGeocodedAddress.fromMap(map);
    }
    final mapRes = await _invokeWithFallback<Map<dynamic, dynamic>>(
      _mapChannel,
      _altMapChannel,
      'reverseGeocodeDetailed',
      {'latitude': latitude, 'longitude': longitude},
    );
    if (mapRes != null) {
      return NativeGeocodedAddress.fromMap(mapRes);
    }
    return null;
  }

  /// Rapid map pan reverse geocoding with native cancellation of superseded tasks.
  Future<NativeGeocodedAddress?> panReverseGeocode(
    double latitude,
    double longitude,
  ) async {
    final map = await _invokeWithFallback<Map<dynamic, dynamic>>(
      _locationChannel,
      _altLocationChannel,
      'panReverseGeocode',
      {'latitude': latitude, 'longitude': longitude},
    );
    if (map != null) {
      return NativeGeocodedAddress.fromMap(map);
    }
    final mapRes = await _invokeWithFallback<Map<dynamic, dynamic>>(
      _mapChannel,
      _altMapChannel,
      'panReverseGeocode',
      {'latitude': latitude, 'longitude': longitude},
    );
    if (mapRes != null) {
      return NativeGeocodedAddress.fromMap(mapRes);
    }
    return null;
  }

  /// Cancels in-flight map pan geocoding on native platform.
  Future<void> cancelPendingGeocode() async {
    await _invokeWithFallback<dynamic>(
      _locationChannel,
      _altLocationChannel,
      'cancelPendingGeocode',
    );
    await _invokeWithFallback<dynamic>(
      _mapChannel,
      _altMapChannel,
      'cancelPendingGeocode',
    );
  }

  /// Checks whether [address] contains granular plot, house, street, or premise
  /// details rather than just a broad neighborhood or city name.
  static bool isGranularAddress(String? address) {
    if (address == null) return false;
    final trimmed = address.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('Location (') ||
        trimmed.startsWith('Pinned Spot') ||
        trimmed == 'Pinned Location' ||
        trimmed.startsWith('Coordinates:')) {
      return false;
    }

    // Raw Plus Code at the start does not count as a resolved plot/premise name
    final withoutPlusCode = trimmed.replaceAll(
      RegExp(r'\b[A-Za-z0-9]{4,8}\+[A-Za-z0-9]{2,5}\b'),
      '',
    );

    // Filter out bare city names, provinces, and generic administrative titles
    final broadCities = [
      'jhang', 'central jhang', 'jhang sadar', 'jhang city', 'lahore',
      'faisalabad', 'karachi', 'islamabad', 'rawalpindi', 'multan',
      'peshawar', 'quetta', 'sialkot', 'gujranwala', 'sargodha', 'toba tek singh'
    ];
    final cleanLower = withoutPlusCode.toLowerCase().trim();
    if (broadCities.contains(cleanLower)) {
      return false;
    }

    final granularKeywords = RegExp(
      r'\b(plot|house|shop|flat|apt|apartment|suite|floor|unit|plaza|tower|center|centre|complex|arcade|heights|residency|villa|manzil|cottage|chambers|hospital|clinic|pharmacy|university|college|school|academy|institute|masjid|mosque|church|temple|market|bazaar|mall|mart|store|bank|hotel|restaurant|cafe|bakery|station|terminal|stop|park|stadium|club|gym|court|office|street|st|road|rd|avenue|ave|lane|ln|boulevard|blvd|chowk|bazar|gali|kucha|mohalla|mohallah|block|sector|phase|scheme|police|lines|cantonment|cantt|sadar|saddar|hall|markaz|branch|gate|pul|bridge|stand|adda|basti|kot|deh|chak|mouza|moza|deri|dhok|tehsil|headworks|patrolling|barracks)\b',
      caseSensitive: false,
    );
    if (granularKeywords.hasMatch(withoutPlusCode)) {
      return true;
    }

    // Check for explicit plot/street/house number tokens (e.g., "145-B", "42", "#12")
    if (RegExp(r'(?:^|[,\s#/-])\d+[A-Za-z]?(?:\b|$)').hasMatch(withoutPlusCode)) {
      return true;
    }

    // Filter out generic administrative segments like province and country to test true granularity
    final segments = withoutPlusCode
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final nonAdministrativeSegments = segments.where((s) {
      final lower = s.toLowerCase();
      if (lower == 'pakistan' || lower == 'pk') {
        return false;
      }
      if (lower == 'punjab' || lower == 'sindh' || lower == 'kpk' ||
          lower == 'khyber pakhtunkhwa' || lower == 'balochistan' ||
          lower == 'islamabad capital territory' || lower == 'gilgit-baltistan' ||
          lower == 'azad kashmir') {
        return false;
      }
      if (broadCities.contains(lower) || CoordinateParser.pakistanCities.containsKey(lower)) {
        return false;
      }
      if (lower.startsWith('central ') && broadCities.contains(lower.substring(8))) {
        return false;
      }
      return true;
    }).toList();

    // If there are at least 2 non-administrative segments (e.g., "Al-Fatah, Gulberg III"), it represents a specific premise/colony
    if (nonAdministrativeSegments.length >= 2) {
      return true;
    }

    return false;
  }

  /// Calculates geodesic distance in kilometers between two coordinates natively.
  Future<double> calculateDistance(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) async {
    final res = await _invokeWithFallback<double>(
      _mapChannel,
      _altMapChannel,
      'calculateDistance',
      {
        'lat1': lat1,
        'lon1': lon1,
        'lat2': lat2,
        'lon2': lon2,
      },
    );
    if (res != null) return res;

    // Fallback haversine formula in Dart
    const double earthRadiusKm = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180.0;
    final dLon = (lon2 - lon1) * math.pi / 180.0;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180.0) *
            math.cos(lat2 * math.pi / 180.0) *
            math.sin(dLon / 2) *
            math.sin(dLon / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusKm * c;
  }

  /// Decodes Google-encoded polyline string to a list of [LatLng].
  List<LatLng> decodePolyline(String encoded) {
    return PolylineService.decodePolyline(encoded);
  }

  /// Encodes a list of [LatLng] into a Google-encoded polyline string.
  String encodePolyline(List<LatLng> points) {
    return PolylineService.encodePolyline(points);
  }
}
