import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'native_map_service.dart';
import 'platform_map_poi_service.dart';

/// iOS implementation of [PlatformMapPoiService].
///
/// Dispatches logical-point (`CGFloat`) insets over [MethodChannel] to
/// `IosMapPoiService.swift`.
class IosMapPoiService extends PlatformMapPoiService {
  const IosMapPoiService();

  @override
  MapPoi? parsePoiEvent(dynamic arguments) => MapPoi.fromMap(arguments);

  @override
  Future<void> applyViewportPadding(
    MethodChannel channel,
    EdgeInsets padding,
  ) async {
    try {
      await channel.invokeMethod('setPadding', {
        'top': padding.top,
        'left': padding.left,
        'bottom': padding.bottom,
        'right': padding.right,
      });
    } catch (e) {
      debugPrint('[IosMapPoiService] setPadding failed: $e');
    }
  }
}
