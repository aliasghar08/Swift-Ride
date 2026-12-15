import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../services/ad_service.dart';
import '../../services/native/native_storage_service.dart';

/// Reusable non-intrusive adaptive banner ad widget.
///
/// Automatically hides itself if uninitialized, failing to load, or running on
/// unsupported environments (web, desktop, or test harnesses).
/// Employs anchored adaptive ad sizing and guards against redundant loads on
/// viewInset / keyboard fluctuations.
class AdBannerWidget extends StatefulWidget {
  final EdgeInsetsGeometry padding;

  const AdBannerWidget({
    super.key,
    this.padding = const EdgeInsets.symmetric(vertical: 8),
  });

  @override
  State<AdBannerWidget> createState() => _AdBannerWidgetState();
}

class _AdBannerWidgetState extends State<AdBannerWidget>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  @override
  bool get wantKeepAlive => true;

  BannerAd? _bannerAd;
  bool _isLoaded = false;
  bool _isLoading = false;
  bool _isAppForeground = true;
  int? _loadedWidth;
  int _retryAttempt = 0;
  Timer? _retryTimer;
  Timer? _refreshTimer;

  static const List<int> retryDelays = [45, 90];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    RuntimeDeviceProfiler.instance.addListener(_onMemoryPressureChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    _isAppForeground = resumed;
    if (!resumed) {
      _retryTimer?.cancel();
      _refreshTimer?.cancel();
    } else if (_bannerAd != null && _isLoaded && _loadedWidth != null) {
      _scheduleRefresh(_loadedWidth!);
    }
  }

  void _onMemoryPressureChanged() {
    final profiler = RuntimeDeviceProfiler.instance;
    if (profiler.isCriticalLowRam) {
      _retryTimer?.cancel();
      _refreshTimer?.cancel();
      if (_bannerAd != null) {
        _bannerAd?.dispose();
        _bannerAd = null;
        _isLoaded = false;
        _isLoading = false;
        debugPrint('[AdBannerWidget] Suspended BannerAd under critical low RAM (<450 MB).');
        if (mounted) setState(() {});
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final profiler = RuntimeDeviceProfiler.instance;
    if (profiler.isCriticalLowRam) {
      return;
    }
    final width = MediaQuery.sizeOf(context).width.truncate();
    if (width > 0 && width != _loadedWidth && !_isLoading && _bannerAd == null) {
      _initAndLoadBanner(width);
    }
  }

  Future<void> _initAndLoadBanner(int width) async {
    if (kIsWeb || _isLoading) return;
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return;
    } catch (_) {
      return;
    }

    if (NativeStorageService.isTestEnvironment) {
      return;
    }

    _isLoading = true;
    try {
      if (!AdService.instance.isInitialized) {
        await AdService.instance.initialize();
      }
      if (!mounted || !AdService.instance.isInitialized) {
        _isLoading = false;
        return;
      }

      // Check for an instantly available pre-warmed banner ad
      final prewarmed = AdService.instance.consumePrewarmedBannerAd();
      if (prewarmed != null) {
        debugPrint('[AdBannerWidget] Attaching pre-warmed banner ad (${prewarmed.responseInfo?.responseId})');
        _bannerAd = prewarmed;
        _isLoaded = true;
        _isLoading = false;
        _loadedWidth = width;
        if (mounted) {
          setState(() {});
          _scheduleRefresh(width);
        }
        return;
      }

      await _createBannerAd(width);
    } catch (e) {
      _isLoading = false;
      debugPrint('[AdBannerWidget] Initialization error: $e');
    }
  }

  Future<void> _createBannerAd(int width) async {
    if (kIsWeb ||
        !mounted ||
        _bannerAd != null ||
        !AdService.instance.isInitialized ||
        !_isAppForeground) {
      _isLoading = false;
      return;
    }

    try {
      if (!Platform.isAndroid && !Platform.isIOS) {
        _isLoading = false;
        return;
      }
      if (NativeStorageService.isTestEnvironment) {
        _isLoading = false;
        return;
      }

      final unitId = AdService.instance.bannerAdUnitId;
      if (unitId.isEmpty) {
        _isLoading = false;
        return;
      }
      _loadedWidth = width;
      debugPrint('[AdBannerWidget] Creating anchored adaptive banner for width=$width (adUnitId: $unitId)');

      AdSize? adaptiveSize;
      try {
        // ignore: deprecated_member_use
        adaptiveSize = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(width);
      } catch (e) {
        debugPrint('[AdBannerWidget] Error querying anchored adaptive banner size: $e');
      }
      final size = adaptiveSize ?? AdSize.banner;

      if (!mounted) {
        _isLoading = false;
        return;
      }

      _bannerAd = BannerAd(
        adUnitId: unitId,
        size: size,
        request: AdService.instance.buildAdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (ad) {
            debugPrint('[AdBannerWidget] Banner ad loaded successfully (${ad.responseInfo?.responseId}). Rendering widget.');
            _retryAttempt = 0;
            _isLoading = false;
            _loadedWidth = width;
            if (mounted) {
              setState(() => _isLoaded = true);
              _scheduleRefresh(width);
            }
          },
          onAdImpression: (ad) {
            debugPrint('[AdBannerWidget] Banner impression recorded (${ad.responseInfo?.responseId}).');
          },
          onAdFailedToLoad: (ad, error) {
            debugPrint('[AdBannerWidget] Banner failed to load: code=${error.code}, domain=${error.domain}, message=${error.message}');
            ad.dispose();
            _bannerAd = null;
            _isLoading = false;
            if (mounted) {
              setState(() => _isLoaded = false);
              _handleLoadFailure(error, width);
            }
          },
        ),
      )..load();
    } catch (e) {
      _isLoading = false;
      debugPrint('[AdBannerWidget] Banner create error: $e');
    }
  }

  void _handleLoadFailure(LoadAdError error, int width) {
    if (NativeStorageService.isTestEnvironment || !_isAppForeground) return;
    _retryTimer?.cancel();
    if (_retryAttempt >= retryDelays.length) {
      debugPrint('[AdBannerWidget] Max retries reached ($_retryAttempt). Halting re-requests.');
      return;
    }

    final delaySeconds = retryDelays[_retryAttempt];
    _retryAttempt++;
    debugPrint('[AdBannerWidget] Scheduling ad reload in ${delaySeconds}s (attempt $_retryAttempt/${retryDelays.length}, code=${error.code}, domain=${error.domain})');
    _retryTimer = Timer(Duration(seconds: delaySeconds), () async {
      if (!mounted || !_isAppForeground || _bannerAd != null || _isLoading) {
        return;
      }
      if (!await AdService.hasNetworkConnectivity()) {
        debugPrint('[AdBannerWidget] Skipping banner retry while offline.');
        return;
      }
      if (mounted && _isAppForeground && _bannerAd == null && !_isLoading) {
        _createBannerAd(width);
      }
    });
  }

  void _scheduleRefresh(int width) {
    if (NativeStorageService.isTestEnvironment || !_isAppForeground) return;
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(seconds: 60), () {
      if (mounted && _isAppForeground) {
        _refreshBannerAd(width);
      }
    });
  }

  Future<void> _refreshBannerAd(int width) async {
    if (kIsWeb ||
        !mounted ||
        !_isAppForeground ||
        !AdService.instance.isInitialized) {
      return;
    }
    final isOffstage =
        context.findAncestorWidgetOfExactType<Offstage>()?.offstage ?? false;
    if (isOffstage) {
      _scheduleRefresh(width);
      return;
    }
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return;
      if (NativeStorageService.isTestEnvironment) return;

      final unitId = AdService.instance.bannerAdUnitId;

      AdSize? adaptiveSize;
      try {
        // ignore: deprecated_member_use
        adaptiveSize = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(width);
      } catch (_) {}
      final size = adaptiveSize ?? AdSize.banner;

      late final BannerAd nextAd;
      nextAd = BannerAd(
        adUnitId: unitId,
        size: size,
        request: AdService.instance.buildAdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (ad) {
            debugPrint('[AdBannerWidget] Rotated banner ad loaded successfully (${ad.responseInfo?.responseId}).');
            if (mounted) {
              final oldAd = _bannerAd;
              setState(() {
                _bannerAd = nextAd;
                _isLoaded = true;
                _loadedWidth = width;
              });
              oldAd?.dispose();
              _scheduleRefresh(width);
            } else {
              nextAd.dispose();
            }
          },
          onAdImpression: (ad) {
            debugPrint('[AdBannerWidget] Rotated banner impression recorded (${ad.responseInfo?.responseId}).');
          },
          onAdFailedToLoad: (ad, error) {
            debugPrint('[AdBannerWidget] Rotated banner failed to load: code=${error.code}, domain=${error.domain}, message=${error.message}');
            nextAd.dispose();
            if (mounted) {
              _scheduleRefresh(width);
            }
          },
        ),
      );
      nextAd.load();
    } catch (e) {
      debugPrint('[AdBannerWidget] Banner refresh error: $e');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    RuntimeDeviceProfiler.instance.removeListener(_onMemoryPressureChanged);
    _retryTimer?.cancel();
    _refreshTimer?.cancel();
    _bannerAd?.dispose();
    _bannerAd = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!_isLoaded || _bannerAd == null) return const SizedBox.shrink();

    return Padding(
      padding: widget.padding,
      child: Center(
        child: SizedBox(
          width: _bannerAd!.size.width.toDouble(),
          height: _bannerAd!.size.height.toDouble(),
          child: AdWidget(ad: _bannerAd!),
        ),
      ),
    );
  }
}
