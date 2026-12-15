import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../../services/native/native_channel_constants.dart';

enum DevicePerformanceTier { ultra, balanced, survival }

class DeviceHealthSnapshot {
  final int totalRamBytes;
  final int availRamBytes;
  final bool isLowRamDevice;
  final int cpuCores;
  final int sdkInt;
  final String manufacturer;
  final String model;
  final bool isPowerSaveMode;
  final int thermalStatus;
  final String? event;
  final int? trimLevel;

  const DeviceHealthSnapshot({
    this.totalRamBytes = 0,
    this.availRamBytes = 0,
    this.isLowRamDevice = false,
    this.cpuCores = 8,
    this.sdkInt = 0,
    this.manufacturer = '',
    this.model = '',
    this.isPowerSaveMode = false,
    this.thermalStatus = 0,
    this.event,
    this.trimLevel,
  });

  factory DeviceHealthSnapshot.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return const DeviceHealthSnapshot();
    return DeviceHealthSnapshot(
      totalRamBytes: (map['totalRamBytes'] as num?)?.toInt() ?? 0,
      availRamBytes: (map['availRamBytes'] as num?)?.toInt() ?? 0,
      isLowRamDevice: (map['isLowRamDevice'] as bool?) ?? false,
      cpuCores: (map['cpuCores'] as num?)?.toInt() ?? 8,
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      manufacturer:
          (map['manufacturer'] as String?)?.toLowerCase().trim() ?? '',
      model: (map['model'] as String?) ?? '',
      isPowerSaveMode: (map['isPowerSaveMode'] as bool?) ?? false,
      thermalStatus: (map['thermalStatus'] as num?)?.toInt() ?? 0,
      event: map['event'] as String?,
      trimLevel: (map['trimLevel'] as num?)?.toInt(),
    );
  }
}

/// Self-adapting runtime hardware & condition profiler.
///
/// Combines one-time hardware specs (RAM, CPU cores, `isLowRamDevice`) with
/// continuous live conditions (free RAM, `onTrimMemory`, Battery Saver,
/// thermal throttling, and rolling frame timings) to select `ultra`, `balanced`,
/// or `survival` tier and expose derived feature flags.
class RuntimeDeviceProfiler extends ChangeNotifier with WidgetsBindingObserver {
  RuntimeDeviceProfiler._internal();
  static final RuntimeDeviceProfiler instance =
      RuntimeDeviceProfiler._internal();
  factory RuntimeDeviceProfiler() => instance;

  static const MethodChannel _methodChannel = MethodChannel(
    NativeChannelConstants.deviceHealthMethodChannel,
  );
  static const EventChannel _eventChannel = EventChannel(
    NativeChannelConstants.deviceHealthEventChannel,
  );

  static const int _threeGbBytes = 3221225472; // 3 GiB
  static const int _fourPointTwoGbBytes = 4500000000;
  static const int _lowAvailRamBytes = 450000000; // 450 MB
  static const int _frameWindowSize = 30;
  static const double _jankThresholdMs = 32.0;

  bool _initialized = false;
  bool _timingsCallbackRegistered = false;
  DeviceHealthSnapshot _snapshot = const DeviceHealthSnapshot();
  DevicePerformanceTier _tier = DevicePerformanceTier.ultra;
  bool _hasMemoryPressure = false;
  bool _isFrameJankDetected = false;
  final ListQueue<double> _recentFrameMs = ListQueue<double>(_frameWindowSize);
  StreamSubscription<dynamic>? _eventSub;

  DeviceHealthSnapshot get snapshot => _snapshot;
  DevicePerformanceTier get tier => _tier;
  bool get hasMemoryPressure => _hasMemoryPressure;
  bool get isFrameJankDetected => _isFrameJankDetected;

  /// True only when the device reports a valid available RAM figure strictly
  /// below 450 MB, preventing premature ad disposal on healthy-RAM devices.
  bool get isCriticalLowRam =>
      _snapshot.availRamBytes > 0 &&
      _snapshot.availRamBytes < _lowAvailRamBytes;

