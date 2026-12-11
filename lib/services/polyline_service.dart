import 'package:flutter/foundation.dart';
import 'native_map_service.dart';

List<LatLng> _decodePolylineIsolate(String encoded) =>
    PolylineService.decodePolyline(encoded);

/// In-house zero-dependency Google Polyline Algorithm implementation.
/// Encodes and decodes coordinates to/from Google's encoded polyline format.
class PolylineService {
  const PolylineService._();

  /// Decodes an encoded polyline string into a list of [LatLng] points.
  static List<LatLng> decodePolyline(String encoded) {
    final poly = <LatLng>[];
    int index = 0;
    final len = encoded.length;
    int lat = 0;
    int lng = 0;

    while (index < len) {
      int b;
      int shift = 0;
      int result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dlat = (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      lat += dlat;

      shift = 0;
      result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dlng = (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      lng += dlng;

      poly.add(LatLng(lat / 1e5, lng / 1e5));
    }

    return poly;
  }

  /// Decodes an encoded polyline string, offloading to a background isolate via
  /// [compute] when [encoded] exceeds 600 characters (~300+ vertices) so
  /// budget quad-core CPUs never drop frames during route previews.
  static Future<List<LatLng>> decodePolylineAsync(String encoded) {
    if (encoded.length <= 600) {
      return Future.value(decodePolyline(encoded));
    }
    return compute(_decodePolylineIsolate, encoded);
  }

  /// Encodes a list of [LatLng] points into a compressed polyline string.
  static String encodePolyline(List<LatLng> points) {
    final buffer = StringBuffer();
    int lastLat = 0;
    int lastLng = 0;

    for (final point in points) {
      final lat = (point.latitude * 1e5).round();
      final lng = (point.longitude * 1e5).round();

      _encodeValue(lat - lastLat, buffer);
      _encodeValue(lng - lastLng, buffer);

      lastLat = lat;
      lastLng = lng;
    }

    return buffer.toString();
  }

  static void _encodeValue(int value, StringBuffer buffer) {
    int v = value < 0 ? ~(value << 1) : (value << 1);
    while (v >= 0x20) {
      buffer.writeCharCode((0x20 | (v & 0x1f)) + 63);
      v >>= 5;
    }
    buffer.writeCharCode(v + 63);
  }
}
