import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../services/native_map_service.dart';

export '../../services/native_map_service.dart';

/// Native PlatformView embedding our custom Kotlin NativeMapView on Android
/// and Swift NativeMapView on iOS.
class NativePlatformMap extends StatefulWidget {
  final LatLng initialCenter;
  final double initialZoom;
  final bool darkMode;
  final bool showTraffic;
  final String? mapStyle;
  final Set<Marker> markers;
  final Set<Polyline> polylines;
  final ValueChanged<LatLng>? onMapTap;
  final ValueChanged<MapPoi>? onPoiTap;
  final ValueChanged<LatLng>? onCameraIdle;
  final ValueChanged<LatLng>? onCameraMove;
  final ValueChanged<NativeMapController>? onMapCreated;
  final VoidCallback? onMapReady;

  const NativePlatformMap({
    super.key,
    required this.initialCenter,
    this.initialZoom = 15.0,
    this.darkMode = false,
    this.showTraffic = false,
    this.mapStyle,
    this.markers = const {},
    this.polylines = const {},
    this.onMapTap,
    this.onPoiTap,
    this.onCameraIdle,
    this.onCameraMove,
    this.onMapCreated,
    this.onMapReady,
  });

  @override
  State<NativePlatformMap> createState() => _NativePlatformMapState();
}

class _NativePlatformMapState extends State<NativePlatformMap> with WidgetsBindingObserver {
  NativeMapController? _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    RuntimeDeviceProfiler.instance.addListener(_onProfilerChanged);
  }

  void _onProfilerChanged() {
    final ctrl = _controller;
    if (ctrl == null) return;
    final profiler = RuntimeDeviceProfiler.instance;
    ctrl.setBuildingsEnabled(profiler.enable3dMapBuildings);
    if (widget.polylines.isNotEmpty) {
      ctrl.setPolylines(widget.polylines);
    }
  }

  @override
  void dispose() {
    RuntimeDeviceProfiler.instance.removeListener(_onProfilerChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_controller == null) return;
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _controller!.onPause();
    } else if (state == AppLifecycleState.resumed) {
      _controller!.onResume();
    }
  }

  Map<String, dynamic> get _creationParams => {
        'initialLat': widget.initialCenter.latitude,
        'initialLng': widget.initialCenter.longitude,
        'initialZoom': widget.initialZoom,
        'darkMode': widget.darkMode,
        'showTraffic': widget.showTraffic,
        'enable3dBuildings':
            RuntimeDeviceProfiler.instance.enable3dMapBuildings,
        if (widget.mapStyle != null) 'mapStyle': widget.mapStyle,
      };

  void _onPlatformViewCreated(int viewId) {
    final ctrl = NativeMapController(viewId, onPoiTap: widget.onPoiTap);
    _controller = ctrl;

    MethodChannel('com.swiftride.app/native_map_view_$viewId')
        .setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onMapReady':
          widget.onMapReady?.call();
          if (widget.markers.isNotEmpty) {
            ctrl.setMarkers(widget.markers);
          }
          if (widget.polylines.isNotEmpty) {
            ctrl.setPolylines(widget.polylines);
          }
          break;
        case 'onMapTap':
          final lat = ((call.arguments as Map)['latitude'] as num?)?.toDouble();
          final lng = ((call.arguments as Map)['longitude'] as num?)?.toDouble();
          if (lat != null && lng != null) {
            widget.onMapTap?.call(LatLng(lat, lng));
          }
          break;
        case 'onPoiTap':
          ctrl.handleMethodCall(call);
          break;
        case 'onCameraIdle':
          final lat = ((call.arguments as Map)['latitude'] as num?)?.toDouble();
          final lng = ((call.arguments as Map)['longitude'] as num?)?.toDouble();
          if (lat != null && lng != null) {
            widget.onCameraIdle?.call(LatLng(lat, lng));
          }
          break;
        case 'onCameraMove':
          final lat = ((call.arguments as Map)['latitude'] as num?)?.toDouble();
          final lng = ((call.arguments as Map)['longitude'] as num?)?.toDouble();
          if (lat != null && lng != null) {
            widget.onCameraMove?.call(LatLng(lat, lng));
          }
          break;
      }
    });

    widget.onMapCreated?.call(ctrl);
  }

  @override
  void didUpdateWidget(NativePlatformMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_controller != null) {
      if (!setEquals(oldWidget.markers, widget.markers)) {
        _controller!.setMarkers(widget.markers);
      }
      if (!setEquals(oldWidget.polylines, widget.polylines)) {
        _controller!.setPolylines(widget.polylines);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    const viewType = 'com.swiftride.app/native_map_view';

    if (defaultTargetPlatform == TargetPlatform.android) {
      return PlatformViewLink(
        viewType: viewType,
        surfaceFactory: (context, controller) {
          return AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.opaque,
          );
        },
        onCreatePlatformView: (params) {
          return PlatformViewsService.initSurfaceAndroidView(
            id: params.id,
            viewType: viewType,
            layoutDirection: TextDirection.ltr,
            creationParams: _creationParams,
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
            ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
            ..addOnPlatformViewCreatedListener(_onPlatformViewCreated)
            ..create();
        },
      );
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      return UiKitView(
        viewType: viewType,
        creationParams: _creationParams,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onPlatformViewCreated,
      );
    } else {
      return const Center(child: Text('Map View'));
    }
  }
}
