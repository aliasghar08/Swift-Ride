import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'native_map_service.dart';
import 'platform_map_poi_service.dart';

/// Android implementation of [PlatformMapPoiService].
///
/// Dispatches logical-pixel (`dp`) insets over [MethodChannel] to
/// `AndroidMapPoiService.kt`, which scales them by `displayMetrics.density`.
class AndroidMapPoiService extends PlatformMapPoiService {
  const AndroidMapPoiService();

  @override
  MapPoi? parsePoiEvent(dynamic arguments) => MapPoi.fromMap(arguments);

  @override
  Future<void> applyViewportPadding(
    MethodChannel channel,
    EdgeInsets padding,
  ) async {
    try {
      await channel.invokeMethod('setPadding', {
        'left': padding.left,
        'top': padding.top,
        'right': padding.right,
        'bottom': padding.bottom,
      });
    } catch (e) {
      debugPrint('[AndroidMapPoiService] setPadding failed: $e');
    }
  }
}