  // Derived feature flags
  bool get enableBackdropBlur =>
      _tier != DevicePerformanceTier.survival &&
      defaultTargetPlatform != TargetPlatform.android;

  double get blurSigma => switch (_tier) {
        DevicePerformanceTier.ultra => 14.0,
        DevicePerformanceTier.balanced => 6.0,
        DevicePerformanceTier.survival => 0.0,
      };

  /// Gates ONLY infinite background loops (e.g., PulsingGlowWidget, shimmer).
  /// Interactive user-triggered transitions (CollapsibleRouteSheet, vehicle cards)
  /// must remain active regardless of this flag.
  bool get enableContinuousAnimations =>
      _tier != DevicePerformanceTier.survival;
  bool get enableDecorativeAnimations => enableContinuousAnimations;
  bool get enable3dMapBuildings => _tier == DevicePerformanceTier.ultra;

  int get maxPolylinePoints {
    return switch (_tier) {
      DevicePerformanceTier.ultra => 400,
      DevicePerformanceTier.balanced => 200,
      DevicePerformanceTier.survival => 100,
    };
  }

  int get imageCacheMaxBytes {
    return switch (_tier) {
      DevicePerformanceTier.ultra => 60 << 20, // 60 MB
      DevicePerformanceTier.balanced => 35 << 20, // 35 MB
      DevicePerformanceTier.survival => 15 << 20, // 15 MB
    };
  }

  int get imageCacheMaxCount {
    return switch (_tier) {
      DevicePerformanceTier.ultra => 300,
      DevicePerformanceTier.balanced => 180,
      DevicePerformanceTier.survival => 80,
    };
  }

  int get firestoreCacheMaxBytes =>
      _tier == DevicePerformanceTier.survival ? (15 << 20) : (40 << 20);

  int get firestoreCacheSizeBytes => firestoreCacheMaxBytes;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    try {
      WidgetsBinding.instance.addObserver(this);
      if (!kDebugMode && !_timingsCallbackRegistered) {
        SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
        _timingsCallbackRegistered = true;
      }
    } catch (_) {}

    await refreshSpecs();

