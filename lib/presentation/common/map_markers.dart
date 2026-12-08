import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import '../../services/native_map_service.dart';

import 'map_marker_icons.dart';

/// Helper methods for producing consistent markers across Rider & Driver screens.
///
/// Uses the custom vector glyphs from [MapMarkerIcons] when they have been
/// rendered, and falls back to the stock Google pins otherwise so a rendering
/// failure degrades rather than blanking the map.
class MapMarkers {
  static BitmapDescriptor? customOriginDot;
  static final Map<int, BitmapDescriptor> _transitStopIcons = {};

  /// Ensures numbered transit stop badge icons (1..3) are rendered.
  static Future<void> ensureTransitStopIcon(int stopNumber, {bool completed = false}) async {
    final key = completed ? stopNumber + 100 : stopNumber;
    if (_transitStopIcons.containsKey(key)) return;
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const size = 64.0;
      const center = Offset(size / 2, size / 2);
      canvas.drawCircle(center, 27.0, Paint()..color = const Color(0x33000000));
      canvas.drawCircle(center, 25.0, Paint()..color = Colors.white);
      canvas.drawCircle(
        center,
        20.0,
        Paint()..color = completed ? const Color(0xFF10B981) : const Color(0xFFF59E0B),
      );
      final tp = TextPainter(
        text: TextSpan(
          text: '$stopNumber',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 22,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
      final picture = recorder.endRecording();
      final img = await picture.toImage(size.toInt(), size.toInt());
      final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
      if (byteData != null) {
        _transitStopIcons[key] = BitmapDescriptor.bytes(byteData.buffer.asUint8List());
      }
    } catch (_) {}
  }

  /// Transit stop marker (1, 2, 3) rendered below the live GPS user puck.
  static Marker transitStop(
    LatLng pos, {
    required int stopNumber,
    String? id,
    String? address,
    bool completed = false,
    int zIndexInt = 75,
  }) {
    final key = completed ? stopNumber + 100 : stopNumber;
    return Marker(
      markerId: MarkerId(id ?? 'transit_stop_$stopNumber'),
      position: pos,
      icon: _transitStopIcons[key] ??
          BitmapDescriptor.defaultMarkerWithHue(
            completed ? BitmapDescriptor.hueGreen : BitmapDescriptor.hueOrange,
          ),
      anchor: const Offset(0.5, 0.5),
      zIndexInt: zIndexInt,
      infoWindow: InfoWindow(
        title: 'Stop $stopNumber',
        snippet: address,
      ),
    );
  }

  /// Ensures custom origin dot glyph is generated.
  static Future<void> ensureOriginDot() async {
    if (customOriginDot != null) return;
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      const size = 56.0;
      const c = Offset(size / 2, size / 2);
      // Soft shadow
      canvas.drawCircle(c, 24.0, Paint()..color = const Color(0x33000000));
      // Outer crisp white ring
      canvas.drawCircle(c, 22.0, Paint()..color = Colors.white);
      // Inner bold dark navy disc
      canvas.drawCircle(c, 16.0, Paint()..color = const Color(0xFF0F172A));
      // Center solid core
      canvas.drawCircle(c, 7.0, Paint()..color = Colors.white);
      final picture = recorder.endRecording();
      final img = await picture.toImage(size.toInt(), size.toInt());
      final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
      if (byteData != null) {
        customOriginDot = BitmapDescriptor.bytes(byteData.buffer.asUint8List());
      }
    } catch (_) {}
  }

  /// Origin: Google-style prominent start circle.
  static Marker originDot(
    LatLng pos, {
    String id = 'route_origin',
    int zIndexInt = 4,
  }) =>
      Marker(
        markerId: MarkerId(id),
        position: pos,
        icon: customOriginDot ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueCyan),
        anchor: const Offset(0.5, 0.5),
        zIndexInt: zIndexInt,
        infoWindow: const InfoWindow(title: 'Pickup'),
      );

  /// Pickup: green disc with a white ring.
  static Marker pickup(
    LatLng pos, {
    String id = 'pickup',
    int zIndexInt = 0,
  }) =>
      Marker(
        markerId: MarkerId(id),
        position: pos,
        icon: MapMarkerIcons.pickup ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
        anchor: const Offset(0.5, 0.5),
        zIndexInt: zIndexInt,
        infoWindow: const InfoWindow(title: 'Pickup'),
      );

  /// Dropoff: classic Google Maps red teardrop pin.
  static Marker dropoff(
    LatLng pos, {
    String id = 'dropoff',
    int zIndexInt = 5,
  }) =>
      Marker(
        markerId: MarkerId(id),
        position: pos,
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
        anchor: const Offset(0.5, 1.0),
        zIndexInt: zIndexInt,
        infoWindow: const InfoWindow(title: 'Destination'),
      );

  /// Driver vehicle, rotated to its heading.
  ///
  /// [flat] keeps the glyph pinned to the map plane so rotating it reads as the
  /// car turning, rather than a billboard spinning in place.
  static Marker driver({
    required String driverId,
    required LatLng pos,
    required double heading,
    BitmapDescriptor? customIcon,
    int zIndexInt = 2,
  }) =>
      Marker(
        markerId: MarkerId('driver_$driverId'),
        position: pos,
        rotation: heading,
        flat: true,
        anchor: const Offset(0.5, 0.5),
        zIndexInt: zIndexInt,
        icon: customIcon ??
            MapMarkerIcons.car ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
        infoWindow: const InfoWindow(title: 'Your driver'),
      );

  /// Rider's own position with a heading cone, replacing the stock blue dot so
  /// the direction of travel is visible.
  static Marker locationPuck({
    required LatLng pos,
    required double heading,
    String id = 'location_puck',
    int zIndexInt = 3,
  }) =>
      Marker(
        markerId: MarkerId(id),
        position: pos,
        rotation: heading,
        flat: true,
        anchor: const Offset(0.5, 0.5),
        zIndexInt: zIndexInt,
        icon: MapMarkerIcons.puck ??
            BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueBlue),
        infoWindow: const InfoWindow(title: 'You are here'),
      );
}
