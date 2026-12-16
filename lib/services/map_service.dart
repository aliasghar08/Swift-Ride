import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'native/cloud_functions_client.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'native_map_service.dart';
import 'package:swiftride/services/location_service.dart';

import '../core/constants/app_constants.dart';
import '../core/utils/async_queues.dart';
import '../core/utils/distance_calculator.dart';
import '../core/utils/geohash_util.dart';
import '../core/utils/lru_memoizer.dart';
import 'coordinate_parser.dart';
import 'polyline_service.dart';

class CurbSnapSuggestion {
  final LatLng snappedLocation;
  final String roadOrGateName;
  final double walkDistanceMeters;

  const CurbSnapSuggestion({
    required this.snappedLocation,
    required this.roadOrGateName,
    required this.walkDistanceMeters,
  });
}

class ValidatedAddressResult {
  final String formattedAddress;
  final String granularity; // e.g. PREMISE, SUB_PREMISE
  final bool isComplete;
  final LatLng? coordinates;

  const ValidatedAddressResult({
    required this.formattedAddress,
    required this.granularity,
    this.isComplete = false,
    this.coordinates,
  });
}

class PlaceSuggestion {
  final String placeId;
  final String mainText;
  final String secondaryText;
  final LatLng? coordinates;

  const PlaceSuggestion({
    required this.placeId,
    required this.mainText,
    required this.secondaryText,
    this.coordinates,
  });
}

class TrafficInterval {
  final int startIndex;
  final int? endIndex;
  final String speed;

  const TrafficInterval({
    required this.startIndex,
    this.endIndex,
    required this.speed,
  });

  bool get isJam => speed == 'TRAFFIC_JAM';
  bool get isSlow => speed == 'SLOW';
  bool get isNormal => !isJam && !isSlow;

  static List<TrafficInterval> listFrom(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (entry) => TrafficInterval(
            startIndex: (entry['startIndex'] as num?)?.toInt() ?? 0,
            endIndex: (entry['endIndex'] as num?)?.toInt(),
            speed: (entry['speed'] as String?) ?? 'NORMAL',
          ),
        )
        .toList();
  }

  static final LruMemoizer<Object, List<({List<LatLng> points, TrafficInterval? interval})>>
      _segmentCache = LruMemoizer(maxEntries: 24);

  static List<({List<LatLng> points, TrafficInterval? interval})> segment(
    List<LatLng> points,
    List<TrafficInterval> intervals,
  ) {
    if (points.length < 2) return const [];
    if (intervals.isEmpty) {
      return [(points: points, interval: null)];
    }

    final trafficSignature = Object.hashAll(
      intervals.map((iv) => Object.hash(iv.startIndex, iv.endIndex, iv.speed)),
    );
    final memoKey = (
      points.length,
      points.first.latitude,
      points.first.longitude,
      points.last.latitude,
      points.last.longitude,
      intervals.length,
      trafficSignature,
    );

    return _segmentCache.getOrCompute(memoKey, () {
      final ordered = [...intervals]
        ..sort((a, b) => a.startIndex.compareTo(b.startIndex));
      final segments = <({List<LatLng> points, TrafficInterval? interval})>[];
      final lastIndex = points.length - 1;

      for (var i = 0; i < ordered.length; i++) {
        final interval = ordered[i];
        final start = interval.startIndex.clamp(0, lastIndex);
        final end = (interval.endIndex ?? lastIndex).clamp(0, lastIndex);
        if (end <= start) continue;

        segments.add((
          points: points.sublist(start, end + 1),
          interval: interval,
        ));
      }

      return segments.isEmpty ? [(points: points, interval: null)] : segments;
    });
  }
}

class RouteEconomics {
  final double fuelCost;
  final double maintenanceCost;
  final double tollCost;
  final double driverCost;
  final double riderFare;
  final double commission;
  final double driverProfit;
  final double profitPerMin;

  const RouteEconomics({
    required this.fuelCost,
    required this.maintenanceCost,
    required this.tollCost,
    required this.driverCost,
    required this.riderFare,
    required this.commission,
    required this.driverProfit,
    required this.profitPerMin,
  });