    try {
      _eventSub = _eventChannel.receiveBroadcastStream().listen(
        (dynamic data) {
          if (data is Map) {
            final next = DeviceHealthSnapshot.fromMap(data);
            _applySnapshot(next);
            if (next.event == 'memory_pressure' ||
                next.event == 'trimMemory') {
              _handleMemoryRelief();
            }
          }
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  Future<void> refreshSpecs() async {
    try {
      final map = await _methodChannel
          .invokeMapMethod<dynamic, dynamic>('getDeviceSpecs')
          .timeout(const Duration(milliseconds: 500));
      if (map != null) {
        _applySnapshot(DeviceHealthSnapshot.fromMap(map));
      } else {
        _setDefaultBalancedIfUnset();
      }
    } on MissingPluginException {
      // Normal in headless unit tests.
      _setDefaultBalancedIfUnset();
    } on TimeoutException {
      _setDefaultBalancedIfUnset();
    } catch (_) {
      _setDefaultBalancedIfUnset();
    }
  }

  void _setDefaultBalancedIfUnset() {
    if (_snapshot.totalRamBytes == 0) {
      _tier = DevicePerformanceTier.balanced;
      applyImageCacheLimits();
      notifyListeners();
    }
  }

  @override
  void didHaveMemoryPressure() {
    super.didHaveMemoryPressure();
    _handleMemoryRelief();
  }

  void _handleMemoryRelief() {
    try {
      final cache = PaintingBinding.instance.imageCache;
      cache.clear();
      cache.clearLiveImages();
    } catch (_) {}

    _hasMemoryPressure = true;
    _recomputeTier();
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    if (timings.isEmpty) return;
    for (final timing in timings) {
      final totalMs = timing.totalSpan.inMicroseconds / 1000.0;
      if (_recentFrameMs.length >= _frameWindowSize) {
        _recentFrameMs.removeFirst();
      }
      _recentFrameMs.addLast(totalMs);
    }

    if (_recentFrameMs.length >= _frameWindowSize) {
      final sum = _recentFrameMs.fold<double>(0.0, (a, b) => a + b);
      final avg = sum / _recentFrameMs.length;
      final jank = avg > _jankThresholdMs;
      if (jank != _isFrameJankDetected) {
        _isFrameJankDetected = jank;
        _recomputeTier();
      }
    }
  }

  void _applySnapshot(DeviceHealthSnapshot next) {
    _snapshot = next;
    _recomputeTier();
  }

  void _recomputeTier() {
    final nextTier = computeTier(
      _snapshot,
      hasMemoryPressure: _hasMemoryPressure,
      isFrameJankDetected: _isFrameJankDetected,
    );
    if (nextTier != _tier) {
      _tier = nextTier;
      applyImageCacheLimits();
      notifyListeners();
    } else {
      applyImageCacheLimits();
    }
  }

  static DevicePerformanceTier computeTier(
    DeviceHealthSnapshot s, {
    bool hasMemoryPressure = false,
    bool isFrameJankDetected = false,
  }) {
    final isLowTotalRam =
        s.totalRamBytes > 0 && s.totalRamBytes <= _threeGbBytes;
    final isLowAvailRam =
        s.availRamBytes > 0 && s.availRamBytes < _lowAvailRamBytes;

    if (s.isLowRamDevice ||
        isLowTotalRam ||
        isLowAvailRam ||
        s.isPowerSaveMode ||
        s.thermalStatus >= 3 ||
        hasMemoryPressure ||
        isFrameJankDetected) {
      return DevicePerformanceTier.survival;
    }

    final isMidRam =
        s.totalRamBytes > 0 && s.totalRamBytes <= _fourPointTwoGbBytes;
    final isLowCores = s.cpuCores > 0 && s.cpuCores <= 4;

    if (isMidRam || isLowCores || s.thermalStatus == 2) {
      return DevicePerformanceTier.balanced;
    }

    return DevicePerformanceTier.ultra;
  }

  void applyImageCacheLimits() {
    try {
      final cache = PaintingBinding.instance.imageCache;
      cache.maximumSizeBytes = imageCacheMaxBytes;
      cache.maximumSize = imageCacheMaxCount;
    } catch (_) {}
  }

  @visibleForTesting
  void setSnapshotForTesting(
    DeviceHealthSnapshot snapshot, {
    bool hasMemoryPressure = false,
    bool isFrameJankDetected = false,
  }) {
    _hasMemoryPressure = hasMemoryPressure;
    _isFrameJankDetected = isFrameJankDetected;
    _applySnapshot(snapshot);
  }

  @visibleForTesting
  void recordFrameTimingsForTesting(List<double> frameMsList) {
    _recentFrameMs.clear();
    for (final ms in frameMsList) {
      if (_recentFrameMs.length >= _frameWindowSize) {
        _recentFrameMs.removeFirst();
      }
      _recentFrameMs.addLast(ms);
    }
    if (_recentFrameMs.length >= _frameWindowSize) {
      final avg =
          _recentFrameMs.fold<double>(0.0, (a, b) => a + b) / _recentFrameMs.length;
      _isFrameJankDetected = avg > _jankThresholdMs;
      _recomputeTier();
    }
  }

  @visibleForTesting
  void resetForTesting() {
    _snapshot = const DeviceHealthSnapshot();
    _tier = DevicePerformanceTier.ultra;
    _hasMemoryPressure = false;
    _isFrameJankDetected = false;
    _recentFrameMs.clear();
    applyImageCacheLimits();
    notifyListeners();
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _eventSub = null;
    if (_initialized) {
      try {
        WidgetsBinding.instance.removeObserver(this);
        if (_timingsCallbackRegistered) {
          SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
          _timingsCallbackRegistered = false;
        }
      } catch (_) {}
      _initialized = false;
    }
    super.dispose();
  }
}
