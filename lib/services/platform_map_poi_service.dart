import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'native_map_service.dart';

/// Platform abstraction for Google Maps POI tap parsing and attribution padding.
abstract class PlatformMapPoiService {
  const PlatformMapPoiService();

  /// Parses an incoming `"onPoiTap"` MethodChannel payload into a [MapPoi].
  MapPoi? parsePoiEvent(dynamic arguments);

  /// Applies viewport padding so the Google attribution logo remains unobstructed
  /// above bottom sheets and `ReservedBottomAdBar`.
  Future<void> applyViewportPadding(MethodChannel channel, EdgeInsets padding);
}