  factory RouteEconomics.fromJson(Map<dynamic, dynamic> json) {
    return RouteEconomics(
      fuelCost: (json['fuelCost'] as num?)?.toDouble() ?? 0.0,
      maintenanceCost: (json['maintenanceCost'] as num?)?.toDouble() ?? 0.0,
      tollCost: (json['tollCost'] as num?)?.toDouble() ?? 0.0,
      driverCost: (json['driverCost'] as num?)?.toDouble() ?? 0.0,
      riderFare: (json['riderFare'] as num?)?.toDouble() ?? 0.0,
      commission: (json['commission'] as num?)?.toDouble() ?? 0.0,
      driverProfit: (json['driverProfit'] as num?)?.toDouble() ?? 0.0,
      profitPerMin: (json['profitPerMin'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
    'fuelCost': fuelCost,
    'maintenanceCost': maintenanceCost,
    'tollCost': tollCost,
    'driverCost': driverCost,
    'riderFare': riderFare,
    'commission': commission,
    'driverProfit': driverProfit,
    'profitPerMin': profitPerMin,
  };
}

class RouteStep {
  final String maneuver; // TURN_LEFT, TURN_RIGHT, STRAIGHT, ...
  final String instruction; // Raw full instruction
  final String primaryInstruction; // Bold main action e.g. "Turn left onto Toba Tek Singh Road"
  final String? secondaryInstruction; // Landmark / sub-note e.g. "Pass by Graveyard (on the right in 500m)"
  final double distanceKm;
  final int distanceMeters;
  final String distanceText; // e.g. "1.5 km", "52 m"
  final double durationMin;
  final String durationText; // e.g. "4 min", "1 min"
  final String? roadName;
  final String? landmarkCue; // Extracted "Pass by..." / "Near..." cue
  final String? roundaboutExit; // e.g. "2nd Exit"
  final String? highwayCode; // e.g. "M-2", "N-5"
  final LatLng? startLocation;
  final LatLng? endLocation;
  final String? encodedPolyline;
  final bool isToll;

  const RouteStep({
    required this.maneuver,
    required this.instruction,
    required this.primaryInstruction,
    this.secondaryInstruction,
    required this.distanceKm,
    this.distanceMeters = 0,
    required this.distanceText,
    required this.durationMin,
    required this.durationText,
    this.roadName,
    this.landmarkCue,
    this.roundaboutExit,
    this.highwayCode,
    this.startLocation,
    this.endLocation,
    this.encodedPolyline,
    this.isToll = false,
  });

  /// Clean bold primary action for turn banners and step cards.
  String get primaryAction => primaryInstruction;

  /// Effective step distance in meters (falling back to distanceKm * 1000).
  double get effectiveDistanceMeters =>
      distanceMeters > 0 ? distanceMeters.toDouble() : distanceKm * 1000.0;

  /// Unified meter-first formatted distance (< 1,000 m in meters, >= 1,000 m in km).
  String get formattedDistance =>
      MapService.formatDistance(effectiveDistanceMeters);

  List<LatLng> get stepPoints {
    if (encodedPolyline != null && encodedPolyline!.isNotEmpty) {
      return PolylineService.decodePolyline(encodedPolyline!);
    }
    return const [];
  }

  static String? extractRoadName(String instruction) {
    final ontoMatch = RegExp(
      r'(?:onto|on|toward|towards|via)\s+([^,\n(]+)',
      caseSensitive: false,
    ).firstMatch(instruction);
    if (ontoMatch != null) {
      final candidate = ontoMatch.group(1)?.trim();
      if (candidate != null && candidate.isNotEmpty) {
        return candidate;
      }
    }
    return null;
  }

  static String? extractLandmarkCue(String rawInstruction, String? secondary) {
    final sources = [
      if (secondary != null && secondary.trim().isNotEmpty) secondary.trim(),
      rawInstruction,
    ];
    for (final src in sources) {
      final match = RegExp(
        r'((?:pass by|near|opposite|next to|adjacent to|beside)\s+[^\n·]+)',
        caseSensitive: false,
      ).firstMatch(src);
      if (match != null) {
        return match.group(1)?.trim();
      }
    }
    return null;
  }

  static String? extractRoundaboutExit(String maneuver, String rawInstruction) {
    final isRoundabout = maneuver.toUpperCase().contains('ROUNDABOUT') ||
        rawInstruction.toLowerCase().contains('roundabout') ||
        rawInstruction.toLowerCase().contains('traffic circle');
    if (!isRoundabout) return null;

    final ordinalMatch = RegExp(
      r'\b(\d+(?:st|nd|rd|th))\s+exit\b',
      caseSensitive: false,
    ).firstMatch(rawInstruction);
    if (ordinalMatch != null) {
      return '${ordinalMatch.group(1)} Exit';
    }

    final exitNumMatch = RegExp(
      r'\bexit\s+(\d+)\b',
      caseSensitive: false,
    ).firstMatch(rawInstruction);
    if (exitNumMatch != null) {
      final n = int.tryParse(exitNumMatch.group(1) ?? '');
      if (n != null) {
        return '${_ordinal(n)} Exit';
      }
    }
    return null;
  }

  static String _ordinal(int n) {
    if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
    return switch (n % 10) {
      1 => '${n}st',
      2 => '${n}nd',
      3 => '${n}rd',
      _ => '${n}th',
    };
  }

  static String? extractHighwayCode(String rawInstruction, String? roadName) {
    final combined = '${roadName ?? ''} $rawInstruction';
    final match = RegExp(
      r'\b([MNEmne])[- ]?(\d{1,3})\b',
    ).firstMatch(combined);
    if (match != null) {
      final prefix = match.group(1)!.toUpperCase();
      final numPart = match.group(2)!;
      return '$prefix-$numPart';
    }
    return null;
  }

  factory RouteStep.fromJson(Map<dynamic, dynamic> json) {
    final navInstruction = json['navigationInstruction'] is Map
        ? json['navigationInstruction'] as Map
        : null;
    final rawInstruction = (json['instruction'] as String?) ??
        (navInstruction?['instructions'] as String?) ??
        'Continue';

    final lines = rawInstruction
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    final primary = (json['primaryInstruction'] as String?) ??
        (lines.isNotEmpty ? lines.first : rawInstruction);
    final secondary = (json['secondaryInstruction'] as String?) ??
        (lines.length > 1 ? lines.sublist(1).join(' · ') : null);

    final maneuver = (json['maneuver'] as String?) ??
        (navInstruction?['maneuver'] as String?) ??
        'STRAIGHT';

    final rawMeters = (json['distanceMeters'] as num?)?.toInt();
    final distKm = (json['distanceKm'] as num?)?.toDouble() ??
        (rawMeters != null ? rawMeters / 1000.0 : 0.0);
    final distMeters = rawMeters ?? (distKm * 1000).round();

    final locValues =
        json['localizedValues'] is Map ? json['localizedValues'] as Map : null;
    // Always enforce meter-first formatting from distanceMeters when < 1,000 m
    // (never show Google's decimal km strings like "0.3 km" for short segments).
    final distText = distMeters > 0
        ? MapService.formatDistance(distMeters.toDouble())
        : ((json['distanceText'] as String?) ??
            (locValues?['distance'] is Map
                ? locValues!['distance']['text'] as String?
                : null) ??
            MapService.formatDistance(distKm * 1000.0));

    var durMin = (json['durationMin'] as num?)?.toDouble() ?? 0.0;
    if (durMin == 0.0 && json['staticDuration'] is String) {
      final sec = int.tryParse(
            (json['staticDuration'] as String).replaceAll('s', ''),
          ) ??
          0;
      durMin = (sec / 60.0).roundToDouble();
    }
    final durText = (json['durationText'] as String?) ??
        (locValues?['staticDuration'] is Map
            ? locValues!['staticDuration']['text'] as String?
            : null) ??
        (durMin >= 60
            ? '${durMin ~/ 60} hr ${(durMin % 60).round()} min'
            : '${durMin < 1 ? "< 1" : durMin.round()} min');

    LatLng? startLoc;
    if (json['startLocation'] is Map) {
      final s = json['startLocation'] as Map;
      final latLngMap = s['latLng'] is Map ? s['latLng'] as Map : s;
      final lat = (latLngMap['latitude'] as num?)?.toDouble();
      final lng = (latLngMap['longitude'] as num?)?.toDouble();
      if (lat != null && lng != null) startLoc = LatLng(lat, lng);
    }

    LatLng? endLoc;
    if (json['endLocation'] is Map) {
      final e = json['endLocation'] as Map;
      final latLngMap = e['latLng'] is Map ? e['latLng'] as Map : e;
      final lat = (latLngMap['latitude'] as num?)?.toDouble();
      final lng = (latLngMap['longitude'] as num?)?.toDouble();
      if (lat != null && lng != null) endLoc = LatLng(lat, lng);
    }

    final polyObj = json['polyline'] is Map ? json['polyline'] as Map : null;
    final encPoly = (json['encodedPolyline'] as String?) ??
        (polyObj?['encodedPolyline'] as String?);

    final roadName = (json['roadName'] as String?) ?? extractRoadName(primary);
    final landmarkCue = (json['landmarkCue'] as String?) ??
        extractLandmarkCue(rawInstruction, secondary);
    final roundaboutExit = (json['roundaboutExit'] as String?) ??
        extractRoundaboutExit(maneuver, rawInstruction);
    final highwayCode = (json['highwayCode'] as String?) ??
        extractHighwayCode(rawInstruction, roadName);
    final isToll = (json['isToll'] as bool?) ??
        rawInstruction.toLowerCase().contains('toll');

    return RouteStep(
      maneuver: maneuver,
      instruction: rawInstruction,
      primaryInstruction: primary,
      secondaryInstruction: secondary,
      distanceKm: distKm,
      distanceMeters: distMeters,
      distanceText: distText,
      durationMin: durMin,
      durationText: durText,
      roadName: roadName,
      landmarkCue: landmarkCue,
      roundaboutExit: roundaboutExit,
      highwayCode: highwayCode,
      startLocation: startLoc,
      endLocation: endLoc,
      encodedPolyline: encPoly,
      isToll: isToll,
    );
  }

  Map<String, dynamic> toJson() => {
    'maneuver': maneuver,
    'instruction': instruction,
    'primaryInstruction': primaryInstruction,
    'secondaryInstruction': secondaryInstruction,
    'distanceKm': distanceKm,
    'distanceMeters': distanceMeters,
    'distanceText': distanceText,
    'durationMin': durationMin,
    'durationText': durationText,
    'roadName': roadName,
    'landmarkCue': landmarkCue,
    'roundaboutExit': roundaboutExit,
    'highwayCode': highwayCode,
    'startLocation': startLocation != null
        ? {'latitude': startLocation!.latitude, 'longitude': startLocation!.longitude}
        : null,
    'endLocation': endLocation != null
        ? {'latitude': endLocation!.latitude, 'longitude': endLocation!.longitude}
        : null,
    'encodedPolyline': encodedPolyline,
    'isToll': isToll,
  };
}

class RouteLegSummary {
  final int legIndex;
  final double distanceKm;
  final double durationMin;
  final double staticDurationMin;
  final String trafficLevel;
  final String? startAddress;
  final String? endAddress;
  final List<RouteStep> steps;

  const RouteLegSummary({
    required this.legIndex,
    required this.distanceKm,
    required this.durationMin,
    this.staticDurationMin = 0.0,
    this.trafficLevel = 'NORMAL',
    this.startAddress,
    this.endAddress,
    this.steps = const [],
  });

  factory RouteLegSummary.fromJson(Map<dynamic, dynamic> json, {int fallbackIndex = 0}) {
    return RouteLegSummary(
      legIndex: (json['legIndex'] as num?)?.toInt() ?? fallbackIndex,
      distanceKm: (json['distanceKm'] as num?)?.toDouble() ?? 0.0,
      durationMin: (json['durationMin'] as num?)?.toDouble() ?? 0.0,
      staticDurationMin: (json['staticDurationMin'] as num?)?.toDouble() ?? 0.0,
      trafficLevel: (json['trafficLevel'] as String?) ?? 'NORMAL',
      startAddress: json['startAddress'] as String?,
      endAddress: json['endAddress'] as String?,
      steps: (json['steps'] as List?)
              ?.whereType<Map>()
              .map((s) => RouteStep.fromJson(s))
              .toList() ??
          const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'legIndex': legIndex,
        'distanceKm': distanceKm,
        'durationMin': durationMin,
        'staticDurationMin': staticDurationMin,
        'trafficLevel': trafficLevel,
        if (startAddress != null) 'startAddress': startAddress,
        if (endAddress != null) 'endAddress': endAddress,
      };
}

class RouteOption {
  final String id;
  final List<LatLng> polylinePoints;
  final double distanceKm;
  final double durationMin;
  final double staticDurationMin;
  final String summary;
  final List<String> labels;
  final String trafficLevel;
  final List<TrafficInterval> trafficIntervals;
  final List<RouteStep> steps;
  final List<RouteLegSummary> legs;
  final RouteEconomics economics;
  final bool isEstimated;

  const RouteOption({
    required this.id,
    required this.polylinePoints,
    required this.distanceKm,
    required this.durationMin,
    required this.staticDurationMin,
    required this.summary,
    required this.labels,
    required this.trafficLevel,
    required this.trafficIntervals,
    this.steps = const [],
    this.legs = const [],
    required this.economics,
    this.isEstimated = false,
  });

  /// Unified meter-first formatted total route distance.
  String get formattedDistance => MapService.formatDistance(distanceKm * 1000.0);

  /// Alias for [formattedDistance].
  String get distanceText => formattedDistance;

  factory RouteOption.fromJson(
    Map<dynamic, dynamic> json,
    List<LatLng> points,
  ) {
    return RouteOption(
      id: (json['id'] as String?) ?? '',
      polylinePoints: points,
      distanceKm: (json['distanceKm'] as num?)?.toDouble() ?? 0.0,
      durationMin: (json['durationMin'] as num?)?.toDouble() ?? 0.0,
      staticDurationMin:
          (json['staticDurationMin'] as num?)?.toDouble() ?? 0.0,
      summary: (json['summary'] as String?) ?? '',
      labels: (json['labels'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      trafficLevel: (json['trafficLevel'] as String?) ?? 'NORMAL',
      trafficIntervals: TrafficInterval.listFrom(json['trafficIntervals']),
      steps: (json['steps'] as List?)
              ?.whereType<Map>()
              .map((s) => RouteStep.fromJson(s))
              .toList() ??
          const [],
      legs: (json['legs'] as List?)
              ?.whereType<Map>()
              .toList()
              .asMap()
              .entries
              .map((e) => RouteLegSummary.fromJson(e.value, fallbackIndex: e.key))
              .toList() ??
          const [],
      economics: json['economics'] is Map
          ? RouteEconomics.fromJson(json['economics'] as Map)
          : const RouteEconomics(
              fuelCost: 0,
              maintenanceCost: 0,
              tollCost: 0,
              driverCost: 0,
              riderFare: 0,
              commission: 0,
              driverProfit: 0,
              profitPerMin: 0,
            ),
    );
  }
}

class RoutePlan {
  final List<RouteOption> routes;
  final int defaultIndex;

  const RoutePlan({
    required this.routes,
    this.defaultIndex = 0,
  });
}

class RouteDetails {
  final List<LatLng> polylinePoints;
  final double distanceKm;
  final double durationMin;
  final String trafficLevel;
  final List<TrafficInterval> trafficIntervals;
  final bool isEstimated;

  const RouteDetails({
    required this.polylinePoints,
    required this.distanceKm,
    required this.durationMin,
    this.trafficLevel = 'NORMAL',
    this.trafficIntervals = const [],
    this.isEstimated = false,
  });
}

/// Encapsulates a search query tailored with proximity, city-lock, and area-lock scoping.
class ScopedSearchQuery {
  final String rawQuery;
  final String scopedQuery;
  final double radiusMeters;
  final bool isCityLocked;
  final bool isAreaLocked;
  final bool isHouseOrPlotQuery;
  final String? targetCity;
  final String? targetArea;

  const ScopedSearchQuery({
    required this.rawQuery,
    required this.scopedQuery,
    required this.radiusMeters,
    this.isCityLocked = false,
    this.isAreaLocked = false,
    this.isHouseOrPlotQuery = false,
    this.targetCity,
    this.targetArea,
  });

  @override
  String toString() =>
      'ScopedSearchQuery(raw: "$rawQuery", scoped: "$scopedQuery", radius: ${radiusMeters}m, cityLocked: $isCityLocked, areaLocked: $isAreaLocked, housePlot: $isHouseOrPlotQuery)';
}

class MapService {
  static final MapService _instance = MapService._internal();
  factory MapService() => _instance;
  static MapService get instance => _instance;
  MapService._internal();

  final ConflatedTaskSlot<(double, double), String> _panGeocodeSlot =
      ConflatedTaskSlot<(double, double), String>();

  /// Unified meter-first distance formatter:
  /// - `< 100 m`: rounded to nearest 5 m with a minimum of 10 m (`"45 m"`).
  /// - `100 <= m < 1000`: rounded to nearest 10 m (`"320 m"`, `"990 m"`).
  /// - `>= 1000 m`: kilometers with 1 decimal, stripping trailing `.0` (`"1 km"`, `"1.4 km"`).
  static String formatDistance(double meters) {
    if (meters.isNaN || meters.isInfinite || meters <= 0) {
      return '10 m';
    }
    if (meters < 100.0) {
      final rounded = math.max(10, (meters / 5.0).round() * 5);
      return '$rounded m';
    }
    if (meters < 1000.0) {
      final rounded = math.min(990, (meters / 10.0).round() * 10);
      return '$rounded m';
    }
    final km = meters / 1000.0;
    final fixed = km.toStringAsFixed(1);
    if (fixed.endsWith('.0')) {
      return '${fixed.substring(0, fixed.length - 2)} km';
    }
    return '$fixed km';
  }

  /// Spoken distance helper for TTS announcements (uses meters under 1 km).
  static String formatSpokenDistance(double meters) {
    if (meters.isNaN || meters.isInfinite || meters <= 0) {
      return '10 meters';
    }
    if (meters < 100.0) {
      final rounded = math.max(10, (meters / 5.0).round() * 5);
      return '$rounded meters';
    }
    if (meters < 1000.0) {
      final rounded = math.min(990, (meters / 10.0).round() * 10);
      return '$rounded meters';
    }
    final km = meters / 1000.0;
    final fixed = km.toStringAsFixed(1);
    if (fixed.endsWith('.0')) {
      final intPart = fixed.substring(0, fixed.length - 2);
      return intPart == '1' ? '1 kilometer' : '$intPart kilometers';
    }
    return '$fixed kilometers';
  }

  /// Centralized Google Maps API key for direct Google Places & Geocoding REST calls.
  /// On iOS & Android, uses the working key with Places API (New) enabled.
  static String get googleMapsApiKey => 'AIzaSyAph82ESQ7BZkhIoaGm5BFv5wMfP1qOwqE';

  /// In-memory cache for reverse-geocoded addresses keyed by lat/lng rounded to 4 decimals (~11m).
  static final Map<String, String> _reverseGeocodeCache = <String, String>{};

  /// Enforces geographic ground-truth consistency. If [candidateCity] is > 45km
  /// away from [lat, lng], it is quarantined and replaced with the authoritative nearest city.
  static String enforceAuthoritativeCity(double lat, double lng, String? candidateCity) {
    final nearest = CoordinateParser.findNearestCity(lat, lng);
    if (candidateCity == null || candidateCity.trim().isEmpty) {
      return nearest.city;
    }
    final cleanCandidate = candidateCity.trim().toLowerCase();
    final cityCoords = CoordinateParser.pakistanCities[cleanCandidate];
    if (cityCoords != null) {
      final dLat = (lat - cityCoords.lat) * 111.0;
      final dLng = (lng - cityCoords.lng) * 96.0;
      final distKm = math.sqrt(dLat * dLat + dLng * dLng);
      if (distKm > 45.0) {
        debugPrint(
          '[MapService][GeoGuard] Quarantined dirty city "$candidateCity" '
          '(${distKm.toStringAsFixed(1)}km away) -> enforced authoritative "${nearest.city}"',
        );
        return nearest.city;
      }
    }
    return candidateCity.trim();
  }

  /// Sanitizes any resolved address string with GeoGuard to ensure no distant quarantined
  /// city name (>45km away) or foreign postal code leaks through free-text fields.
  static String sanitizeAddressWithGeoGuard(double lat, double lng, String address) {
    final nearest = CoordinateParser.findNearestCity(lat, lng);
    String sanitized = address;
    for (final entry in CoordinateParser.pakistanCities.entries) {
      if (entry.key == nearest.city.toLowerCase()) continue;
      final dLat = (lat - entry.value.lat) * 111.0;
      final dLng = (lng - entry.value.lng) * 96.0;
      final distKm = math.sqrt(dLat * dLat + dLng * dLng);
      if (distKm > 45.0) {
        final regex = RegExp('\\b${RegExp.escape(entry.key)}\\b', caseSensitive: false);
        if (regex.hasMatch(sanitized)) {
          debugPrint(
            '[MapService][GeoGuard] Sanitized distant city "${entry.key}" '
            '(${distKm.toStringAsFixed(1)}km away) -> replaced with "${nearest.city}"',
          );
          sanitized = sanitized.replaceAll(regex, nearest.city);
        }
      }
    }
    sanitized = cleanSublocalityRepetitions(sanitized);

    return sanitized
        .replaceAll(RegExp(r'\bNaya Shehar\b', caseSensitive: false), nearest.city)
        .replaceAll(RegExp(r'^\s*\d{5},?\s*'), '')
        .replaceAll(RegExp(r',\s*\d{5}\b'), '')
        .replaceAll(RegExp(r'\b\d{5}\b'), '')
        .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
        .replaceAll(RegExp(r',\s*Block,\s*', caseSensitive: false), ', ')
        .replaceAll(RegExp(r'\bBlock,\s*', caseSensitive: false), '')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && e.toLowerCase() != 'block')
        .join(', ')
        .trim();
  }

  static String toTitleCase(String text) {
    if (text.isEmpty) return text;
    return text.split(' ').map((word) {
      if (word.isEmpty) return word;
      if (word.toUpperCase() == word && word.length <= 4) return word;
      if (word.contains('-')) {
        return word.split('-').map((part) => toTitleCase(part)).join('-');
      }
      return '${word[0].toUpperCase()}${word.substring(1).toLowerCase()}';
    }).join(' ');
  }

  static String cleanSublocalityRepetitions(String raw) {
    if (raw.isEmpty) return raw;
    String cleaned = raw;
    // Strip leading Plus Code if followed by address text
    cleaned = cleaned.replaceFirst(
      RegExp(r'^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,4},?\s*', caseSensitive: false),
      '',
    );
    // Collapse Satellite Town Block <X> Satellite Town
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'Satellite Town\s+Block\s+([A-Za-z0-9]+)\s+Satellite Town', caseSensitive: false),
      (m) => 'Satellite Town Block ${m[1]}',
    );
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'Satellite\s+Block\s+([A-Za-z0-9]+)\s+Town', caseSensitive: false),
      (m) => 'Satellite Town Block ${m[1]}',
    );
    // Inverted or repeated block patterns like "W Block Block W" -> "Block W"
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'\b([A-Za-z0-9]+)\s+Block\s+Block\s+\1\b', caseSensitive: false),
      (m) => 'Block ${m[1]}',
    );
    // Repeated block e.g. "Block W Block W" -> "Block W"
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'\bBlock\s+([A-Za-z0-9]+)\s+Block\s+\1\b', caseSensitive: false),
      (m) => 'Block ${m[1]}',
    );
    // Collapse generic [Area] Block <X> [Area]
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'\b(?!Block\b)([A-Za-z\s]+?)\s+Block\s+(?!Block\b)([A-Za-z0-9]{1,3})\s+\1\b', caseSensitive: false),
      (m) => '${m[1]} Block ${m[2]}',
    );
    return cleaned.trim();
  }

  /// Pure presentation-layer formatter that arranges any resolved address into strict
  /// 5-slot international hierarchical order right before display:
  /// `[Plot/House], [Street], [<Id> Block], [Area], [City]`.
  /// Does not alter upstream search detection, GeoGuard, or `LocationProvider.currentArea`.
  static String formatAddressForDisplay(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('Location (') ||
        trimmed.startsWith('Pinned Spot') ||
        trimmed == 'Pinned Location' ||
        trimmed == 'Current Location' ||
        trimmed.startsWith('Coordinates:')) {
      return trimmed;
    }

    var cleaned = cleanSublocalityRepetitions(trimmed)
        .replaceAll(RegExp(r'\b\d{5}\b'), '')
        .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
        .replaceAll(RegExp(r'^\s*Pakistan\s*,?', caseSensitive: false), '')
        .trim();

    final rawParts = cleaned
        .split(',')
        .map((e) => e.trim())
        .where((e) =>
            e.isNotEmpty &&
            e.toLowerCase() != 'unnamed road' &&
            e.toLowerCase() != 'block' &&
            e.toLowerCase() != 'pakistan')
        .toList();

    if (rawParts.isEmpty) return trimmed;

    String slot1Plot = '';
    String slot2Street = '';
    String slot3Block = '';
    final List<String> areaParts = [];
    String slot5City = '';
    bool hasNearPrefix = false;

    final plusCodeRx = RegExp(r'^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,4}$', caseSensitive: false);
    final explicitPlotRx = RegExp(r'^(Plot|House|H\.?\s*No\.?|Flat|Shop|Unit|Apt|Apartment|Suite)\s+(.+)$', caseSensitive: false);
    final barePlotRx = RegExp(r'^(?!\d{5}$)\d{1,4}(?:[-/][A-Za-z0-9]{1,3}|[A-Za-z]|\s+[A-Za-z])?$');
    final streetRx = RegExp(r'\b(road|rd|street|st|gali|lane|ln|avenue|ave|belt|boulevard|blvd|chowk|bazar|bazaar|kucha|path|way|drive|dr|highway|expressway)\b|^(?:street|st|gali|lane)\s+\d+', caseSensitive: false);
    final mergedAreaBlockEndRx = RegExp(r'^(.*?)\s+(?:Block[-\s]+([A-Za-z0-9]{1,3})|([A-Za-z0-9]{1,3})[-\s]+Block)$', caseSensitive: false);
    final mergedBlockAreaStartRx = RegExp(r'^(?:Block[-\s]+([A-Za-z0-9]{1,3})|([A-Za-z0-9]{1,3})[-\s]+Block)\s+(.+)$', caseSensitive: false);
    final standaloneBlockRx = RegExp(r'^(?:Block[-\s]+([A-Za-z0-9]{1,3})|([A-Za-z0-9]{1,3})[-\s]+Block)$', caseSensitive: false);
    final phaseSectorRx = RegExp(r'^(?:Phase|Sector)\s+[A-Za-z0-9-]+$', caseSensitive: false);
    final knownMacroAreas = {'satellite town', 'civil lines', 'police lines', 'jhang sadar', 'jhang city', 'model town', 'gulberg', 'johar town', 'dha', 'bahria town'};

    String formatBlockId(String id) {
      final up = id.trim().toUpperCase();
      return '$up Block';
    }

    for (int i = 0; i < rawParts.length; i++) {
      var part = rawParts[i];

      if (i == 0 && RegExp(r'^Near\s+', caseSensitive: false).hasMatch(part)) {
        hasNearPrefix = true;
        part = part.replaceFirst(RegExp(r'^Near\s+', caseSensitive: false), '').trim();
      }

      // Check city at end or known Pakistani city
      final lower = part.toLowerCase();
      if (i == rawParts.length - 1 && CoordinateParser.pakistanCities.containsKey(lower)) {
        slot5City = toTitleCase(part);
        continue;
      }

      // Check standalone block
      final sbMatch = standaloneBlockRx.firstMatch(part);
      if (sbMatch != null) {
        final id = sbMatch.group(1) ?? sbMatch.group(2) ?? '';
        if (id.isNotEmpty && slot3Block.isEmpty) {
          slot3Block = formatBlockId(id);
        }
        continue;
      }

      // Check Phase / Sector
      if (phaseSectorRx.hasMatch(part) && slot3Block.isEmpty) {
        slot3Block = toTitleCase(part);
        continue;
      }

      // Check merged "[Area] Block [X]" or "[Area] [X] Block"
      final mbEnd = mergedAreaBlockEndRx.firstMatch(part);
      if (mbEnd != null) {
        final areaPart = (mbEnd.group(1) ?? '').trim();
        final id = mbEnd.group(2) ?? mbEnd.group(3) ?? '';
        if (id.isNotEmpty && slot3Block.isEmpty) {
          slot3Block = formatBlockId(id);
        }
        if (areaPart.isNotEmpty &&
            areaPart.toLowerCase() != slot5City.toLowerCase() &&
            !areaParts.any((a) => a.toLowerCase() == areaPart.toLowerCase())) {
          areaParts.add(toTitleCase(areaPart));
        }
        continue;
      }

      // Check merged "Block [X] [Area]" or "[X] Block [Area]"
      final mbStart = mergedBlockAreaStartRx.firstMatch(part);
      if (mbStart != null) {
        final id = mbStart.group(1) ?? mbStart.group(2) ?? '';
        final areaPart = (mbStart.group(3) ?? '').trim();
        if (id.isNotEmpty && slot3Block.isEmpty) {
          slot3Block = formatBlockId(id);
        }
        if (areaPart.isNotEmpty &&
            areaPart.toLowerCase() != slot5City.toLowerCase() &&
            !areaParts.any((a) => a.toLowerCase() == areaPart.toLowerCase())) {
          areaParts.add(toTitleCase(areaPart));
        }
        continue;
      }

      // Check Slot 1: Explicit Plot/House/Flat/Shop/Unit or bare plot number or Plus Code
      final expMatch = explicitPlotRx.firstMatch(part);
      if (expMatch != null && slot1Plot.isEmpty) {
        var prefix = expMatch.group(1)!.toLowerCase();
        if (prefix.startsWith('h')) {
          prefix = 'House';
        } else if (prefix.startsWith('plot')) {
          prefix = 'Plot';
        } else {
          prefix = toTitleCase(prefix);
        }
        slot1Plot = '$prefix ${expMatch.group(2)!.trim()}';
        continue;
      }
      if (i == 0 && barePlotRx.hasMatch(part) && slot1Plot.isEmpty) {
        slot1Plot = 'Plot $part';
        continue;
      }
      if (plusCodeRx.hasMatch(part) && slot1Plot.isEmpty) {
        slot1Plot = part.toUpperCase();
        continue;
      }

      // Check Slot 2: Street
      if (streetRx.hasMatch(part) && slot2Street.isEmpty) {
        slot2Street = toTitleCase(part);
        continue;
      }

      // Remaining: if first slot is empty, >=3 parts, and not a known macro area, treat as POI/premise
      if (slot1Plot.isEmpty &&
          i == 0 &&
          rawParts.length >= 3 &&
          !knownMacroAreas.contains(lower)) {
        slot1Plot = toTitleCase(part);
        continue;
      }

      // Otherwise treat as Area / Neighborhood (Slot 4)
      final titled = toTitleCase(part);
      if (!areaParts.any((a) => a.toLowerCase() == titled.toLowerCase()) &&
          titled.toLowerCase() != slot5City.toLowerCase()) {
        areaParts.add(titled);
      }
    }

    // Deduplicate single trailing block letter in Slot 1 when Slot 3 has the same block letter
    if (slot1Plot.isNotEmpty && slot3Block.isNotEmpty) {
      final blockIdMatch = RegExp(r'^([A-Za-z])\s+Block$', caseSensitive: false).firstMatch(slot3Block);
      if (blockIdMatch != null) {
        final blockLetter = blockIdMatch.group(1)!.toUpperCase();
        final dupLetterMatch = RegExp(r'^((?:Plot|House|Flat|Shop|Unit)\s+\d{1,4})\s+([A-Za-z])$', caseSensitive: false).firstMatch(slot1Plot);
        if (dupLetterMatch != null && dupLetterMatch.group(2)!.toUpperCase() == blockLetter) {
          slot1Plot = dupLetterMatch.group(1)!;
        }
      }
    }

    if (hasNearPrefix && slot1Plot.isNotEmpty) {
      slot1Plot = 'Near $slot1Plot';
    }

    final slot4Area = areaParts.join(', ');
    final ordered = <String>[
      if (slot1Plot.isNotEmpty) slot1Plot,
      if (slot2Street.isNotEmpty) slot2Street,
      if (slot3Block.isNotEmpty) slot3Block,
      if (slot4Area.isNotEmpty) slot4Area,
      if (slot5City.isNotEmpty) slot5City,
    ];

    if (ordered.isEmpty) return trimmed;
    return ordered.join(', ');
  }

  /// Safely stores an address in cache only if it is not a bare single-word city or placeholder.
  static void _cacheIfGranular(String cacheKey, String address) {
    final trimmed = address.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('Location (') ||
        trimmed.startsWith('Pinned Spot') ||
        trimmed.startsWith('Coordinates:')) {
      return;
    }
    // Never cache single-word broad cities (like "Jhang") so subsequent retries can resolve street/plot detail
    final isSingleWordCity = !trimmed.contains(',') &&
        CoordinateParser.pakistanCities.containsKey(trimmed.toLowerCase());
    if (isSingleWordCity) {
      return;
    }
    _reverseGeocodeCache[cacheKey] = trimmed;
  }



  Future<LatLng?> getCurrentPosition() async {
    try {
      final loc = await LocationService().fetchCurrentPosition();
      if (loc != null) {
        return LatLng(loc.latitude, loc.longitude);
      }
    } catch (e) {
      debugPrint('MapService.getCurrentPosition error: $e');
    }
    return null;
  }

  String _buildPrecisePropertyAddress(List<dynamic> results) {
    if (results.isEmpty) return '';

    // Prioritize ROOFTOP and granular premises over broad locality/city entries
    Map<dynamic, dynamic>? best;
    for (final r in results) {
      if (r is Map) {
        final geom = r['geometry'] is Map ? r['geometry'] as Map : null;
        final locType = geom?['location_type'] as String?;
        final types = (r['types'] as List?)?.map((t) => t.toString()).toList() ?? [];
        if (locType == 'ROOFTOP' &&
            types.any((t) => ['street_address', 'premise', 'subpremise'].contains(t))) {
          best = r;
          break;
        }
      }
    }

    best ??= results.firstWhere(
      (r) =>
          r is Map &&
          ((r['types'] as List?)?.any(
                (t) => ['premise', 'subpremise', 'street_address'].contains(t.toString()),
              ) ??
              false),
      orElse: () => null,
    ) as Map<dynamic, dynamic>?;

    best ??= results.firstWhere(
      (r) =>
          r is Map &&
          ((r['types'] as List?)?.any(
                (t) => ['establishment', 'point_of_interest'].contains(t.toString()),
              ) ??
              false),
      orElse: () => null,
    ) as Map<dynamic, dynamic>?;

    best ??= results.first is Map ? results.first as Map : null;
    if (best == null) return '';

    // Helper that searches `best` first, then falls back across all results so
    // street_number / premise / route are never missed when split across results.
    String getComp(String type) {
      final bestComps = (best!['address_components'] as List?)?.whereType<Map>().toList() ?? [];
      for (final c in bestComps) {
        final types = (c['types'] as List?)?.map((t) => t.toString()).toList() ?? [];
        if (types.contains(type)) {
          final val = ((c['long_name'] as String?) ?? (c['short_name'] as String?) ?? '').trim();
          if (val.isNotEmpty) return val;
        }
      }
      for (final r in results) {
        if (r is Map) {
          final comps = (r['address_components'] as List?)?.whereType<Map>().toList() ?? [];
          for (final c in comps) {
            final types = (c['types'] as List?)?.map((t) => t.toString()).toList() ?? [];
            if (types.contains(type)) {
              final val = ((c['long_name'] as String?) ?? (c['short_name'] as String?) ?? '').trim();
              if (val.isNotEmpty) return val;
            }
          }
        }
      }
      return '';
    }

    final streetNumber = getComp('street_number');
    final subpremise = getComp('subpremise');
    final premise = getComp('premise');
    final poi = getComp('point_of_interest').isNotEmpty
        ? getComp('point_of_interest')
        : (getComp('establishment').isNotEmpty ? getComp('establishment') : getComp('landmark'));
    final route = getComp('route');
    final subloc2 = getComp('sublocality_level_2');
    final subloc1 = getComp('sublocality_level_1').isNotEmpty
        ? getComp('sublocality_level_1')
        : (getComp('sublocality').isNotEmpty ? getComp('sublocality') : getComp('neighborhood'));
    var locality = getComp('locality').isNotEmpty
        ? getComp('locality')
        : getComp('administrative_area_level_2');

    final geom = best['geometry'] as Map?;
    final locMap = geom?['location'] as Map?;
    final pLat = (locMap?['lat'] as num?)?.toDouble();
    final pLng = (locMap?['lng'] as num?)?.toDouble();
    if (pLat != null && pLng != null) {
      locality = enforceAuthoritativeCity(pLat, pLng, locality);
    }

    final rawFormatted = ((best['formatted_address'] as String?) ?? '')
        .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
        .replaceAll(RegExp(r'^[A-Za-z0-9]{4,8}\+[A-Za-z0-9]{2,5},?\s*'), '')
        .trim();

    final parts = <String>[];
    void addPart(String candidate, {bool isLocality = false}) {
      final clean = candidate.trim();
      if (clean.isEmpty) return;
      if (RegExp(r'^[A-Za-z0-9]{4,8}\+[A-Za-z0-9]{2,5}$').hasMatch(clean)) return;
      final lower = clean.toLowerCase();
      if (isLocality) {
        if (parts.isNotEmpty && parts.last.toLowerCase() == lower) return;
        parts.add(clean);
        return;
      }
      if (parts.any((existing) =>
          existing.toLowerCase() == lower || existing.toLowerCase().contains(lower))) {
        return;
      }
      for (int i = 0; i < parts.length; i++) {
        if (lower.contains(parts[i].toLowerCase())) {
          parts[i] = clean;
          return;
        }
      }
      parts.add(clean);
    }

    if (streetNumber.isNotEmpty) {
      final cleanNumber = streetNumber.trim();
      final isPureNum = RegExp(
        r'^(?!\d{5}$)\d{1,4}(?:[-/][A-Za-z0-9]{1,3}|[A-Za-z]|\s+[A-Za-z])?$',
      ).hasMatch(cleanNumber);
      final hasPrefix = RegExp(
        r'^(plot|house|shop|flat|suite|unit|street|st|block|sector)\b',
        caseSensitive: false,
      ).hasMatch(cleanNumber);
      addPart(isPureNum && !hasPrefix ? 'Plot $cleanNumber' : cleanNumber);
    }
    if (subpremise.isNotEmpty) {
      final cleanSubpremise = subpremise.trim();
      final isPureNum = RegExp(r'^\d+\s*[A-Za-z]?$').hasMatch(cleanSubpremise);
      addPart(isPureNum ? 'Unit $cleanSubpremise' : cleanSubpremise);
    }
    if (premise.isNotEmpty) addPart(premise);
    if (poi.isNotEmpty && poi.toLowerCase() != locality.toLowerCase()) addPart(poi);
    if (route.isNotEmpty && route.toLowerCase() != 'block') {
      var cleanRoute = route;
      if (streetNumber.isNotEmpty || premise.isNotEmpty) {
        cleanRoute = cleanRoute.replaceFirst(RegExp(r'^\d+[A-Za-z]?(?:[/-]\d+[A-Za-z]?)?[\s,-]+'), '').trim();
      }
      if (cleanRoute.isNotEmpty) addPart(toTitleCase(cleanRoute));
    }

    if (subloc2.isNotEmpty && !subloc1.toLowerCase().contains(subloc2.toLowerCase())) {
      addPart(toTitleCase(cleanSublocalityRepetitions(subloc2)));
    } else if (subloc2.isEmpty) {
      final blockMatch = RegExp(r'\b(?:Block\s+[A-Za-z0-9]+|[A-Za-z0-9]+-Block|Phase\s+[0-9]+)\b', caseSensitive: false).firstMatch(rawFormatted);
      if (blockMatch != null) {
        final bToken = blockMatch.group(0)!;
        if (!subloc1.toLowerCase().contains(bToken.toLowerCase())) {
          addPart(toTitleCase(bToken));
        }
      }
    }
    if (subloc1.isNotEmpty) {
      addPart(toTitleCase(cleanSublocalityRepetitions(subloc1)));
    }
    if (locality.isNotEmpty) addPart(toTitleCase(locality), isLocality: true);

    if (parts.isNotEmpty &&
        (streetNumber.isNotEmpty ||
            subpremise.isNotEmpty ||
            premise.isNotEmpty ||
            poi.isNotEmpty ||
            route.isNotEmpty)) {
      return parts.join(', ');
    }

    if (rawFormatted.isNotEmpty && rawFormatted.toLowerCase() != locality.toLowerCase()) {
      return rawFormatted;
    }

    return parts.isNotEmpty
        ? parts.join(', ')
        : (rawFormatted.isNotEmpty ? rawFormatted : (best['formatted_address'] as String? ?? ''));
  }

  String _buildPreciseAddressFromPlacesPlace(
    Map<dynamic, dynamic> place, {
    double? userLat,
    double? userLng,
  }) {
    final rawFormatted = ((place['formattedAddress'] as String?) ?? '')
        .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
        .replaceAll(RegExp(r'^[A-Za-z0-9]{4,8}\+[A-Za-z0-9]{2,5},?\s*'), '')
        .replaceAll(RegExp(r',\s*\d{5}\b'), '')
        .trim();
    final rawDisplayName = place['displayName'] is Map
        ? ((place['displayName']['text'] as String?) ?? '')
        : (place['displayName'] is String ? place['displayName'] as String : '');
    final displayName = rawDisplayName
        .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
        .replaceAll(RegExp(r',\s*Punjab\s*Pakistan$', caseSensitive: false), '')
        .trim();

    final comps = (place['addressComponents'] as List?)?.whereType<Map>().toList() ?? [];
    String getComp(String type) {
      for (final c in comps) {
        final types = (c['types'] as List?)?.map((t) => t.toString()).toList() ?? [];
        if (types.contains(type)) {
          return ((c['longText'] as String?) ?? (c['shortText'] as String?) ?? '').trim();
        }
      }
      return '';
    }

    var streetNumber = getComp('street_number');
    if (RegExp(r'^\d{5}$').hasMatch(streetNumber)) {
      streetNumber = '';
    }
    final subpremise = getComp('subpremise');
    final premise = getComp('premise');
    final landmark = getComp('landmark');
    final poi = getComp('point_of_interest').isNotEmpty
        ? getComp('point_of_interest')
        : getComp('establishment');
    final route = getComp('route');
    final subloc2 = getComp('sublocality_level_2');
    final subloc1 = getComp('sublocality_level_1').isNotEmpty
        ? getComp('sublocality_level_1')
        : (getComp('sublocality').isNotEmpty ? getComp('sublocality') : getComp('neighborhood'));
    var locality = getComp('locality').isNotEmpty
        ? getComp('locality')
        : getComp('administrative_area_level_2');

    // Apply GeoGuard check if coordinates are available
    if (userLat != null && userLng != null) {
      locality = enforceAuthoritativeCity(userLat, userLng, locality);
    } else {
      final locMap = place['location'] as Map?;
      final pLat = (locMap?['latitude'] as num?)?.toDouble() ?? (locMap?['lat'] as num?)?.toDouble();
      final pLng = (locMap?['longitude'] as num?)?.toDouble() ?? (locMap?['lng'] as num?)?.toDouble();
      if (pLat != null && pLng != null) {
        locality = enforceAuthoritativeCity(pLat, pLng, locality);
      }
    }

    // Filter out generic plus code from displayName
    final isNamePlusCode =
        RegExp(r'^[A-Za-z0-9]{4,8}\+[A-Za-z0-9]{2,5}$').hasMatch(displayName.trim());
    final effectiveName = (!isNamePlusCode &&
            displayName.trim().isNotEmpty &&
            displayName.trim().toLowerCase() != locality.toLowerCase() &&
            displayName.trim().toLowerCase() != subloc1.toLowerCase() &&
            (poi.isEmpty || !displayName.toLowerCase().contains(poi.toLowerCase())))
        ? displayName.trim()
        : '';

    final parts = <String>[];
    void addPart(String candidate, {bool isLocality = false}) {
      final clean = candidate.trim();
      if (clean.isEmpty) return;
      if (RegExp(r'^[A-Za-z0-9]{4,8}\+[A-Za-z0-9]{2,5}$').hasMatch(clean)) return;
      final lower = clean.toLowerCase();

      if (isLocality) {
        if (parts.isNotEmpty && parts.last.toLowerCase() == lower) return;
        parts.add(clean);
        return;
      }

      if (parts.any((existing) =>
          existing.toLowerCase() == lower || existing.toLowerCase().contains(lower))) {
        return;
      }
      for (int i = 0; i < parts.length; i++) {
        if (lower.contains(parts[i].toLowerCase())) {
          parts[i] = clean;
          return;
        }
      }
      parts.add(clean);
    }

    if (streetNumber.isNotEmpty) {
      final isPureNum = RegExp(r'^\d+[A-Za-z]?(-[A-Za-z0-9]+)?$').hasMatch(streetNumber);
      final hasPrefix = RegExp(
        r'^(plot|house|shop|flat|suite|unit|street|st|block|sector)\b',
        caseSensitive: false,
      ).hasMatch(streetNumber);
      addPart(isPureNum && !hasPrefix ? 'Plot $streetNumber' : streetNumber);
    }
    if (subpremise.isNotEmpty) {
      final isPureNum = RegExp(r'^\d+[A-Za-z]?$').hasMatch(subpremise);
      addPart(isPureNum ? 'Unit $subpremise' : subpremise);
    }
    if (premise.isNotEmpty) addPart(premise);
    if (poi.isNotEmpty) addPart(poi);
    if (effectiveName.isNotEmpty) addPart(effectiveName);
    if (landmark.isNotEmpty) addPart(landmark);
    String neighborhood = subloc1;
    if (subloc2.isNotEmpty) {
      if (neighborhood.isEmpty) {
        neighborhood = subloc2;
      } else if (!neighborhood.toLowerCase().contains(subloc2.toLowerCase())) {
        neighborhood = '$neighborhood $subloc2';
      }
    }

    if (route.isNotEmpty && route.toLowerCase() != 'block') {
      var cleanRoute = route;
      if (streetNumber.isNotEmpty || premise.isNotEmpty) {
        cleanRoute = cleanRoute.replaceFirst(RegExp(r'^\d+[A-Za-z]?(?:[/-]\d+[A-Za-z]?)?[\s,-]+'), '').trim();
      }
      if (cleanRoute.isNotEmpty) addPart(toTitleCase(cleanRoute));
    }
    if (neighborhood.isNotEmpty) addPart(toTitleCase(cleanSublocalityRepetitions(neighborhood)));
    if (locality.isNotEmpty) addPart(toTitleCase(locality), isLocality: true);

    if (parts.isNotEmpty &&
        (streetNumber.isNotEmpty ||
            subpremise.isNotEmpty ||
            premise.isNotEmpty ||
            effectiveName.isNotEmpty ||
            landmark.isNotEmpty ||
            poi.isNotEmpty ||
            route.isNotEmpty)) {
      return parts.join(', ');
    }

    if (rawFormatted.isNotEmpty && rawFormatted.toLowerCase() != locality.toLowerCase()) {
      return rawFormatted;
    }

    return parts.isNotEmpty ? parts.join(', ') : rawFormatted;
  }

  Future<String?> _fetchPlacesNearbyReverseGeocode(double lat, double lng) async {
    // Single low-latency 250m query with rankPreference: DISTANCE resolves nearest place in <500ms
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 3);
      final url = Uri.parse('https://places.googleapis.com/v1/places:searchNearby');
      final req = await client.postUrl(url).timeout(const Duration(seconds: 3));
      final apiKey = googleMapsApiKey;
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('X-Goog-Api-Key', apiKey);
      req.headers.set(
        'X-Goog-FieldMask',
        'places.displayName,places.formattedAddress,places.location,places.addressComponents',
      );
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }

      final body = jsonEncode({
        'locationRestriction': {
          'circle': {
            'center': {'latitude': lat, 'longitude': lng},
            'radius': 250.0,
          },
        },
        'rankPreference': 'DISTANCE',
        'maxResultCount': 8,
      });
      req.write(body);
      final resp = await req.close().timeout(const Duration(seconds: 3));
      if (resp.statusCode == 200) {
        final respBody = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 3));
        final data = jsonDecode(respBody) as Map<String, dynamic>;
        final places = data['places'] as List?;
        if (places != null && places.isNotEmpty) {
          String? candidate;
          for (final p in places) {
            if (p is Map) {
              final formatted = _buildPreciseAddressFromPlacesPlace(
                p,
                userLat: lat,
                userLng: lng,
              );
              if (formatted.isNotEmpty &&
                  !formatted.toLowerCase().startsWith('location (') &&
                  !formatted.toLowerCase().startsWith('pinned spot')) {
                // If this place is an exact plot, premise, or named establishment, return immediately!
                if (NativeMapService.isGranularAddress(formatted)) {
                  return formatted;
                }
                if (candidate == null && formatted.contains(',')) {
                  candidate = formatted;
                }
              }
            }
          }
          if (candidate != null) {
            return candidate;
          }
        }
      }
    } catch (e) {
      debugPrint('[MapService] Places API New searchNearby error: $e');
    } finally {
      client?.close();
    }
    return null;
  }

  Future<({String address, LatLng coordinates})?> _fetchPlacesTextSearch(
    String query, {
    double? lat,
    double? lng,
  }) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2500);
      final url = Uri.parse('https://places.googleapis.com/v1/places:searchText');
      final req = await client.postUrl(url).timeout(const Duration(milliseconds: 2500));
      final apiKey = googleMapsApiKey;
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('X-Goog-Api-Key', apiKey);
      req.headers.set(
        'X-Goog-FieldMask',
        'places.displayName,places.formattedAddress,places.location,places.addressComponents',
      );
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }

      final reqData = <String, dynamic>{
        'textQuery': query,
      };
      if (lat != null && lng != null) {
        reqData['locationBias'] = {
          'circle': {
            'center': {'latitude': lat, 'longitude': lng},
            'radius': 50000.0,
          },
        };
      }

      req.write(jsonEncode(reqData));
      final resp = await req.close().timeout(const Duration(milliseconds: 2500));
      if (resp.statusCode == 200) {
        final respBody = await resp.transform(utf8.decoder).join().timeout(const Duration(milliseconds: 2500));
        final data = jsonDecode(respBody) as Map<String, dynamic>;
        final places = data['places'] as List?;
        if (places != null && places.isNotEmpty) {
          final first = places.first as Map;
          final loc = first['location'] as Map?;
          final resLat = (loc?['latitude'] as num?)?.toDouble() ?? lat;
          final resLng = (loc?['longitude'] as num?)?.toDouble() ?? lng;

          if (resLat != null && resLng != null) {
            final nearbyAddr = await _fetchPlacesNearbyReverseGeocode(resLat, resLng);
            final builtAddr = _buildPreciseAddressFromPlacesPlace(
              first,
              userLat: resLat,
              userLng: resLng,
            );
            final finalAddr = (nearbyAddr != null &&
                    nearbyAddr.isNotEmpty &&
                    nearbyAddr.length > builtAddr.length &&
                    !nearbyAddr.toLowerCase().startsWith('location ('))
                ? nearbyAddr
                : (builtAddr.isNotEmpty
                    ? builtAddr
                    : (first['formattedAddress'] as String? ?? query));

            return (address: finalAddr, coordinates: LatLng(resLat, resLng));
          }
        }
      }
    } catch (e) {
      debugPrint('[MapService] Places API New searchText error: $e');
    } finally {
      client?.close();
    }
    return null;
  }

  Future<String?> _fetchGoogleReverseGeocode(double lat, double lng) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2500);
      final apiKey = googleMapsApiKey;
      final url = Uri.parse(
        'https://maps.googleapis.com/maps/api/geocode/json?latlng=$lat,$lng&extra_computations=ADDRESS_DESCRIPTORS&key=$apiKey',
      );
      final req = await client.getUrl(url).timeout(const Duration(milliseconds: 2500));
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }
      final resp = await req.close().timeout(const Duration(milliseconds: 2500));
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join().timeout(const Duration(milliseconds: 2500));
        final data = jsonDecode(body) as Map<String, dynamic>;
        if (data['status'] == 'OK' && data['results'] is List) {
          final results = data['results'] as List;
          final precise = _buildPrecisePropertyAddress(results);
          if (precise.isNotEmpty) return precise;
        }
      }
    } catch (e) {
      debugPrint('[MapService] Direct Google reverse geocode error: $e');
    } finally {
      client?.close();
    }
    return null;
  }

  /// Resolves an exact property address and coordinates from either lat/lng or
  /// a Google Maps Plus Code / query string (e.g. "78G5+48 Jhang, Pakistan" or "House 145").
  Future<({String address, LatLng coordinates})?> resolveExactLocation({
    double? lat,
    double? lng,
    String? query,
  }) async {
    final cleanQuery = query?.trim() ?? '';

    // 1. First try Google Places API (New) Text Search with property/building resolution
    if (cleanQuery.isNotEmpty) {
      final placesRes = await _fetchPlacesTextSearch(cleanQuery, lat: lat, lng: lng);
      if (placesRes != null && placesRes.address.isNotEmpty) {
        return placesRes;
      }
    }

    // 2. If we have coordinates, try Google Places API (New) Nearby Search
    if (lat != null && lng != null) {
      final nearby = await _fetchPlacesNearbyReverseGeocode(lat, lng);
      if (nearby != null && nearby.isNotEmpty && !nearby.startsWith('Location (')) {
        return (address: nearby, coordinates: LatLng(lat, lng));
      }
    }

    // 3. Direct Google Geocoding REST fallback
    if (cleanQuery.isNotEmpty) {
      try {
        final client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 4);
        final apiKey = googleMapsApiKey;
        final url = Uri.parse(
          'https://maps.googleapis.com/maps/api/geocode/json?address=${Uri.encodeComponent(cleanQuery)}&key=$apiKey',
        );
        final req = await client.getUrl(url);
        if (Platform.isIOS) {
          req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
        } else if (Platform.isAndroid) {
          req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
        }
        final resp = await req.close();
        if (resp.statusCode == 200) {
          final body = await resp.transform(utf8.decoder).join();
          final data = jsonDecode(body) as Map<String, dynamic>;
          if (data['status'] == 'OK' && data['results'] is List && (data['results'] as List).isNotEmpty) {
            final results = data['results'] as List;
            final precise = _buildPrecisePropertyAddress(results);
            final first = results.first as Map;
            final geom = first['geometry'] as Map?;
            final loc = geom?['location'] as Map?;
            final resLat = (loc?['lat'] as num?)?.toDouble() ?? lat;
            final resLng = (loc?['lng'] as num?)?.toDouble() ?? lng;
            if (resLat != null && resLng != null) {
              return (
                address: precise.isNotEmpty ? precise : (first['formatted_address'] as String? ?? cleanQuery),
                coordinates: LatLng(resLat, resLng),
              );
            }
          }
        }
      } catch (e) {
        debugPrint('[MapService] Direct address/PlusCode geocode error: $e');
      }

      // Fallback: Cloud Function with plusCode/address
      if (Firebase.apps.isNotEmpty) {
        try {
          final resData = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
            'reverseGeocode',
            <String, dynamic>{
              'plusCode': cleanQuery,
              'address': cleanQuery,
              'lat': ?lat,
              'lng': ?lng,
            },
          );
          final addr = (resData['address'] as String?) ?? (resData['formattedAddress'] as String?);
          final resLat = (resData['latitude'] as num?)?.toDouble() ?? lat;
          final resLng = (resData['longitude'] as num?)?.toDouble() ?? lng;
          if (addr != null && addr.isNotEmpty && resLat != null && resLng != null && !addr.startsWith('Pinned Spot') && !addr.startsWith('Location (')) {
            return (address: addr, coordinates: LatLng(resLat, resLng));
          }
        } catch (e) {
          debugPrint('[MapService] Cloud Function resolveExactLocation error: $e');
        }
      }
    }

    if (lat != null && lng != null) {
      final addr = await reverseGeocode(lat, lng);
      return (address: addr, coordinates: LatLng(lat, lng));
    }

    return null;
  }

  /// Exposed for unit testing of Google Geocoding response parsing.
  String buildPrecisePropertyAddressForTest(List<dynamic> results) =>
      _buildPrecisePropertyAddress(results);

  /// Exposed for unit testing of Google Places API (New) response parsing.
  String buildPreciseAddressFromPlacesPlaceForTest(
    Map<dynamic, dynamic> place, {
    double? userLat,
    double? userLng,
  }) =>
      _buildPreciseAddressFromPlacesPlace(place, userLat: userLat, userLng: userLng);

  Future<String> reverseGeocode(double lat, double lng) async {
    final resolved = await _reverseGeocodeInternal(lat, lng);
    return formatAddressForDisplay(resolved);
  }

  Future<String> _reverseGeocodeInternal(double lat, double lng) async {
    // 5 decimal places (~1.1m precision) ensures adjacent plots/houses do not collide in cache
    final cacheKey = '${lat.toStringAsFixed(5)},${lng.toStringAsFixed(5)}';
    final cached = _reverseGeocodeCache[cacheKey];
    if (cached != null &&
        cached.isNotEmpty &&
        !cached.startsWith('Location (') &&
        !cached.startsWith('Pinned Spot')) {
      final sanitized = sanitizeAddressWithGeoGuard(lat, lng, cached);
      final isSingleBroadCity = !sanitized.contains(',') &&
          CoordinateParser.pakistanCities.containsKey(sanitized.toLowerCase().trim());
      if (!isSingleBroadCity) {
        return sanitized;
      }
    }

    String? broadFallback;

    // 1. On iOS & Android, NativeMapService runs the dedicated native geocoding pipeline
    // (Two-Layer Fusion: Google Places searchNearby + Geocoding REST + Roads API + GeoGuard)
    if (Platform.isIOS || Platform.isAndroid) {
      try {
        final detailed = await NativeMapService.instance
            .reverseGeocodeDetailed(lat, lng)
            .timeout(const Duration(milliseconds: 4000));
        if (detailed != null && detailed.formattedAddress.isNotEmpty) {
          final trimmed = detailed.formattedAddress.trim();
          if (detailed.isGranular || NativeMapService.isGranularAddress(trimmed)) {
            _cacheIfGranular(cacheKey, trimmed);
            return trimmed;
          }
          broadFallback = trimmed;
        } else {
          final nativeAddr = await NativeMapService.instance
              .reverseGeocode(lat, lng)
              .timeout(const Duration(milliseconds: 3000));
          if (nativeAddr != null &&
              nativeAddr.trim().isNotEmpty &&
              !nativeAddr.startsWith('Location (') &&
              !nativeAddr.startsWith('Pinned Spot')) {
            final trimmed = nativeAddr.trim();
            if (NativeMapService.isGranularAddress(trimmed)) {
              _cacheIfGranular(cacheKey, trimmed);
              return trimmed;
            }
            broadFallback = trimmed;
          }
        }
      } catch (e) {
        debugPrint('[MapService] Native geocoding error: $e');
      }
    }

    // 2. Direct Official Google Geocoding (Priority 1 for Rooftop Plot & Street Resolver)
    // Queries Geocoding API with extra_computations=ADDRESS_DESCRIPTORS
    try {
      final directGoogle = await _fetchGoogleReverseGeocode(lat, lng)
          .timeout(const Duration(milliseconds: 2500));
      if (directGoogle != null &&
          directGoogle.trim().isNotEmpty &&
          !directGoogle.startsWith('Location (') &&
          !directGoogle.startsWith('Pinned Spot')) {
        final trimmedGoogle = directGoogle.trim();
        // If Google Geocoding returned an exact plot/premise/house number, it takes absolute Priority 1!
        if (NativeMapService.isGranularAddress(trimmedGoogle) &&
            (trimmedGoogle.toLowerCase().contains('plot') ||
                trimmedGoogle.toLowerCase().contains('house') ||
                trimmedGoogle.toLowerCase().contains('unit') ||
                trimmedGoogle.toLowerCase().contains('flat'))) {
          _cacheIfGranular(cacheKey, trimmedGoogle);
          return trimmedGoogle;
        }
        if (NativeMapService.isGranularAddress(trimmedGoogle)) {
          broadFallback ??= trimmedGoogle;
        }
      }
    } catch (_) {}

    // 3. Google Places API (New) Nearby Search
    // Resolves micro-landmarks, named buildings, and geotagged places with progressive radii
    try {
      final nearby = await _fetchPlacesNearbyReverseGeocode(lat, lng)
          .timeout(const Duration(milliseconds: 3200));
      if (nearby != null &&
          nearby.trim().isNotEmpty &&
          !nearby.startsWith('Location (') &&
          !nearby.startsWith('Pinned Spot')) {
        final trimmedNearby = nearby.trim();
        if (NativeMapService.isGranularAddress(trimmedNearby) || trimmedNearby.contains(',')) {
          _cacheIfGranular(cacheKey, trimmedNearby);
          return trimmedNearby;
        }
        broadFallback = trimmedNearby;
      }
    } catch (e) {
      debugPrint('[MapService] Google Places nearby reverseGeocode error: $e');
    }

    // 3. Authenticated Firebase Cloud Functions (with server-side buildPrecisePropertyAddress)
    if (Firebase.apps.isNotEmpty) {
      try {
        final resData = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
          'reverseGeocode',
          <String, dynamic>{
            'latitude': lat,
            'longitude': lng,
            'lat': lat,
            'lng': lng,
          },
          const Duration(milliseconds: 3000),
        );
        final address = (resData['address'] as String?) ??
            (resData['formattedAddress'] as String?);
        if (address != null &&
            address.trim().isNotEmpty &&
            !address.startsWith('Pinned Spot') &&
            !address.startsWith('Location (')) {
          final trimmed = address.trim();
          _cacheIfGranular(cacheKey, trimmed);
          return trimmed;
        }
      } catch (e) {
        debugPrint('[MapService] Firebase Functions reverseGeocode error: $e');
      }
    }

    // 4. Native OS Geocoder (Android Geocoder) as a fallback layer
    // (On Android, calls NativeLocationService.kt -> android.location.Geocoder)
    if (!Platform.isIOS) {
      try {
        final nativeAddr = await NativeMapService.instance
            .reverseGeocode(lat, lng)
            .timeout(const Duration(milliseconds: 2500));
        if (nativeAddr != null &&
            nativeAddr.trim().isNotEmpty &&
            !nativeAddr.startsWith('Location (') &&
            !nativeAddr.startsWith('Pinned Spot')) {
          final trimmedNative = nativeAddr.trim();
          if (NativeMapService.isGranularAddress(trimmedNative)) {
            _cacheIfGranular(cacheKey, trimmedNative);
            return trimmedNative;
          }
          broadFallback ??= trimmedNative;
        }
      } catch (_) {}
    }

    // 5. OpenStreetMap Nominatim reverse geocode with 3s timeout and bilingual English/Urdu tagging
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 3);
      final url = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$lat&lon=$lng&zoom=18&addressdetails=1&accept-language=en,ur',
      );
      final req = await client.getUrl(url).timeout(const Duration(seconds: 3));
      req.headers.set('User-Agent', 'SwiftRideApp/1.0 (RideHailing; aliasgharinnocent@yahoo.com)');
      final resp = await req.close().timeout(const Duration(seconds: 3));
      if (resp.statusCode == 200) {
        final body = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 3));
        final data = jsonDecode(body) as Map<String, dynamic>;
        final addr = data['address'] as Map<String, dynamic>?;
        if (addr != null) {
          final houseNumber =
              (addr['house_number'] ?? addr['house_name'] ?? '') as String;
          final building =
              (addr['building'] ?? addr['amenity'] ?? addr['shop'] ?? '') as String;
          final road = (addr['road'] ??
              addr['street'] ??
              addr['pedestrian'] ??
              '') as String;
          final neighbourhood = (addr['neighbourhood'] ??
              addr['suburb'] ??
              addr['residential'] ??
              '') as String;
          final city =
              (addr['city'] ?? addr['town'] ?? addr['village'] ?? '') as String;

          final parts = <String>[];
          if (houseNumber.isNotEmpty) {
            final isPureNum =
                RegExp(r'^\d+[A-Za-z]?$').hasMatch(houseNumber.trim());
            parts.add(
              isPureNum ? 'Plot ${houseNumber.trim()}' : houseNumber.trim(),
            );
          }
          if (building.isNotEmpty && !parts.contains(building.trim())) {
            parts.add(building.trim());
          }
          if (road.isNotEmpty) parts.add(road);
          if (neighbourhood.isNotEmpty) parts.add(neighbourhood);
          if (city.isNotEmpty && !parts.contains(city)) parts.add(city);

          if (parts.isNotEmpty) {
            final formatted = parts.join(', ');
            _cacheIfGranular(cacheKey, formatted);
            return formatted;
          }
        }
        final displayName = data['display_name'] as String?;
        if (displayName != null && displayName.isNotEmpty) {
          final segments =
              displayName.split(',').map((s) => s.trim()).take(3).join(', ');
          if (segments.isNotEmpty) {
            _cacheIfGranular(cacheKey, segments);
            return segments;
          }
        }
      }
    } catch (e) {
      debugPrint('[MapService] Nominatim reverseGeocode fallback error: $e');
    } finally {
      client?.close();
    }

    if (broadFallback != null &&
        broadFallback.isNotEmpty &&
        !broadFallback.startsWith('Location (') &&
        !broadFallback.startsWith('Pinned Spot')) {
      if (!NativeMapService.isGranularAddress(broadFallback)) {
        final shortPlus = GeohashUtil.encodePlusCodeShort(lat, lng);
        final anchored = '$shortPlus, $broadFallback';
        _cacheIfGranular(cacheKey, anchored);
        return anchored;
      }
      _cacheIfGranular(cacheKey, broadFallback);
      return broadFallback;
    }

    // 6. ROBUST OFFLINE GEOTAG: High-accuracy locality and Plus Code
    // (Never return raw coordinates or "Location (x, y)")
    final robustOfflineGeotag = CoordinateParser.formatOfflineGeotag(lat, lng);
    return robustOfflineGeotag;
  }

  /// Performs structured reverse geocoding via native platforms.
  Future<NativeGeocodedAddress?> reverseGeocodeDetailed(double lat, double lng) async {
    if (Platform.isIOS || Platform.isAndroid) {
      try {
        final detailed = await NativeMapService.instance.reverseGeocodeDetailed(lat, lng);
        if (detailed != null && detailed.formattedAddress.isNotEmpty) {
          final sanitized = sanitizeAddressWithGeoGuard(lat, lng, detailed.formattedAddress);
          return NativeGeocodedAddress(
            formattedAddress: formatAddressForDisplay(sanitized),
            title: detailed.title,
            subtitle: detailed.subtitle,
            plotNumber: detailed.plotNumber,
            street: detailed.street,
            neighborhood: detailed.neighborhood,
            city: enforceAuthoritativeCity(lat, lng, detailed.city),
            provider: detailed.provider,
            isGranular: detailed.isGranular,
            confidence: detailed.confidence,
            distanceMeters: detailed.distanceMeters,
            quarantinedCity: detailed.quarantinedCity,
          );
        }
      } catch (_) {}
    }
    final formatted = await reverseGeocode(lat, lng);
    return NativeGeocodedAddress(
      formattedAddress: formatted,
      title: formatted,
      city: enforceAuthoritativeCity(lat, lng, null),
      isGranular: NativeMapService.isGranularAddress(formatted),
    );
  }

  /// Snaps off-road/indoor pins to the nearest drivable road segment using Google Roads API.
  /// Resolves the approach street name via reverse geocoding placeId if available.
  Future<({double lat, double lng, String? roadName})?> snapToNearestRoad(
    double lat,
    double lng,
  ) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 3500);
      final apiKey = googleMapsApiKey;
      if (apiKey.trim().isEmpty) return null;
      final url = Uri.parse(
        'https://roads.googleapis.com/v1/nearestRoads?points=$lat,$lng&key=$apiKey',
      );
      final req = await client.getUrl(url).timeout(const Duration(milliseconds: 3500));
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }
      final resp = await req.close().timeout(const Duration(milliseconds: 3500));
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final points = data['snappedPoints'] as List?;
        if (points != null && points.isNotEmpty) {
          final first = points.first as Map<String, dynamic>;
          final loc = first['location'] as Map<String, dynamic>?;
          final sLat = (loc?['latitude'] as num?)?.toDouble() ?? lat;
          final sLng = (loc?['longitude'] as num?)?.toDouble() ?? lng;
          final placeId = first['placeId'] as String?;

          String? roadName;
          if (placeId != null && placeId.isNotEmpty) {
            roadName = await _fetchRoadNameFromPlaceId(placeId);
          }
          if (roadName == null || roadName.trim().isEmpty) {
            final fallbackAddr = await reverseGeocode(sLat, sLng);
            if (fallbackAddr.trim().isNotEmpty &&
                fallbackAddr != 'Selected Location') {
              roadName = fallbackAddr.split(',').first.trim();
            }
          }

          return (lat: sLat, lng: sLng, roadName: roadName);
        }
      }
    } catch (e) {
      debugPrint('[MapService] Roads API nearestRoads error: $e');
    } finally {
      client?.close();
    }
    return null;
  }

  static final LruMemoizer<(int, int), Future<CurbSnapSuggestion?>> _curbSnapCache =
      LruMemoizer<(int, int), Future<CurbSnapSuggestion?>>(maxEntries: 64);

  /// Suggests snapping an interior *gali*/campus pickup pin to the nearest
  /// accessible motorable road or gate when `20 m <= walkDistance <= 120 m`.
  Future<CurbSnapSuggestion?> suggestAccessiblePickup(
    LatLng rawPin, {
    Future<({double lat, double lng, String? roadName})?> Function(
      double lat,
      double lng,
    )? roadResolver,
  }) {
    // Quantize to ~25m grid cells (4000 cells/deg)
    final key = (
      (rawPin.latitude * 4000.0).round(),
      (rawPin.longitude * 4000.0).round(),
    );
    return _curbSnapCache.getOrCompute(key, () async {
      final snapped = await (roadResolver ?? snapToNearestRoad)(
        rawPin.latitude,
        rawPin.longitude,
      );
      if (snapped == null) return null;

      final walkMeters = GeohashUtil.distanceKm(
            rawPin.latitude,
            rawPin.longitude,
            snapped.lat,
            snapped.lng,
          ) *
          1000.0;
      if (walkMeters < 20.0 || walkMeters > 120.0) {
        return null;
      }

      return CurbSnapSuggestion(
        snappedLocation: LatLng(snapped.lat, snapped.lng),
        roadOrGateName:
            (snapped.roadName != null && snapped.roadName!.trim().isNotEmpty)
                ? snapped.roadName!.trim()
                : 'Nearest Main Road',
        walkDistanceMeters: walkMeters,
      );
    });
  }

  Future<String?> _fetchRoadNameFromPlaceId(String placeId) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2000);
      final apiKey = googleMapsApiKey;
      final url = Uri.parse(
        'https://maps.googleapis.com/maps/api/geocode/json?place_id=$placeId&key=$apiKey',
      );
      final req = await client.getUrl(url).timeout(const Duration(milliseconds: 2000));
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }
      final resp = await req.close().timeout(const Duration(milliseconds: 2000));
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final results = data['results'] as List?;
        if (results != null && results.isNotEmpty) {
          final first = results.first as Map;
          final comps = (first['address_components'] as List?)?.whereType<Map>().toList() ?? [];
          for (final c in comps) {
            final types = (c['types'] as List?)?.map((t) => t.toString()).toList() ?? [];
            if (types.contains('route')) {
              final name = ((c['long_name'] as String?) ?? (c['short_name'] as String?) ?? '').trim();
              if (name.isNotEmpty) return name;
            }
          }
        }
      }
    } catch (_) {
    } finally {
      client?.close();
    }
    return null;
  }

  /// Snaps active vehicle breadcrumb GPS traces to the physical road network using Google Roads API.
  /// Automatically interpolates missing geometry and enforces the 100-point API limit.
  Future<List<LatLng>> snapBreadcrumbsToRoads(List<LatLng> rawPoints) async {
    if (rawPoints.length < 2) return rawPoints;

    // Google Roads API enforces a maximum of 100 points per request
    final cappedPoints = rawPoints.length > 100 ? rawPoints.sublist(rawPoints.length - 100) : rawPoints;
    final pathParam = cappedPoints.map((p) => '${p.latitude},${p.longitude}').join('|');

    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 3500);
      final apiKey = googleMapsApiKey;
      final url = Uri.parse(
        'https://roads.googleapis.com/v1/snapToRoads?path=$pathParam&interpolate=true&key=$apiKey',
      );
      final req = await client.getUrl(url).timeout(const Duration(milliseconds: 3500));
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }
      final resp = await req.close().timeout(const Duration(milliseconds: 3500));
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final points = data['snappedPoints'] as List?;
        if (points != null && points.isNotEmpty) {
          final snapped = <LatLng>[];
          for (final p in points) {
            if (p is Map) {
              final loc = p['location'] as Map?;
              final pLat = (loc?['latitude'] as num?)?.toDouble();
              final pLng = (loc?['longitude'] as num?)?.toDouble();
              if (pLat != null && pLng != null) {
                snapped.add(LatLng(pLat, pLng));
              }
            }
          }
          if (snapped.isNotEmpty) {
            return snapped;
          }
        }
      }
    } catch (e) {
      debugPrint('[MapService] Roads API snapToRoads error: $e');
    } finally {
      client?.close();
    }
    return rawPoints;
  }

  /// Normalizes user-typed destination text using Google Address Validation API.
  /// Only adopts validated corrections if granularity is PREMISE/SUB_PREMISE and passes GeoGuard.
  /// Returns null for unsupported regions (e.g. PK) or low-confidence results as non-blocking pass-through.
  Future<ValidatedAddressResult?> validateAddress(
    String rawAddress, {
    String regionCode = 'PK',
    double? nearLat,
    double? nearLng,
  }) async {
    final clean = rawAddress.trim();
    if (clean.isEmpty) return null;

    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2500);
      final apiKey = googleMapsApiKey;
      final url = Uri.parse(
        'https://addressvalidation.googleapis.com/v1:validateAddress?key=$apiKey',
      );
      final req = await client.postUrl(url).timeout(const Duration(milliseconds: 2500));
      req.headers.set('Content-Type', 'application/json');
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }

      final body = jsonEncode({
        'address': {
          'regionCode': regionCode,
          'addressLines': [clean],
        },
      });
      req.write(body);

      final resp = await req.close().timeout(const Duration(milliseconds: 2500));
      if (resp.statusCode == 200) {
        final respBody = await resp.transform(utf8.decoder).join();
        final data = jsonDecode(respBody) as Map<String, dynamic>;
        final result = data['result'] as Map<String, dynamic>?;
        final verdict = result?['verdict'] as Map<String, dynamic>?;
        final granularity = (verdict?['validationGranularity'] as String?) ?? '';
        final isComplete = (verdict?['addressComplete'] as bool?) ?? false;

        // Only adopt if granularity is exact property-level (PREMISE or SUB_PREMISE)
        if (granularity == 'PREMISE' || granularity == 'SUB_PREMISE') {
          final addressObj = result?['address'] as Map<String, dynamic>?;
          final formatted = (addressObj?['formattedAddress'] as String?) ?? '';
          final geocode = result?['geocode'] as Map<String, dynamic>?;
          final location = geocode?['location'] as Map<String, dynamic>?;
          final vLat = (location?['latitude'] as num?)?.toDouble();
          final vLng = (location?['longitude'] as num?)?.toDouble();

          // GeoGuard distance gate: verify within 45km of user location
          if (nearLat != null && nearLng != null && vLat != null && vLng != null) {
            final distKm = DistanceCalculator.haversineDistance(nearLat, nearLng, vLat, vLng);
            if (distKm > 45.0) {
              debugPrint('[MapService][AddressValidation] Quarantined distant result ($distKm km away)');
              return null;
            }
          }

          if (formatted.isNotEmpty) {
            return ValidatedAddressResult(
              formattedAddress: formatted,
              granularity: granularity,
              isComplete: isComplete,
              coordinates: vLat != null && vLng != null ? LatLng(vLat, vLng) : null,
            );
          }
        }
      }
    } catch (e) {
      debugPrint('[MapService] Address Validation API error: $e');
    } finally {
      client?.close();
    }
    // Non-blocking pass-through
    return null;
  }

  /// Map pan reverse geocoding with conflated single-slot cancellation of
  /// superseded pan coordinates.
  Future<String> panReverseGeocode(double lat, double lng) {
    return _panGeocodeSlot.submit((lat, lng), (coords) async {
      final (targetLat, targetLng) = coords;
      if (Platform.isIOS || Platform.isAndroid) {
        try {
          final detailed = await NativeMapService.instance
              .panReverseGeocode(targetLat, targetLng);
          if (detailed != null && detailed.formattedAddress.isNotEmpty) {
            return detailed.formattedAddress;
          }
        } catch (_) {}
      }
      return reverseGeocode(targetLat, targetLng);
    });
  }

  // Pakistani cities & common abbreviations
  static const Map<String, String> _pakistanCityAliases = {
    'fsd': 'faisalabad',
    'lhr': 'lahore',
    'isb': 'islamabad',
    'rwp': 'rawalpindi',
    'khi': 'karachi',
    'tts': 'toba tek singh',
    'toba': 'toba tek singh',
    'mhn': 'multan',
    'mul': 'multan',
    'pew': 'peshawar',
    'gojra': 'gojra',
    'shorkot': 'shorkot',
    'chiniot': 'chiniot',
    'bhakkar': 'bhakkar',
    'layyah': 'layyah',
    'lahore': 'lahore',
    'faisalabad': 'faisalabad',
    'toba tek singh': 'toba tek singh',
    'sargodha': 'sargodha',
    'multan': 'multan',
    'islamabad': 'islamabad',
    'rawalpindi': 'rawalpindi',
    'karachi': 'karachi',
    'peshawar': 'peshawar',
    'quetta': 'quetta',
    'gujranwala': 'gujranwala',
    'sialkot': 'sialkot',
    'bahawalpur': 'bahawalpur',
    'sukkur': 'sukkur',
    'hyderabad': 'hyderabad',
    'mianwali': 'mianwali',
    'khushab': 'khushab',
    'rajanpur': 'rajanpur',
    'okara': 'okara',
    'sahiwal': 'sahiwal',
    'sheikhupura': 'sheikhupura',
    'kasur': 'kasur',
    'jhelum': 'jhelum',
    'attock': 'attock',
    'chakwal': 'chakwal',
    'mardan': 'mardan',
    'abbottabad': 'abbottabad',
    'murree': 'murree',
    'gilgit': 'gilgit',
    'skardu': 'skardu',
    'ahmadpur sial': 'ahmadpur sial',
    'athara hazari': 'athara hazari',
    'jhang': 'jhang',
  };

  /// Builds a Google Maps-style proximity & intent scoped search query.
  /// 
  /// 1. Checks if the query mentions a city name as part of a local road
  ///    (e.g., "Faisalabad Road", "Sargodha Road Jhang", "Lahore Rd").
  ///    Local roads stay anchored in the current city!
  /// 2. Checks if the query explicitly targets an external city (e.g. "Hospital Faisalabad",
  ///    "MM Alam Road Lahore", "in Lahore", "to Faisalabad").
  /// 3. Detects Pakistani house, plot, and street number queries:
  ///    Matches: "Plot 757 A", "757 A", "757-A", "757/A", "House 14", "House no 14",
  ///             "H.No 14", "H# 14", "P-757", "Gali 3", "Street 4".
  static ScopedSearchQuery buildScopedSearchQuery(
    String query, {
    String? currentCity,
    String? currentArea,
  }) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return ScopedSearchQuery(
        rawQuery: query,
        scopedQuery: query,
        radiusMeters: 15000.0,
      );
    }

    final lower = trimmed.toLowerCase();
    final effectiveCity = (currentCity != null && currentCity.trim().isNotEmpty)
        ? currentCity.trim()
        : 'Jhang';
    final effectiveArea = (currentArea != null && currentArea.trim().isNotEmpty)
        ? currentArea.trim()
        : '';

    // Check for Pakistani house / plot / street number pattern
    // e.g. "Plot 757 A", "757 A", "757-A", "757/A", "House 14", "House no 14", "H# 14", "H.No 14",
    //      "H-14/A", "P-757", "Makan 22", "Kothi 7", "Quarter 14", "Chak 214", "Street 4", "Gali 3"
    final isHouseOrPlotQuery = RegExp(
          r'^(?:plot|house|h\.?no\.?|house\s*no\.?|h#|p#|p[\s\.-]*|h-?\d+|makan|makan\s*no\.?|kothi|quarter|chak|flat|shop|office|gali|st\.?|street)[\s:#-]*[a-z0-9/-]+'
          r'|^\d+[a-z0-9/-]*\s+[a-z0-9/-]+'
          r'|\b\d{1,4}[-/]?[a-z]\b'
          r'|\bh-\d+[a-z0-9/-]*\b'
          r'|\b(plot|house|h\.?no\.?|h#|p#|p-|h-|makan|kothi|quarter|chak)\s*[-#:]?\s*\d+[a-z0-9/-]*\b',
          caseSensitive: false,
        ).hasMatch(lower) ||
        RegExp(r'^\d+[a-z/-]*\b', caseSensitive: false).hasMatch(lower);

    final areaLower = effectiveArea.toLowerCase();
    final queryHasCurrentArea = areaLower.isNotEmpty && lower.contains(areaLower);

    // Known top-level neighborhoods / sectors / localities across Pakistani cities (distinct from current area)
    final otherNeighborhoods = <String>[
      // Jhang neighborhoods:
      'civil lines', 'lines', 'saddar', 'jhang saddar', 'sadar',
      'police lines', 'chenab nagar', 'fareedabad', 'mohalla fareedabad',
      'people colony', 'peoples colony', 'ayub chowk', 'gulshan colony',
      'gojra road', 'faisalabad road', 'sargodha road', 'railway road',
      'rail bazar', 'shaheed road',
      // Lahore major neighborhoods & sectors:
      'dha phase 6', 'dha phase 5', 'dha phase 4', 'dha phase 3', 'dha phase 2', 'dha phase 1', 'dha',
      'gulberg', 'model town', 'johar town', 'faisal town', 'garden town', 'allama iqbal town',
      'bahria town', 'wapda town', 'cantt', 'cavalry ground', 'shadman', 'ichhra', 'anarkali',
      'thokar niaz baig',
      // Islamabad sectors & zones:
      'blue area', 'centaurus', 'pwd', 'soan gardens', 'gulberg greens',
      'e-7', 'e-11', 'f-6', 'f-7', 'f-8', 'f-10', 'f-11', 'g-6', 'g-7', 'g-8', 'g-9', 'g-10', 'g-11',
      'h-8', 'h-9', 'h-11', 'h-12', 'i-8', 'i-9', 'i-10'
    ];

    bool hasExplicitOtherArea = false;
    String? detectedTargetArea;

    for (final hood in otherNeighborhoods) {
      if (hood != areaLower && RegExp(r'\b' + RegExp.escape(hood) + r'\b', caseSensitive: false).hasMatch(lower)) {
        hasExplicitOtherArea = true;
        detectedTargetArea = toTitleCase(hood);
        break;
      }
    }

    if (!hasExplicitOtherArea) {
      // Check for generic other [name] (town|colony|mohalla|scheme|society|garden)
      final townMatch = RegExp(r'\b([a-z]+)\s+(town|colony|mohalla|mohallah|scheme|society|garden)\b', caseSensitive: false).firstMatch(lower);
      if (townMatch != null) {
        final matchedTown = townMatch.group(0)!.toLowerCase();
        if (matchedTown != areaLower && !areaLower.contains(matchedTown)) {
          hasExplicitOtherArea = true;
          detectedTargetArea = toTitleCase(townMatch.group(0)!);
        }
      }
    }

    // Check if the query is a road/junction format
    final isAnyRoadPattern = RegExp(
      r'\b(?:road|rd|bypass|chowk|morr|mor|highway|link)\b',
      caseSensitive: false,
    ).hasMatch(lower);

    // Check if user explicitly mentioned a known city or alias other than current city
    // Sort aliases by length descending so multi-word cities ("toba tek singh") are checked before single-word ("toba")
    final sortedAliases = _pakistanCityAliases.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));

    String? detectedExternalCity;
    for (final entry in sortedAliases) {
      final alias = entry.key;
      final fullCity = entry.value;

      final cityPattern = RegExp(r'\b' + RegExp.escape(alias) + r'\b', caseSensitive: false);
      if (cityPattern.hasMatch(lower)) {
        // Disambiguate local roads/junctions named after cities
        // e.g. "Faisalabad Road", "Toba Tek Singh Road", "Sargodha Chowk", "Lahore Morr", "Multan Bypass"
        final isRoadDirectlyNamedAfterCity = RegExp(
          r'\b' + RegExp.escape(alias) + r'[\s\w-]*?\s+(?:road|rd|bypass|chowk|morr|mor|highway|link)\b',
          caseSensitive: false,
        ).hasMatch(lower);

        final isExplicitDestination = RegExp(
          r'\b(?:to|in|at)\s+' + RegExp.escape(alias) + r'\b|,\s*' + RegExp.escape(alias) + r'\b|' +
          r'(?:road|rd|street|avenue|mall|bazaar|market|colony|town|phase|block)\s+' + RegExp.escape(alias) + r'\b',
          caseSensitive: false,
        ).hasMatch(lower);

        if ((isRoadDirectlyNamedAfterCity || isAnyRoadPattern) && !isExplicitDestination) {
          // Treated as a local road or intersection inside current city!
          continue;
        }

        if (fullCity.toLowerCase() != effectiveCity.toLowerCase()) {
          detectedExternalCity = fullCity;
          break;
        }
      }
    }

    if (detectedExternalCity != null) {
      // Explicitly searching outside current city (e.g. "Hospital Faisalabad", "MM Alam Road Lahore")
      return ScopedSearchQuery(
        rawQuery: trimmed,
        scopedQuery: trimmed,
        radiusMeters: 50000.0,
        isCityLocked: false,
        isAreaLocked: false,
        isHouseOrPlotQuery: isHouseOrPlotQuery,
        targetCity: detectedExternalCity,
      );
    }

    if (isHouseOrPlotQuery) {
      if (queryHasCurrentArea) {
        // Query already explicitly mentions current neighborhood (e.g. "House 12 Block A Satellite Town")
        final scoped = lower.contains(effectiveCity.toLowerCase())
            ? trimmed
            : '$trimmed, $effectiveCity';
        return ScopedSearchQuery(
          rawQuery: trimmed,
          scopedQuery: scoped,
          radiusMeters: 3500.0,
          isCityLocked: true,
          isAreaLocked: true,
          isHouseOrPlotQuery: true,
          targetCity: effectiveCity,
          targetArea: effectiveArea,
        );
      } else if (!hasExplicitOtherArea && effectiveArea.isNotEmpty) {
        // Tight neighborhood lock: includes bare plot numbers, house numbers, sub-blocks (Block A),
        // and local streets (Usmania Road, Green Belt, Sarwar Road) inside current neighborhood!
        final scoped = '$trimmed, $effectiveArea, $effectiveCity';
        return ScopedSearchQuery(
          rawQuery: trimmed,
          scopedQuery: scoped,
          radiusMeters: 3500.0,
          isCityLocked: true,
          isAreaLocked: true,
          isHouseOrPlotQuery: true,
          targetCity: effectiveCity,
          targetArea: effectiveArea,
        );
      } else {
        // Cross-neighborhood override (e.g. "House 14 Civil Lines", "Plot 12 Civil Lines", "House 24 DHA")
        // Locks to currentCity, widens locationBias to 12,000m, and attaches detectedTargetArea!
        final scoped = lower.contains(effectiveCity.toLowerCase())
            ? trimmed
            : '$trimmed, $effectiveCity';
        return ScopedSearchQuery(
          rawQuery: trimmed,
          scopedQuery: scoped,
          radiusMeters: 12000.0,
          isCityLocked: true,
          isAreaLocked: false,
          isHouseOrPlotQuery: true,
          targetCity: effectiveCity,
          targetArea: detectedTargetArea,
        );
      }
    }

    // General query (e.g. "Civil Hospital", "Faisalabad Road", "Hospital Civil Lines")
    final scoped = lower.contains(effectiveCity.toLowerCase())
        ? trimmed
        : '$trimmed, $effectiveCity';
    return ScopedSearchQuery(
      rawQuery: trimmed,
      scopedQuery: scoped,
      radiusMeters: 15000.0,
      isCityLocked: true,
      isAreaLocked: false,
      isHouseOrPlotQuery: false,
      targetCity: effectiveCity,
      targetArea: detectedTargetArea ?? (queryHasCurrentArea ? effectiveArea : null),
    );
  }

  Future<List<PlaceSuggestion>> searchPlaces(
    String query, {
    LatLng? near,
    String? currentCity,
    String? currentArea,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final scoped = buildScopedSearchQuery(
      trimmed,
      currentCity: currentCity,
      currentArea: currentArea,
    );

    // Check if query is a pinned location, Plus Code (e.g. 78G5+48 Jhang, Pakistan),
    // DMS, or coordinate pair.
    final parsed = CoordinateParser.tryParse(
      trimmed,
      referenceLat: near?.latitude,
      referenceLng: near?.longitude,
    );

    if (parsed != null) {
      // Asynchronously resolve exact property address using Google Places API (New)
      final exact = await _fetchPlacesTextSearch(
        trimmed,
        lat: parsed.latitude,
        lng: parsed.longitude,
      );

      final fullAddress = (exact != null &&
              exact.address.isNotEmpty &&
              !exact.address.startsWith('Location ('))
          ? exact.address
          : (parsed.label ?? CoordinateParser.formatOfflineGeotag(parsed.latitude, parsed.longitude));
      final coords = exact?.coordinates ?? LatLng(parsed.latitude, parsed.longitude);

      final pinnedItem = PlaceSuggestion(
        placeId:
            'pinned:${coords.latitude},${coords.longitude}:$fullAddress',
        mainText: fullAddress,
        secondaryText:
            'Coordinates: ${coords.latitude.toStringAsFixed(5)}, ${coords.longitude.toStringAsFixed(5)}',
        coordinates: coords,
      );

      final remote = await _fetchAutocomplete(
        scoped,
        near,
        currentCity: currentCity,
        currentArea: currentArea,
      );
      return [pinnedItem, ...remote];
    }

    return await _fetchAutocomplete(
      scoped,
      near,
      currentCity: currentCity,
      currentArea: currentArea,
    );
  }

  Future<List<PlaceSuggestion>> _fetchAutocomplete(
    ScopedSearchQuery scoped,
    LatLng? near, {
    String? currentCity,
    String? currentArea,
  }) async {
    final effectiveCity = (currentCity != null && currentCity.trim().isNotEmpty)
        ? currentCity.trim()
        : 'Jhang';

    // Parallel execution based on query intent:
    // 1. House / Plot / Unit Queries:
    //    - Query A: places:autocomplete with RAW query + origin + tight locationBias
    //    - Query B: places:searchText with scoped query (query + area + city or query + city)
    // 2. Street / Road / POI Queries:
    //    - Query A: places:autocomplete with RAW query + origin
    //    - Query B: places:autocomplete with city-scoped query (if no external city requested)
    final futures = <Future<List<PlaceSuggestion>>>[];

    if (scoped.isHouseOrPlotQuery) {
      // Stream 1: Raw Autocomplete with tight proximity
      futures.add(_callPlacesAutocompleteApi(
        input: scoped.rawQuery,
        near: near,
        radiusMeters: scoped.radiusMeters,
        includeOrigin: true,
      ));

      // Stream 2: Scoped SearchText in parallel to catch residential quarters / unindexed plots
      futures.add(_callPlacesSearchTextApi(
        textQuery: scoped.scopedQuery,
        near: near,
        radiusMeters: scoped.radiusMeters,
      ));

      // Stream 3: If query is "House <num>" or "H.No <num>" or "Makan <num>", also search "Plot <num>"
      // in parallel, because residential lots in Pakistani towns (e.g. Satellite Town, Jhang) are primarily
      // indexed on Google Maps as "Plot <num>" rather than "House <num>".
      final houseMatch = RegExp(
        r'^(?:house|h\.?no\.?|house\s*no\.?|h#|makan)\s*[-#:]?\s*(\d+[a-z0-9/-]*)',
        caseSensitive: false,
      ).firstMatch(scoped.rawQuery);

      if (houseMatch != null) {
        final lotNum = houseMatch.group(1)!;
        final plotScopedQuery = scoped.scopedQuery.replaceFirst(
          RegExp(r'^(?:house|h\.?no\.?|house\s*no\.?|h#|makan)\s*[-#:]?\s*\d+[a-z0-9/-]*', caseSensitive: false),
          'Plot $lotNum',
        );
        futures.add(_callPlacesSearchTextApi(
          textQuery: plotScopedQuery,
          near: near,
          radiusMeters: scoped.radiusMeters,
        ));
      }
    } else {
      // General / POI / Local Road queries
      // Stream 1: Raw Autocomplete with origin
      futures.add(_callPlacesAutocompleteApi(
        input: scoped.rawQuery,
        near: near,
        radiusMeters: scoped.radiusMeters,
        includeOrigin: true,
      ));

      // Stream 2: Scoped Autocomplete if no external city is targeted
      if (scoped.isCityLocked && scoped.targetCity != null) {
        futures.add(_callPlacesAutocompleteApi(
          input: scoped.scopedQuery,
          near: near,
          radiusMeters: scoped.radiusMeters,
          includeOrigin: false,
        ));
      }
    }

    // Await parallel requests
    final resultsLists = await Future.wait(futures);
    final allCandidates = <PlaceSuggestion>[];
    for (final list in resultsLists) {
      allCandidates.addAll(list);
    }

    // Bounded Forward Geocoding fallback for unindexed house + street queries
    // (e.g., "House 19 Usmania Road" or "Plot 812 Block A") when Places API
    // yields fewer than 2 local matches.
    if (scoped.isHouseOrPlotQuery && allCandidates.length < 2) {
      final interpolated = await _forwardGeocodeAddress(
        address: scoped.scopedQuery,
        near: near,
      );
      if (interpolated.isNotEmpty) {
        allCandidates.addAll(interpolated);
      }
    }

    // If direct client API failed or yielded nothing, call backend callable fallback
    if (allCandidates.isEmpty) {
      try {
        if (Firebase.apps.isNotEmpty) {
          final resData = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
            'getAutocomplete',
            <String, dynamic>{
              'query': scoped.rawQuery,
              'currentCity': currentCity,
              'currentArea': currentArea,
              if (near != null)
                'location': {
                  'latitude': near.latitude,
                  'longitude': near.longitude,
                },
            },
            const Duration(seconds: 3),
          );

          final predictions = resData['predictions'];
          if (predictions is List) {
            allCandidates.addAll(
              predictions
                  .whereType<Map>()
                  .map(
                    (p) => PlaceSuggestion(
                      placeId: (p['placeId'] as String?) ?? '',
                      mainText: (p['mainText'] as String?) ?? '',
                      secondaryText: (p['secondaryText'] as String?) ?? '',
                    ),
                  )
                  .where((p) => p.placeId.isNotEmpty),
            );
          }
        }
      } catch (e) {
        debugPrint('[MapService] getAutocomplete callable error: $e');
      }
    }

    if (allCandidates.isEmpty) return const [];

    // Deduplicate by placeId and normalized mainText
    final seenIds = <String>{};
    final seenTexts = <String>{};
    final uniqueCandidates = <PlaceSuggestion>[];

    for (final c in allCandidates) {
      final id = c.placeId.trim();
      final textKey = '${c.mainText.toLowerCase().trim()}|${c.secondaryText.toLowerCase().trim()}';
      if (id.isNotEmpty && seenIds.contains(id)) continue;
      if (seenTexts.contains(textKey)) continue;
      if (id.isNotEmpty) seenIds.add(id);
      seenTexts.add(textKey);

      // GeoGuard Sanitization: ensure no dirty distant city (>45km away) corrupts secondary text
      String cleanSecondary = cleanSublocalityRepetitions(c.secondaryText);
      if (near != null) {
        cleanSecondary = sanitizeAddressWithGeoGuard(
          near.latitude,
          near.longitude,
          cleanSecondary,
        );
      }
      String cleanMain = cleanSublocalityRepetitions(c.mainText);
      uniqueCandidates.add(PlaceSuggestion(
        placeId: c.placeId,
        mainText: cleanMain,
        secondaryText: cleanSecondary,
        coordinates: c.coordinates,
      ));
    }

    // Tiered Re-Ranking:
    // Tier 1: Current Area / Distance < 5km (or matches currentCity explicitly)
    // Tier 2: Same City / Region < 25km
    // Tier 3: External City (pushed down unless explicitly searched)
    uniqueCandidates.sort((a, b) {
      final aFull = '${a.mainText} ${a.secondaryText}'.toLowerCase();
      final bFull = '${b.mainText} ${b.secondaryText}'.toLowerCase();

      final aHasCurrentCity = aFull.contains(effectiveCity.toLowerCase());
      final bHasCurrentCity = bFull.contains(effectiveCity.toLowerCase());

      final aHasCurrentArea = currentArea != null && currentArea.isNotEmpty && aFull.contains(currentArea.toLowerCase());
      final bHasCurrentArea = currentArea != null && currentArea.isNotEmpty && bFull.contains(currentArea.toLowerCase());

      // Priority 1: If user explicitly typed a target neighborhood/sector, that targetArea wins above everything!
      final targetArea = scoped.targetArea;
      if (targetArea != null && targetArea.isNotEmpty) {
        final targetLower = targetArea.toLowerCase();
        final aHasTargetArea = aFull.contains(targetLower);
        final bHasTargetArea = bFull.contains(targetLower);
        if (aHasTargetArea && !bHasTargetArea) return -1;
        if (!aHasTargetArea && bHasTargetArea) return 1;
      }

      // Priority 2: If user did not explicitly request an external city or different neighborhood, prioritize currentArea
      if (scoped.isCityLocked) {
        if (aHasCurrentArea && !bHasCurrentArea) return -1;
        if (!aHasCurrentArea && bHasCurrentArea) return 1;

        if (aHasCurrentCity && !bHasCurrentCity) return -1;
        if (!aHasCurrentCity && bHasCurrentCity) return 1;
      }

      // Proximity distance check when coordinates are present
      if (near != null && a.coordinates != null && b.coordinates != null) {
        final distA = GeohashUtil.distanceKm(near.latitude, near.longitude, a.coordinates!.latitude, a.coordinates!.longitude);
        final distB = GeohashUtil.distanceKm(near.latitude, near.longitude, b.coordinates!.latitude, b.coordinates!.longitude);
        return distA.compareTo(distB);
      }

      return 0;
    });

    return uniqueCandidates;
  }

  Future<List<PlaceSuggestion>> _callPlacesAutocompleteApi({
    required String input,
    required LatLng? near,
    required double radiusMeters,
    required bool includeOrigin,
  }) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2500);
      final url = Uri.parse('https://places.googleapis.com/v1/places:autocomplete');
      final req = await client.postUrl(url).timeout(const Duration(milliseconds: 2500));
      final apiKey = googleMapsApiKey;
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('X-Goog-Api-Key', apiKey);
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }

      final reqData = <String, dynamic>{
        'input': input,
        'includedRegionCodes': ['pk'],
      };
      if (near != null) {
        reqData['locationBias'] = {
          'circle': {
            'center': {'latitude': near.latitude, 'longitude': near.longitude},
            'radius': radiusMeters,
          },
        };
        if (includeOrigin) {
          reqData['origin'] = {
            'latitude': near.latitude,
            'longitude': near.longitude,
          };
        }
      }
      req.write(jsonEncode(reqData));
      final resp = await req.close().timeout(const Duration(milliseconds: 2500));
      if (resp.statusCode == 200) {
        final respBody = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(milliseconds: 2500));
        final data = jsonDecode(respBody) as Map<String, dynamic>;
        final suggestions = data['suggestions'] as List?;
        if (suggestions != null && suggestions.isNotEmpty) {
          final list = <PlaceSuggestion>[];
          for (final s in suggestions) {
            if (s is Map && s['placePrediction'] is Map) {
              final pred = s['placePrediction'] as Map;
              final rawPlaceId = (pred['placeId'] as String?) ??
                  ((pred['place'] as String?)?.replaceFirst('places/', '')) ??
                  '';
              final sf = pred['structuredFormat'] as Map?;
              final mainText = (sf?['mainText']?['text'] as String?) ??
                  (pred['text']?['text'] as String?) ??
                  '';
              var secondaryText = (sf?['secondaryText']?['text'] as String?) ?? '';
              secondaryText = secondaryText
                  .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
                  .trim();
              if (rawPlaceId.isNotEmpty && mainText.isNotEmpty) {
                list.add(
                  PlaceSuggestion(
                    placeId: rawPlaceId,
                    mainText: mainText,
                    secondaryText: secondaryText,
                  ),
                );
              }
            }
          }
          return list;
        }
      }
    } catch (e) {
      debugPrint('[MapService] _callPlacesAutocompleteApi error: $e');
    } finally {
      client?.close();
    }
    return const [];
  }

  /// Bounded forward Geocoding API lookup (`geocode/json`) for unindexed
  /// Pakistani house/plot + street queries that Places Autocomplete/SearchText miss.
  Future<List<PlaceSuggestion>> _forwardGeocodeAddress({
    required String address,
    LatLng? near,
  }) async {
    final cleanAddress = address.trim();
    if (cleanAddress.isEmpty) return const [];

    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2500);
      final apiKey = googleMapsApiKey;
      final boundsParam = near != null
          ? '&bounds=${(near.latitude - 0.15).toStringAsFixed(4)},${(near.longitude - 0.15).toStringAsFixed(4)}|${(near.latitude + 0.15).toStringAsFixed(4)},${(near.longitude + 0.15).toStringAsFixed(4)}'
          : '';
      final url = Uri.parse(
        'https://maps.googleapis.com/maps/api/geocode/json'
        '?address=${Uri.encodeComponent(cleanAddress)}'
        '&components=country:PK$boundsParam&key=$apiKey',
      );
      final req = await client.getUrl(url).timeout(const Duration(milliseconds: 2500));
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }

      final resp = await req.close().timeout(const Duration(milliseconds: 2500));
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        final data = jsonDecode(body);
        if (data is Map<String, dynamic>) {
          return parseForwardGeocodeResults(data, near: near);
        }
      }
    } catch (e) {
      debugPrint('[MapService] forwardGeocodeAddress error: $e');
    } finally {
      client?.close();
    }
    return const [];
  }

  /// Parses `geocode/json` results, accepting `ROOFTOP` or `RANGE_INTERPOLATED`
  /// street-address matches within the 45 km GeoGuard radius.
  @visibleForTesting
  List<PlaceSuggestion> parseForwardGeocodeResults(
    Map<String, dynamic> data, {
    LatLng? near,
  }) {
    final results = data['results'];
    if (results is! List) return const [];

    final out = <PlaceSuggestion>[];
    for (final raw in results.take(3)) {
      if (raw is! Map<String, dynamic>) continue;
      final geometry = raw['geometry'] as Map<String, dynamic>?;
      final locType = (geometry?['location_type'] as String?) ?? '';
      if (locType != 'ROOFTOP' && locType != 'RANGE_INTERPOLATED') continue;

      final loc = geometry?['location'] as Map<String, dynamic>?;
      final lat = (loc?['lat'] as num?)?.toDouble();
      final lng = (loc?['lng'] as num?)?.toDouble();
      if (lat == null || lng == null) continue;

      if (near != null &&
          DistanceCalculator.haversineDistance(near.latitude, near.longitude, lat, lng) > 45.0) {
        continue;
      }

      final formatted = cleanSublocalityRepetitions(
        ((raw['formatted_address'] as String?) ?? '')
            .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
            .trim(),
      );
      if (formatted.isEmpty) continue;

      final parts = formatted.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      final mainText = parts.isNotEmpty ? parts.first : formatted;
      final secondary = parts.length > 1 ? parts.sublist(1).join(', ') : '';
      final placeId = (raw['place_id'] as String?) ?? 'geo_${lat}_$lng';

      out.add(PlaceSuggestion(
        placeId: placeId,
        mainText: mainText,
        secondaryText: secondary,
        coordinates: LatLng(lat, lng),
      ));
    }
    return out;
  }

  Future<List<PlaceSuggestion>> _callPlacesSearchTextApi({
    required String textQuery,
    required LatLng? near,
    required double radiusMeters,
  }) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2500);
      final url = Uri.parse('https://places.googleapis.com/v1/places:searchText');
      final req = await client.postUrl(url).timeout(const Duration(milliseconds: 2500));
      final apiKey = googleMapsApiKey;
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('X-Goog-Api-Key', apiKey);
      req.headers.set(
        'X-Goog-FieldMask',
        'places.id,places.displayName,places.formattedAddress,places.location',
      );
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }
      final reqData = <String, dynamic>{'textQuery': textQuery};
      if (near != null) {
        reqData['locationBias'] = {
          'circle': {
            'center': {'latitude': near.latitude, 'longitude': near.longitude},
            'radius': radiusMeters,
          },
        };
      }
      req.write(jsonEncode(reqData));
      final resp = await req.close().timeout(const Duration(milliseconds: 2500));
      if (resp.statusCode == 200) {
        final respBody = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(milliseconds: 2500));
        final data = jsonDecode(respBody) as Map<String, dynamic>;
        final places = data['places'] as List?;
        if (places != null && places.isNotEmpty) {
          final list = <PlaceSuggestion>[];
          for (final p in places) {
            if (p is Map) {
              final id = (p['id'] as String?) ?? '';
              final name = (p['displayName']?['text'] as String?) ?? '';
              final formatted = ((p['formattedAddress'] as String?) ?? '')
                  .replaceAll(RegExp(r',\s*Pakistan$', caseSensitive: false), '')
                  .trim();
              final loc = p['location'] as Map?;
              final lat = (loc?['latitude'] as num?)?.toDouble();
              final lng = (loc?['longitude'] as num?)?.toDouble();
              if (name.isNotEmpty) {
                list.add(
                  PlaceSuggestion(
                    placeId: id.isNotEmpty
                        ? id
                        : (lat != null && lng != null ? 'pinned:$lat,$lng:$name' : ''),
                    mainText: name,
                    secondaryText: formatted
                        .replaceAll(name, '')
                        .replaceFirst(RegExp(r'^,\s*'), '')
                        .trim(),
                    coordinates: lat != null && lng != null ? LatLng(lat, lng) : null,
                  ),
                );
              }
            }
          }
          return list;
        }
      }
    } catch (e) {
      debugPrint('[MapService] _callPlacesSearchTextApi error: $e');
    } finally {
      client?.close();
    }
    return const [];
  }

  Future<LatLng?> resolvePlace(String placeId) async {
    // 1. Instantly resolve client-parsed pinned locations and Plus Codes
    if (placeId.startsWith('pinned:') || placeId.startsWith('plus:')) {
      final parts = placeId.split(':');
      if (parts.length >= 2) {
        final coordsPart = parts[1].split(',');
        if (coordsPart.length == 2) {
          final lat = double.tryParse(coordsPart[0]);
          final lng = double.tryParse(coordsPart[1]);
          if (lat != null && lng != null) {
            return LatLng(lat, lng);
          }
        }
      }
    }

    // 2. Direct Google Places API (New) Place Details
    HttpClient? client;
    try {
      final cleanId = placeId.replaceFirst('places/', '');
      client = HttpClient();
      client.connectionTimeout = const Duration(milliseconds: 2500);
      final url = Uri.parse('https://places.googleapis.com/v1/places/$cleanId');
      final req = await client.getUrl(url).timeout(const Duration(milliseconds: 2500));
      final apiKey = googleMapsApiKey;
      req.headers.set('X-Goog-Api-Key', apiKey);
      req.headers.set('X-Goog-FieldMask', 'location');
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }
      final resp = await req.close().timeout(const Duration(milliseconds: 2500));
      if (resp.statusCode == 200) {
        final body = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(milliseconds: 2500));
        final data = jsonDecode(body) as Map<String, dynamic>;
        final loc = data['location'] as Map?;
        final lat = (loc?['latitude'] as num?)?.toDouble();
        final lng = (loc?['longitude'] as num?)?.toDouble();
        if (lat != null && lng != null) {
          return LatLng(lat, lng);
        }
      }
    } catch (e) {
      debugPrint('[MapService] Direct Places API place details error: $e');
    } finally {
      client?.close();
    }

    // 3. Fallback: Resolve Google Place ID via Cloud Functions
    if (Firebase.apps.isNotEmpty && placeId.isNotEmpty) {
      try {
        final resData = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
          'getPlaceDetails',
          <String, dynamic>{'placeId': placeId},
        );

        final lat = (resData['lat'] as num?)?.toDouble();
        final lng = (resData['lng'] as num?)?.toDouble();
        if (lat != null && lng != null) return LatLng(lat, lng);
      } catch (e) {
        debugPrint('[MapService] resolvePlace failed: $e');
      }
    }
    return null;
  }

  Future<RoutePlan?> fetchRoute(
    LatLng origin,
    LatLng destination, {
    List<LatLng> waypoints = const [],
  }) async {
    final boundedWaypoints =
        waypoints.length > 3 ? waypoints.sublist(0, 3) : waypoints;

    // 1. First try Cloud Function with responsive 3.5s timeout
    try {
      final plan = await _fetchRouteFromCloudFunction(
        origin,
        destination,
        waypoints: boundedWaypoints,
      ).timeout(const Duration(milliseconds: 3500));
      if (plan != null &&
          plan.routes.isNotEmpty &&
          plan.routes.first.steps.isNotEmpty) {
        return RoutePlan(
          routes: _enrichRoutes(plan.routes),
          defaultIndex: plan.defaultIndex,
        );
      }
    } catch (e) {
      debugPrint('[MapService] Cloud Function route fetch error/timeout: $e');
    }

    // 2. High-precision OpenStreetMap / OSRM Road Router
    // Strictly adheres to drivable road networks, gives full road geometry without straight-line shortcuts
    try {
      debugPrint('[MapService] Querying open road network (OSRM) for road-following directions');
      final osrmPlan = await _fetchRouteFromOsrm(
        origin,
        destination,
        waypoints: boundedWaypoints,
      ).timeout(const Duration(seconds: 4));
      if (osrmPlan != null && osrmPlan.routes.isNotEmpty) {
        return RoutePlan(
          routes: _enrichRoutes(osrmPlan.routes),
          defaultIndex: osrmPlan.defaultIndex,
        );
      }
    } catch (e) {
      debugPrint('[MapService] OSRM road router error/timeout: $e');
    }

    // 3. Direct Google Routes API v2 fallback with responsive 3.5s timeout
    try {
      debugPrint('[MapService] Querying direct Google Routes API v2 for detailed directions');
      final directPlan = await _fetchRouteDirect(
        origin,
        destination,
        waypoints: boundedWaypoints,
      ).timeout(const Duration(milliseconds: 3500));
      if (directPlan != null && directPlan.routes.isNotEmpty) {
        return RoutePlan(
          routes: _enrichRoutes(directPlan.routes),
          defaultIndex: directPlan.defaultIndex,
        );
      }
    } catch (e) {
      debugPrint('[MapService] Direct Google Routes API v2 error/timeout: $e');
    }

    // 4. OFFLINE / POOR NETWORK FALLBACK: Return cardinal street-grid estimated route
    // so the app NEVER hangs, freezes, or draws diagonal cuts across buildings.
    return _generateOfflineFallbackRoute(
      origin,
      destination,
      waypoints: boundedWaypoints,
    );
  }

  /// High-precision, zero-key road routing powered by OpenStreetMap / OSRM.
  /// Guarantees that every coordinate along the path follows actual drivable streets.
  Future<RoutePlan?> _fetchRouteFromOsrm(
    LatLng origin,
    LatLng destination, {
    List<LatLng> waypoints = const [],
  }) async {
    final coordChain = [origin, ...waypoints, destination]
        .map((p) => '${p.longitude},${p.latitude}')
        .join(';');
    final allowAlternatives = waypoints.isEmpty ? 'true' : 'false';
    final endpoints = [
      'https://router.project-osrm.org/route/v1/driving/$coordChain?overview=full&geometries=polyline&steps=true&alternatives=$allowAlternatives',
      'https://routing.openstreetmap.de/routed-car/route/v1/driving/$coordChain?overview=full&geometries=polyline&steps=true&alternatives=$allowAlternatives',
    ];

    for (final endpoint in endpoints) {
      HttpClient? client;
      try {
        client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 3);
        final req = await client.getUrl(Uri.parse(endpoint)).timeout(const Duration(seconds: 3));
        req.headers.set('User-Agent', 'SwiftRideApp/1.0 (RideHailing; aliasgharinnocent@yahoo.com)');
        final resp = await req.close().timeout(const Duration(seconds: 3));
        if (resp.statusCode != 200) continue;

        final body = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 3));
        final data = jsonDecode(body) as Map<String, dynamic>;
        if (data['code'] != 'Ok') continue;

        final rawRoutes = data['routes'] as List?;
        if (rawRoutes == null || rawRoutes.isEmpty) continue;

        final routes = <RouteOption>[];
        for (var i = 0; i < rawRoutes.length; i++) {
          final r = rawRoutes[i] as Map<String, dynamic>;
          final poly = (r['geometry'] as String?) ?? '';
          final points = poly.isNotEmpty ? await PolylineService.decodePolylineAsync(poly) : <LatLng>[];
          if (points.length < 2) continue;

          final distMeters = (r['distance'] as num?)?.toDouble() ?? 0.0;
          final distKm = (distMeters / 1000.0 * 10).round() / 10.0;
          final durSec = (r['duration'] as num?)?.toDouble() ?? 0.0;
          final durMin = (durSec / 60.0 * 10).round() / 10.0;

          // Standard 2% platform fee economics
          const baseFare = 210.0;
          const kmRate = 62.0;
          const minRate = 6.0;
          const fuelRate = 22.0;
          const maintRate = 4.0;
          final fuel = (distKm * fuelRate * 10).round() / 10.0;
          final maint = (distKm * maintRate * 10).round() / 10.0;
          const tollCost = 0.0;
          final driverCost = (fuel + maint + tollCost).round() / 1.0;
          final rawFare = baseFare + distKm * kmRate + durMin * minRate;
          final riderFare = ((rawFare / 5.0).round() * 5.0).toDouble();
          final commission = ((riderFare * 0.02) * 10).round() / 10.0;
          final driverProfit =
              (riderFare - driverCost - commission).clamp(0.0, 999999.0);
          final profitPerMin =
              (driverProfit / durMin.clamp(1.0, 99999.0) * 10).round() / 10.0;

          final economics = RouteEconomics(
            fuelCost: fuel,
            maintenanceCost: maint,
            tollCost: tollCost,
            driverCost: driverCost,
            riderFare: riderFare,
            commission: commission,
            driverProfit: driverProfit,
            profitPerMin: profitPerMin,
          );

          // Extract detailed step navigation along streets and per-leg summaries
          final steps = <RouteStep>[];
          final legs = <RouteLegSummary>[];
          final rawLegs = r['legs'] as List? ?? [];
          for (var legIdx = 0; legIdx < rawLegs.length; legIdx++) {
            final leg = rawLegs[legIdx];
            final legDistKm =
                (((leg['distance'] as num?)?.toDouble() ?? 0.0) / 1000.0 * 10)
                        .round() /
                    10.0;
            final legDurMin =
                (((leg['duration'] as num?)?.toDouble() ?? 0.0) / 60.0 * 10)
                        .round() /
                    10.0;
            final legStepsList = <RouteStep>[];
            final legSteps = leg['steps'] as List? ?? [];
            for (final s in legSteps) {
              if (s is Map) {
                final sDistMeters = (s['distance'] as num?)?.round() ?? 0;
                final sDistKm = (sDistMeters / 1000.0 * 10).round() / 10.0;
                final sDurSec = (s['duration'] as num?)?.toDouble() ?? 0.0;
                final sDurMin = (sDurSec / 60.0 * 10).round() / 10.0;
                final streetName = (s['name'] as String?)?.trim() ?? '';
                final mMap = s['maneuver'] as Map? ?? {};
                final mType = (mMap['type'] as String?)?.toLowerCase() ?? '';
                final mMod = (mMap['modifier'] as String?)?.toLowerCase() ?? '';

                String maneuverCode = 'STRAIGHT';
                if (mType == 'depart') {
                  maneuverCode = 'DEPART';
                } else if (mType == 'arrive') {
                  maneuverCode = 'ARRIVE';
                } else if (mMod.contains('left')) {
                  maneuverCode = mMod.contains('slight')
                      ? 'TURN_SLIGHT_LEFT'
                      : (mMod.contains('sharp') ? 'TURN_SHARP_LEFT' : 'TURN_LEFT');
                } else if (mMod.contains('right')) {
                  maneuverCode = mMod.contains('slight')
                      ? 'TURN_SLIGHT_RIGHT'
                      : (mMod.contains('sharp') ? 'TURN_SHARP_RIGHT' : 'TURN_RIGHT');
                } else if (mMod.contains('uturn')) {
                  maneuverCode = 'U_TURN';
                } else if (mType == 'roundabout') {
                  maneuverCode = 'ROUNDABOUT';
                }

                String instruction;
                if (mType == 'depart') {
                  instruction = streetName.isNotEmpty
                      ? 'Head out on $streetName'
                      : 'Proceed toward destination';
                } else if (mType == 'arrive') {
                  instruction = 'Arrive at destination';
                } else {
                  final action = maneuverCode.replaceAll('_', ' ').toLowerCase();
                  instruction = streetName.isNotEmpty
                      ? '$action onto $streetName'
                      : action;
                }

                LatLng? startLoc;
                final locList = mMap['location'] as List?;
                if (locList != null && locList.length >= 2) {
                  final lon = (locList[0] as num).toDouble();
                  final lat = (locList[1] as num).toDouble();
                  startLoc = LatLng(lat, lon);
                }

                final parsedStep = RouteStep(
                  maneuver: maneuverCode,
                  instruction: instruction,
                  primaryInstruction: instruction,
                  secondaryInstruction: streetName.isNotEmpty ? streetName : null,
                  distanceKm: sDistKm,
                  distanceMeters: sDistMeters,
                  distanceText: MapService.formatDistance(sDistMeters.toDouble()),
                  durationMin: sDurMin,
                  durationText: '${sDurMin.ceil()} min',
                  roadName: streetName.isNotEmpty ? streetName : null,
                  roundaboutExit: RouteStep.extractRoundaboutExit(maneuverCode, instruction),
                  highwayCode: RouteStep.extractHighwayCode(instruction, streetName.isNotEmpty ? streetName : null),
                  startLocation: startLoc,
                  encodedPolyline: s['geometry'] as String?,
                );
                steps.add(parsedStep);
                legStepsList.add(parsedStep);
              }
            }
            legs.add(RouteLegSummary(
              legIndex: legIdx,
              distanceKm: legDistKm,
              durationMin: legDurMin,
              staticDurationMin: legDurMin,
              trafficLevel: 'NORMAL',
              steps: legStepsList,
            ));
          }

          final summary = steps.isNotEmpty && steps.first.roadName != null
              ? 'Via ${steps.first.roadName}'
              : 'Via city road network';

          routes.add(
            RouteOption(
              id: 'osrm_route_$i',
              polylinePoints: points,
              distanceKm: distKm,
              durationMin: durMin,
              staticDurationMin: durMin,
              summary: summary,
              labels: i == 0 ? ['FASTEST', 'ROAD_NAV'] : ['ALTERNATIVE'],
              trafficLevel: 'NORMAL',
              trafficIntervals: const [],
              steps: steps,
              legs: legs,
              economics: economics,
            ),
          );
        }

        if (routes.isNotEmpty) {
          debugPrint('[MapService] Successfully retrieved ${routes.length} road-only routes from OSRM');
          return RoutePlan(routes: routes, defaultIndex: 0);
        }
      } catch (e) {
        debugPrint('[MapService] OSRM router query error for $endpoint: $e');
      } finally {
        client?.close();
      }
    }
    return null;
  }

  RoutePlan _generateOfflineFallbackRoute(
    LatLng origin,
    LatLng destination, {
    List<LatLng> waypoints = const [],
  }) {
    final chain = [origin, ...waypoints, destination];
    double distKm = 0.0;
    double durMin = 0.0;
    final gridPoints = <LatLng>[origin];
    final legs = <RouteLegSummary>[];
    final steps = <RouteStep>[];

    for (var i = 0; i < chain.length - 1; i++) {
      final a = chain[i];
      final b = chain[i + 1];
      final legDistKm = DistanceCalculator.estimatedDrivingDistance(
        a.latitude,
        a.longitude,
        b.latitude,
        b.longitude,
      );
      final legDurMin = DistanceCalculator.estimatedDurationMinutes(legDistKm);
      distKm += legDistKm;
      durMin += legDurMin;

      final dLat = b.latitude - a.latitude;
      final dLng = b.longitude - a.longitude;
      gridPoints.addAll([
        LatLng(a.latitude + dLat * 0.35, a.longitude),
        LatLng(a.latitude + dLat * 0.5, a.longitude + dLng * 0.5),
        LatLng(a.latitude + dLat * 0.65, b.longitude),
        b,
      ]);

      final legStep = RouteStep(
        maneuver: 'STRAIGHT',
        instruction: i < chain.length - 2
            ? 'Proceed toward Stop ${i + 1} along street network'
            : 'Proceed toward destination along street network',
        primaryInstruction: i < chain.length - 2
            ? 'Proceed toward Stop ${i + 1}'
            : 'Proceed toward destination along street network',
        secondaryInstruction: 'Estimated ${legDistKm.toStringAsFixed(1)} km',
        distanceKm: legDistKm,
        distanceMeters: (legDistKm * 1000).round(),
        distanceText: MapService.formatDistance(legDistKm * 1000.0),
        durationMin: legDurMin,
        durationText: '${legDurMin.round()} mins',
        startLocation: a,
        isToll: false,
      );
      steps.add(legStep);
      legs.add(RouteLegSummary(
        legIndex: i,
        distanceKm: (legDistKm * 10).round() / 10.0,
        durationMin: (legDurMin * 10).round() / 10.0,
        staticDurationMin: (legDurMin * 10).round() / 10.0,
        trafficLevel: 'NORMAL',
        steps: [legStep],
      ));
    }
    distKm = (distKm * 10).round() / 10.0;
    durMin = (durMin * 10).round() / 10.0;

    const baseFare = 210.0;
    const kmRate = 62.0;
    const minRate = 6.0;
    const fuelRate = 22.0;
    const maintRate = 4.0;
    final fuel = (distKm * fuelRate * 10).round() / 10.0;
    final maint = (distKm * maintRate * 10).round() / 10.0;
    const tollCost = 0.0;
    final driverCost = (fuel + maint + tollCost).round() / 1.0;
    final rawFare = baseFare + distKm * kmRate + durMin * minRate;
    final riderFare = ((rawFare / 5.0).round() * 5.0).toDouble();
    final commission = ((riderFare * 0.02) * 10).round() / 10.0;
    final driverProfit =
        (riderFare - driverCost - commission).clamp(0.0, 999999.0);
    final profitPerMin =
        (driverProfit / durMin.clamp(1.0, 99999.0) * 10).round() / 10.0;

    final economics = RouteEconomics(
      fuelCost: fuel,
      maintenanceCost: maint,
      tollCost: tollCost,
      driverCost: driverCost,
      riderFare: riderFare,
      commission: commission,
      driverProfit: driverProfit,
      profitPerMin: profitPerMin,
    );

    final route = RouteOption(
      id: 'offline_fallback_route',
      polylinePoints: gridPoints,
      distanceKm: distKm,
      durationMin: durMin,
      staticDurationMin: durMin,
      summary: waypoints.isEmpty
          ? 'Estimated street route'
          : 'Estimated ${waypoints.length}-stop street route',
      labels: ['ESTIMATED'],
      trafficLevel: 'NORMAL',
      trafficIntervals: const [],
      steps: steps,
      legs: legs,
      economics: economics,
      isEstimated: true,
    );

    return RoutePlan(routes: [route], defaultIndex: 0);
  }

  Future<RoutePlan?> _fetchRouteFromCloudFunction(
    LatLng origin,
    LatLng destination, {
    List<LatLng> waypoints = const [],
  }) async {
    if (Firebase.apps.isEmpty) return null;

    try {
      final data = await CloudFunctionsClient.instance.call<Map<dynamic, dynamic>>(
        'getRoute',
        {
          'origin': {
            'latitude': origin.latitude,
            'longitude': origin.longitude,
          },
          'destination': {
            'latitude': destination.latitude,
            'longitude': destination.longitude,
          },
          if (waypoints.isNotEmpty)
            'intermediates': waypoints
                .map((w) => {
                      'latitude': w.latitude,
                      'longitude': w.longitude,
                    })
                .toList(),
          'vehicleType': 'CAR',
          'commissionRate': AppConstants.commissionRateYear1,
        },
        const Duration(seconds: 4),
      );

      final rawRoutes = data['routes'];
      final defaultIndex = (data['defaultRouteIndex'] as num?)?.toInt() ?? 0;

      if (rawRoutes is List) {
        final routes = <RouteOption>[];
        for (final item in rawRoutes) {
          if (item is Map) {
            final encoded = (item['encodedPolyline'] as String?) ?? '';
            final points = encoded.isNotEmpty
                ? await PolylineService.decodePolylineAsync(encoded)
                : <LatLng>[];
            if (points.length >= 2) {
              routes.add(RouteOption.fromJson(item, points));
            }
          }
        }

        return RoutePlan(
          routes: routes,
          defaultIndex: (defaultIndex >= 0 && defaultIndex < routes.length)
              ? defaultIndex
              : 0,
        );
      }
      return const RoutePlan(routes: [], defaultIndex: 0);
    } catch (e) {
      debugPrint('[MapService._fetchRouteFromCloudFunction] failed: $e');
      return null;
    }
  }

  Future<RoutePlan?> _fetchRouteDirect(
    LatLng origin,
    LatLng destination, {
    List<LatLng> waypoints = const [],
  }) async {
    HttpClient? client;
    try {
      client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 4);
      final url = Uri.parse(
        'https://routes.googleapis.com/directions/v2:computeRoutes',
      );
      final req = await client.postUrl(url).timeout(const Duration(seconds: 4));

      final apiKey = googleMapsApiKey;
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('X-Goog-Api-Key', apiKey);
      if (Platform.isIOS) {
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');
      } else if (Platform.isAndroid) {
        req.headers.set('X-Android-Package', 'com.dartnexuslab.swiftride');
      }
      req.headers.set(
        'X-Goog-FieldMask',
        'routes.travelAdvisory.tollInfo,'
        'routes.description,'
        'routes.duration,'
        'routes.staticDuration,'
        'routes.distanceMeters,'
        'routes.polyline.encodedPolyline,'
        'routes.legs.travelAdvisory.speedReadingIntervals,'
        'routes.legs.steps.distanceMeters,'
        'routes.legs.steps.staticDuration,'
        'routes.legs.steps.polyline.encodedPolyline,'
        'routes.legs.steps.startLocation,'
        'routes.legs.steps.endLocation,'
        'routes.legs.steps.navigationInstruction,'
        'routes.legs.steps.localizedValues',
      );

      final body = jsonEncode({
        'origin': {
          'location': {
            'latLng': {
              'latitude': origin.latitude,
              'longitude': origin.longitude,
            },
          },
        },
        'destination': {
          'location': {
            'latLng': {
              'latitude': destination.latitude,
              'longitude': destination.longitude,
            },
          },
        },
        if (waypoints.isNotEmpty)
          'intermediates': waypoints
              .map((w) => {
                    'location': {
                      'latLng': {
                        'latitude': w.latitude,
                        'longitude': w.longitude,
                      },
                    },
                  })
              .toList(),
        'travelMode': 'DRIVE',
        'routingPreference': 'TRAFFIC_AWARE_OPTIMAL',
        if (waypoints.isEmpty) 'computeAlternativeRoutes': true,
      });

      req.write(body);
      final resp = await req.close().timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) {
        final errText = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
        debugPrint('[MapService._fetchRouteDirect] status=${resp.statusCode}: $errText');
        return null;
      }

      final jsonStr = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 4));
      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      final rawRoutes = data['routes'];
      if (rawRoutes is! List || rawRoutes.isEmpty) return null;

      final routes = <RouteOption>[];
      for (var i = 0; i < rawRoutes.length; i++) {
        final r = rawRoutes[i] as Map<String, dynamic>;
        final poly = r['polyline']?['encodedPolyline'] as String? ?? '';
        final points = poly.isNotEmpty ? await PolylineService.decodePolylineAsync(poly) : <LatLng>[];
        if (points.length < 2) continue;

        final distMeters = (r['distanceMeters'] as num?)?.toDouble() ?? 0.0;
        final distKm = (distMeters / 1000.0 * 10).round() / 10.0;
        final durSec = int.tryParse(
              (r['duration'] as String? ?? '').replaceAll('s', ''),
            ) ??
            0;
        final staticDurSec = int.tryParse(
              (r['staticDuration'] as String? ?? '').replaceAll('s', ''),
            ) ??
            durSec;
        final durMin = (durSec / 60.0).round().toDouble().clamp(1.0, 99999.0);
        final staticDurMin =
            (staticDurSec / 60.0).round().toDouble().clamp(1.0, 99999.0);

        // Toll
        var tollCost = 0.0;
        final estPrices =
            r['travelAdvisory']?['tollInfo']?['estimatedPrice'] as List?;
        if (estPrices != null) {
          for (final p in estPrices) {
            final u = (p['units'] as num?)?.toDouble() ?? 0.0;
            final n = (p['nanos'] as num?)?.toDouble() ?? 0.0;
            tollCost += u + n / 1e9;
          }
        }

        // Economics calibrated to realistic local market rates & 2% platform commission
        const baseFare = 210.0;
        const kmRate = 62.0;
        const minRate = 6.0;
        const fuelRate = 22.0;
        const maintRate = 4.0;
        final fuel = (distKm * fuelRate * 10).round() / 10.0;
        final maint = (distKm * maintRate * 10).round() / 10.0;
        final driverCost = (fuel + maint + tollCost).round() / 1.0;
        final rawFare = baseFare + distKm * kmRate + durMin * minRate;
        final riderFare = ((rawFare / 5.0).round() * 5.0).toDouble();
        final commission = ((riderFare * 0.02) * 10).round() / 10.0;
        final driverProfit =
            (riderFare - driverCost - commission).clamp(0.0, 999999.0);
        final profitPerMin =
            (driverProfit / durMin.clamp(1.0, 99999.0) * 10).round() / 10.0;

        final economics = RouteEconomics(
          fuelCost: fuel,
          maintenanceCost: maint,
          tollCost: tollCost,
          driverCost: driverCost,
          riderFare: riderFare,
          commission: commission,
          driverProfit: driverProfit,
          profitPerMin: profitPerMin,
        );

        // Speed intervals
        final rawIntervals =
            r['legs']?[0]?['travelAdvisory']?['speedReadingIntervals'] ??
            r['travelAdvisory']?['speedReadingIntervals'];
        final intervals = TrafficInterval.listFrom(rawIntervals);
        final trafficLevel = intervals.any((i) => i.isJam)
            ? 'HEAVY'
            : intervals.any((i) => i.isSlow)
                ? 'MODERATE'
                : 'NORMAL';

        // Steps & Legs
        final steps = <RouteStep>[];
        final legs = <RouteLegSummary>[];
        final rawLegs = r['legs'] as List? ?? [];
        for (var legIdx = 0; legIdx < rawLegs.length; legIdx++) {
          final leg = rawLegs[legIdx];
          final legStepsList = <RouteStep>[];
          final legSteps = leg['steps'] as List? ?? [];
          double legDistKm = 0.0;
          double legDurMin = 0.0;
          for (final s in legSteps) {
            if (s is Map) {
              final parsed = RouteStep.fromJson(s);
              steps.add(parsed);
              legStepsList.add(parsed);
              legDistKm += parsed.distanceKm;
              legDurMin += parsed.durationMin;
            }
          }
          final legIntervals = TrafficInterval.listFrom(
            leg['travelAdvisory']?['speedReadingIntervals'],
          );
          final legTraffic = legIntervals.any((iv) => iv.isJam)
              ? 'HEAVY'
              : legIntervals.any((iv) => iv.isSlow)
                  ? 'MODERATE'
                  : trafficLevel;
          legs.add(RouteLegSummary(
            legIndex: legIdx,
            distanceKm: (legDistKm * 10).round() / 10.0,
            durationMin: (legDurMin * 10).round() / 10.0,
            staticDurationMin: (legDurMin * 10).round() / 10.0,
            trafficLevel: legTraffic,
            steps: legStepsList,
          ));
        }

        routes.add(
          RouteOption(
            id: 'direct_route_$i',
            polylinePoints: points,
            distanceKm: distKm,
            durationMin: durMin,
            staticDurationMin: staticDurMin,
            summary: (r['description'] as String?) ?? '',
            labels: i == 0 ? ['FASTEST'] : ['ALTERNATIVE'],
            trafficLevel: trafficLevel,
            trafficIntervals: intervals,
            steps: steps,
            legs: legs,
            economics: economics,
          ),
        );
      }

      return RoutePlan(routes: routes, defaultIndex: 0);
    } catch (e) {
      debugPrint('[MapService._fetchRouteDirect] error: $e');
      return null;
    } finally {
      client?.close();
    }
  }

  List<RouteOption> _enrichRoutes(List<RouteOption> routes) {
    return routes.map((route) {
      final enrichedSteps = _decomposeLongSteps(route.steps);
      return RouteOption(
        id: route.id,
        polylinePoints: route.polylinePoints,
        distanceKm: route.distanceKm,
        durationMin: route.durationMin,
        staticDurationMin: route.staticDurationMin,
        summary: route.summary,
        labels: route.labels,
        trafficLevel: route.trafficLevel,
        trafficIntervals: route.trafficIntervals,
        steps: enrichedSteps,
        legs: route.legs,
        economics: route.economics,
        isEstimated: route.isEstimated,
      );
    }).toList();
  }

  List<RouteStep> _decomposeLongSteps(List<RouteStep> originalSteps) {
    if (originalSteps.isEmpty) return originalSteps;
    final result = <RouteStep>[];

    for (final step in originalSteps) {
      // If a single highway step exceeds 25 km, create sub-milestones
      if (step.distanceKm > 25.0 && step.stepPoints.length >= 10) {
        result.add(step);

        final points = step.stepPoints;
        final totalDist = step.distanceKm;
        final totalDur = step.durationMin;
        final segmentsCount = (totalDist / 25.0).floor().clamp(1, 8);
        final segmentDist = totalDist / (segmentsCount + 1);
        final segmentDur = totalDur / (segmentsCount + 1);

        for (var k = 1; k <= segmentsCount; k++) {
          final sampleIdx = ((points.length - 1) * (k / (segmentsCount + 1))).round();
          final loc = points[sampleIdx];
          final completedKm = (segmentDist * k).toStringAsFixed(0);
          final remainingKm = (totalDist - segmentDist * k).toStringAsFixed(0);

          final road = step.roadName ?? 'expressway/motorway';
          result.add(
            RouteStep(
              maneuver: 'STRAIGHT',
              instruction: 'Continue on $road past intermediate interchanges ($remainingKm km remaining)',
              primaryInstruction: 'Continue on $road ($remainingKm km remaining)',
              secondaryInstruction: 'Stay in lane · Milestone reached at $completedKm km',
              distanceKm: segmentDist,
              distanceMeters: (segmentDist * 1000).round(),
              distanceText: MapService.formatDistance(segmentDist * 1000.0),
              durationMin: segmentDur,
              durationText: '${segmentDur.round()} mins',
              roadName: step.roadName,
              startLocation: loc,
              isToll: step.isToll,
            ),
          );
        }
      } else {
        result.add(step);
      }
    }

    return result;
  }

  List<LatLng> decodePolyline(String encoded) {
    return PolylineService.decodePolyline(encoded);
  }

  String encodePolyline(List<LatLng> points) {
    return PolylineService.encodePolyline(points);
  }
}
