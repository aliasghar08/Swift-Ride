import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:gma_mediation_applovin/gma_mediation_applovin.dart';
import 'package:gma_mediation_inmobi/gma_mediation_inmobi.dart';
import 'package:gma_mediation_liftoffmonetize/gma_mediation_liftoffmonetize.dart';
import 'package:gma_mediation_meta/gma_mediation_meta.dart';
import 'package:gma_mediation_mintegral/gma_mediation_mintegral.dart';
import 'package:gma_mediation_moloco/gma_mediation_moloco.dart';
import 'package:gma_mediation_pangle/gma_mediation_pangle.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../core/services/app_diagnostic_log_service.dart';
import '../domain/models/ride_status.dart';
import '../domain/models/user_role.dart';
import 'native/native_storage_service.dart';

/// Centralized ad visibility policy for Swift Ride.
///
/// Core Rule (Global Default-ON):
/// - A single persistent bottom banner ([ReservedBottomAdBar]) appears on EVERY screen
///   in the app EXCEPT when:
///   1. `isDriverMode == true` AND the driver is actively driving/handling a trip
///      (`accepted`, `driverArrived`, `inProgress`) or active turn-by-turn navigation is running, OR
///   2. Emergency SOS is active, OR
///   3. `role == UserRole.admin` (`isAdminMode == true`).
/// - Inline Native Advanced cards appear on scrollable non-map views (`RideHistoryScreen`,
///   `DriverKhataSheet`, `TripEconomicsSheet`, `DriverDashboardScreen`, Rider sheets).
class AdVisibilityPolicy {
  AdVisibilityPolicy._();

  /// Utility route names (retained for callers/diagnostics; banner policy is global default-ON).
  static const Set<String> utilityBannerRoutes = {
    'AddressSearchScreen',
    'ProfileScreen',
    'WalletScreen',
    'SettingsScreen',
  };

  /// Scrollable lists and secondary sheets that display inline [NativeAdCardWidget]
  /// cards and therefore suppress [ReservedBottomAdBar] for mutual exclusion.
  static const Set<String> nativeAdSurfaceRoutes = {
    'RideHistoryScreen',
    'TripEconomicsSheet',
    'DriverKhataSheet',
    'DriverDashboardScreen',
    '/history',
  };

  /// Evaluates whether general ads are permitted given user role, active ride status,
  /// navigation state, and SOS state.
  static bool shouldShowAds({
    required UserRole? role,
    RideStatus? tripStatus,
    bool isNavigationActive = false,
    bool isSosActive = false,
    bool isDriverMode = false,
    bool isDriverOnline = false,
    bool isAdminMode = false,
  }) {
    // Safety critical: emergency SOS hides ads for all users
    if (isSosActive) return false;

    // Admin dashboard: strictly no ads
    if (isAdminMode || role == UserRole.admin) return false;

    // Driver Mode check: hide ONLY when actively driving/handling a trip or navigating
    final isDriver = isDriverMode || role == UserRole.driver;
    if (isDriver) {
      if (isNavigationActive) return false;
      if (tripStatus != null) {
        if (tripStatus == RideStatus.accepted ||
            tripStatus == RideStatus.driverArrived ||
            tripStatus == RideStatus.inProgress) {
          return false;
        }
      }
    }

    return true;
  }

  /// Global default-ON policy for [ReservedBottomAdBar].
  ///
  /// Returns `false` whenever a Native-Ad surface/sheet is active ([isNativeAdSurfaceOpen]
  /// or [routeName] is in [nativeAdSurfaceRoutes]) so no screen ever displays both
  /// a Banner and a Native ad simultaneously.
  static bool shouldShowBannerAds({
    required UserRole? role,
    RideStatus? tripStatus,
    bool isNavigationActive = false,
    bool isSosActive = false,
    bool isDriverMode = false,
    bool isDriverOnline = false,
    bool isAdminMode = false,
    bool isNativeAdSurfaceOpen = false,
    String? routeName,
  }) {
    if (isNativeAdSurfaceOpen) return false;
    if (routeName != null && nativeAdSurfaceRoutes.contains(routeName)) {
      return false;
    }
    return shouldShowAds(
      role: role,
      tripStatus: tripStatus,
      isNavigationActive: isNavigationActive,
      isSosActive: isSosActive,
      isDriverMode: isDriverMode,
      isDriverOnline: isDriverOnline,
      isAdminMode: isAdminMode,
    );
  }

  /// Evaluates whether the docked [ReservedBottomAdBar] should render.
  ///
  /// Delegates to [shouldShowBannerAds] (global default-ON).
  static bool shouldShowBottomBanner({
    required UserRole? role,
    RideStatus? tripStatus,
    bool isNavigationActive = false,
    bool isSosActive = false,
    bool isDriverMode = false,
    bool isDriverOnline = false,
    bool isAdminMode = false,
    bool isUtilityRoute = false,
    bool isNativeAdSurfaceOpen = false,
    String? routeName,
  }) {
    return shouldShowBannerAds(
      role: role,
      tripStatus: tripStatus,
      isNavigationActive: isNavigationActive,
      isSosActive: isSosActive,
      isDriverMode: isDriverMode,
      isDriverOnline: isDriverOnline,
      isAdminMode: isAdminMode,
      isNativeAdSurfaceOpen: isNativeAdSurfaceOpen,
      routeName: routeName,
    );
  }
}

/// Centralized manager for Google AdMob in Swift Ride.
///
/// Follows non-intrusive ad placement rules:
/// - Ads are strictly prohibited during active driver navigation, fare negotiation,
///   and emergency SOS flows.
/// - Adaptive banners only appear on static idle sheets (destination picker, khata summary).
/// - Interstitials are disabled in favor of non-intrusive adaptive banners and native cards.
class AdService with WidgetsBindingObserver {
  AdService._();
  static final AdService instance = AdService._();

  static const String liveAndroidBannerId = 'ca-app-pub-9402443776639153/2568735153';
  static const String liveAndroidInterstitialId = 'ca-app-pub-9402443776639153/3739839885';
  static const String liveAndroidNativeId = 'ca-app-pub-9402443776639153/2980008128';

  static const String liveIosBannerId = 'ca-app-pub-9402443776639153/5296607324';
  static const String liveIosNativeId = 'ca-app-pub-9402443776639153/6909071899';

  static const String testAndroidBannerId = 'ca-app-pub-3940256099942544/6300978111';
  static const String testAndroidInterstitialId = 'ca-app-pub-3940256099942544/1033173712';
  static const String testAndroidNativeId = 'ca-app-pub-3940256099942544/2247696110';
  static const String testIosBannerId = 'ca-app-pub-3940256099942544/2934735716';
  static const String testIosNativeId = 'ca-app-pub-3940256099942544/3986624511';

  /// Exponential backoff delay schedule: 45s -> 90s (strict cap of max 2 retries).
  static const List<int> retryBackoffSeconds = [45, 90];

  bool _initialized = false;
  bool get isInitialized => _initialized;
  bool _isAppForeground = true;
  bool get isAppForeground => _isAppForeground;
  bool _observerRegistered = false;
  Future<void>? _initFuture;
  String? _lastAttStatus;
  String? get lastAttStatus => _lastAttStatus;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    _isAppForeground = resumed;
    if (!resumed) {
      _prewarmRetryTimer?.cancel();
      _nativePrewarmRetryTimer?.cancel();
    }
  }

  /// Lightweight reachability check to avoid burning ad requests while offline.
  static Future<bool> hasNetworkConnectivity() async {
    if (kIsWeb || NativeStorageService.isTestEnvironment) return true;
    try {
      final result = await InternetAddress.lookup('clients3.google.com')
          .timeout(const Duration(seconds: 2));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Reference count of currently visible Native-Ad surfaces (`RideHistoryScreen`,
  /// `TripEconomicsSheet`, `DriverKhataSheet`, `DriverDashboardScreen`).
  final ValueNotifier<int> activeNativeAdSurfaces = ValueNotifier<int>(0);
  int _nativeSurfaceDepth = 0;

  void _syncNativeSurfaceCount() {
    final target = _nativeSurfaceDepth < 0 ? 0 : _nativeSurfaceDepth;
    if (activeNativeAdSurfaces.value == target) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        activeNativeAdSurfaces.value =
            _nativeSurfaceDepth < 0 ? 0 : _nativeSurfaceDepth;
      });
    } else {
      activeNativeAdSurfaces.value = target;
    }
  }

  /// Marks a Native-Ad screen or sheet as open, hiding [ReservedBottomAdBar].
  void pushNativeAdSurface() {
    _nativeSurfaceDepth++;
    _syncNativeSurfaceCount();
  }

  /// Marks a Native-Ad screen or sheet as closed, restoring [ReservedBottomAdBar].
  void popNativeAdSurface() {
    if (_nativeSurfaceDepth > 0) {
      _nativeSurfaceDepth--;
    }
    _syncNativeSurfaceCount();
  }

  static const MethodChannel _attChannel = MethodChannel(
    'com.dartnexuslab.swiftride/att',
  );

  Future<String>? _attFuture;

  bool get isIosTrackingAuthorized => _lastAttStatus == 'authorized';

  AdRequest buildAdRequest() {
    try {
      if (!kIsWeb && Platform.isIOS) {
        return AdRequest(nonPersonalizedAds: !isIosTrackingAuthorized);
      }
    } catch (_) {}
    return const AdRequest();
  }

  /// Ensures iOS ATT has resolved (or timed out safely) before competing
  /// system permission prompts like Location are presented.
  Future<String> ensureIosAttCompleted() async {
    if (kIsWeb || NativeStorageService.isTestEnvironment) {
      return 'test_bypass';
    }
    try {
      if (!Platform.isIOS) return 'not_ios';
    } catch (_) {
      return 'not_ios';
    }
    if (_lastAttStatus != null &&
        _lastAttStatus != 'notDetermined' &&
        _lastAttStatus != 'unknown') {
      return _lastAttStatus!;
    }
    _attFuture ??= requestIosTrackingAuthorization();
    try {
      return await _attFuture!;
    } finally {
      if (_lastAttStatus == 'notDetermined' || _lastAttStatus == 'unknown') {
        _attFuture = null;
      }
    }
  }

  /// Requests iOS AppTrackingTransparency authorization via native channel
  /// strictly before AdMob initialization. Bypasses cleanly in tests and non-iOS.
  Future<String> requestIosTrackingAuthorization() async {
    if (kIsWeb || NativeStorageService.isTestEnvironment) {
      return 'test_bypass';
    }
    try {
      if (!Platform.isIOS) return 'not_ios';
      debugPrint('[AdService] Requesting iOS ATT authorization via MethodChannel...');
      final status = await _attChannel
          .invokeMethod<String>('requestTrackingAuthorization')
          .timeout(const Duration(seconds: 15));
      _lastAttStatus = status ?? 'unknown';
      debugPrint('[AdService] iOS ATT authorization result: $_lastAttStatus');
      return _lastAttStatus!;
    } catch (e) {
      debugPrint('[AdService] ATT request skipped/failed: $e');
      _lastAttStatus = 'unknown';
      return 'unknown';
    }
  }

  BannerAd? _prewarmedBannerAd;
  bool _isPrewarming = false;
  int _prewarmRetryCount = 0;
  Timer? _prewarmRetryTimer;

  NativeAd? _prewarmedNativeAd;
  bool _isNativePrewarming = false;
  int _nativePrewarmRetryCount = 0;
  Timer? _nativePrewarmRetryTimer;

  BannerAd? get prewarmedBannerAd => _prewarmedBannerAd;
  NativeAd? get prewarmedNativeAd => _prewarmedNativeAd;

  /// Returns and detaches the pre-warmed banner ad instance so a widget can mount it.
  BannerAd? consumePrewarmedBannerAd() {
    final ad = _prewarmedBannerAd;
    _prewarmedBannerAd = null;
    return ad;
  }

  /// Returns and detaches the pre-warmed [TemplateType.small] native ad instance
  /// so inline native cards render in 0ms on mount.
  NativeAd? consumePrewarmedNativeAd() {
    final ad = _prewarmedNativeAd;
    _prewarmedNativeAd = null;
    return ad;
  }

  /// Shared Swift Ride template styling for Native Advanced ads (`#141B2D` dark / `#FFFFFF` light).
  static NativeTemplateStyle buildNativeTemplateStyle({
    required TemplateType templateType,
    required bool isDark,
    Color? primaryTextColor,
    Color? secondaryTextColor,
    Color? tertiaryTextColor,
  }) {
    final cardBg = isDark ? const Color(0xFF141B2D) : Colors.white;
    final primaryText =
        primaryTextColor ?? (isDark ? Colors.white : const Color(0xFF0F172A));
    final secondaryText = secondaryTextColor ??
        (isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569));
    final tertiaryText = tertiaryTextColor ??
        (isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8));

    return NativeTemplateStyle(
      templateType: templateType,
      mainBackgroundColor: cardBg,
      cornerRadius: 16.0,
      primaryTextStyle: NativeTemplateTextStyle(
        textColor: primaryText,
        size: templateType == TemplateType.medium ? 15.0 : 14.0,
        style: NativeTemplateFontStyle.bold,
      ),
      secondaryTextStyle: NativeTemplateTextStyle(
        textColor: secondaryText,
        size: 12.0,
        style: NativeTemplateFontStyle.normal,
      ),
      tertiaryTextStyle: NativeTemplateTextStyle(
        textColor: tertiaryText,
        size: 10.0,
        style: NativeTemplateFontStyle.normal,
      ),
      callToActionTextStyle: NativeTemplateTextStyle(
        textColor: Colors.white,
        backgroundColor: const Color(0xFF2563EB),
        size: 13.0,
        style: NativeTemplateFontStyle.bold,
      ),
    );
  }

  /// Shared GPU-friendly [NativeAdOptions] preventing heavy video autoplay jank on MediaTek devices.
  static NativeAdOptions get defaultNativeAdOptions => NativeAdOptions(
        videoOptions: VideoOptions(
          startMuted: true,
          clickToExpandRequested: true,
        ),
      );

  /// Exposes SDK readiness directly so widgets can await without polling or sleeping.
  Future<void> ensureInitialized() => initialize();

  /// Initializes the Google Mobile Ads SDK safely in the background (idempotent).
  Future<void> initialize() {
    if (kIsWeb) return Future.value();
    if (_initialized) return Future.value();
    if (_initFuture != null) return _initFuture!;

    _initFuture = _doInitialize();
    return _initFuture!;
  }

  Future<void> _configureMediationConsent() async {
    try {
      await MobileAds.instance.updateRequestConfiguration(
        RequestConfiguration(
          ageRestrictedTreatment: AgeRestrictedTreatment.unspecified,
        ),
      );
    } catch (e) {
      debugPrint('[AdService] RequestConfiguration update skipped: $e');
    }

    // Liftoff Monetize (Vungle) exposes explicit GDPR/CCPA consent flags in Dart.
    try {
      final liftoff = GmaMediationLiftoffmonetize();
      await liftoff.setGDPRStatus(true, '1.0');
      await liftoff.setCCPAStatus(true);
    } catch (e) {
      debugPrint('[AdService] Liftoff consent configuration skipped: $e');
    }

    // AppLovin exposes explicit user consent and CCPA DoNotSell flags in Dart.
    try {
      final applovin = GmaMediationApplovin();
      final hasConsent = !Platform.isIOS || isIosTrackingAuthorized;
      await applovin.setHasUserConsent(hasConsent);
      await applovin.setDoNotSell(false);
    } catch (e) {
      debugPrint('[AdService] AppLovin consent configuration skipped: $e');
    }

    // Meta Audience Network, InMobi, Mintegral, Pangle, and Moloco adapters sync
    // consent/ATT natively via the GMA SDK & UMP; reference classes to retain bindings.
    debugPrint(
      '[AdService] Mediation adapters bound: '
      '$GmaMediationMeta, $GmaMediationInMobi, $GmaMediationLiftoffmonetize, '
      '$GmaMediationMintegral, $GmaMediationPangle, $GmaMediationMoloco, '
      '$GmaMediationApplovin',
    );
  }

  Future<void> _doInitialize() async {
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return;
      if (!_observerRegistered) {
        try {
          WidgetsBinding.instance.addObserver(this);
          _observerRegistered = true;
        } catch (_) {}
      }
      if (Platform.isIOS) {
        final attStatus = await ensureIosAttCompleted();
        debugPrint('[AdService] iOS ATT resolved before MobileAds.initialize(): $attStatus (nonPersonalizedAds=${!isIosTrackingAuthorized})');
      }
      debugPrint('[AdService] Configuring mediation consent & starting MobileAds initialization...');
      await _configureMediationConsent();
      final initStatus = await MobileAds.instance.initialize();
      _initialized = true;
      debugPrint('[AdService] MobileAds initialized successfully. Adapters count: ${initStatus.adapterStatuses.length}');
      final notReadyAdapters = <String>[];
      initStatus.adapterStatuses.forEach((key, status) {
        final ready = status.state == AdapterInitializationState.ready;
        if (!ready) {
          notReadyAdapters.add('$key (${status.description})');
        }
        debugPrint(
          '[AdService] Adapter [$key]: state=${status.state} (ready=$ready), desc=${status.description}',
        );
      });
      if (notReadyAdapters.isNotEmpty) {
        debugPrint(
          '[AdService] WARNING: ${notReadyAdapters.length} mediation adapter(s) notReady: ${notReadyAdapters.join(', ')}',
        );
      }
      // Do NOT pre-warm BannerAd or NativeAd on cold startup:
      // - ReservedBottomAdBar mounts its own anchored adaptive BannerAd.
      // - NativeAdCardWidget lazy-loads only when one of the 4 native-ad screens mounts.
    } catch (e) {
      _initFuture = null;
      debugPrint('[AdService] MobileAds initialization skipped or failed: $e');
    }
  }

  /// Pre-warms a loaded [BannerAd] in memory ahead of screen transitions.
  Future<void> prewarmBannerAd({int? width}) async {
    if (kIsWeb || _isPrewarming || _prewarmedBannerAd != null) return;
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return;
      if (NativeStorageService.isTestEnvironment) return;
    } catch (_) {
      return;
    }

    _isPrewarming = true;
    try {
      await ensureInitialized();
      if (!_initialized || !_isAppForeground) {
        _isPrewarming = false;
        return;
      }
      final unitId = bannerAdUnitId;
      AdSize size = AdSize.banner;
      if (width != null && width > 0) {
        try {
          // ignore: deprecated_member_use
          final adaptive = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(width);
          if (adaptive != null) size = adaptive;
        } catch (_) {}
      }

      late final BannerAd prewarmAd;
      prewarmAd = BannerAd(
        adUnitId: unitId,
        size: size,
        request: buildAdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (ad) {
            debugPrint('[AdService] Pre-warmed banner ad loaded successfully (${ad.responseInfo?.responseId}).');
            _prewarmedBannerAd = prewarmAd;
            _prewarmRetryCount = 0;
            _isPrewarming = false;
          },
          onAdFailedToLoad: (ad, error) {
            debugPrint('[AdService] Pre-warmed banner failed to load: code=${error.code}, domain=${error.domain}, message=${error.message}');
            if (error.code == 3) {
              AppDiagnosticLogService.instance.logInfo(
                tag: DiagnosticTag.ads,
                code: 'ad-no-fill',
                shortMessage: 'Banner ad no-fill (code 3).',
              );
            } else {
              AppDiagnosticLogService.instance.logWarning(
                tag: DiagnosticTag.ads,
                code: 'ad-load-failed-${error.code}',
                shortMessage: 'Banner ad failed: ${error.message}',
              );
            }
            ad.dispose();
            _prewarmedBannerAd = null;
            _isPrewarming = false;
            _schedulePrewarmRetry(width: width, error: error);
          },
        ),
      );
      prewarmAd.load();
    } catch (e) {
      _isPrewarming = false;
      debugPrint('[AdService] Banner prewarm error: $e');
    }
  }

  void _schedulePrewarmRetry({int? width, LoadAdError? error}) {
    if (NativeStorageService.isTestEnvironment || !_isAppForeground) return;
    _prewarmRetryTimer?.cancel();
    if (_prewarmRetryCount >= retryBackoffSeconds.length) {
      debugPrint('[AdService] Max banner prewarm retries reached ($_prewarmRetryCount). Halting prewarm.');
      return;
    }
    final delaySeconds = retryBackoffSeconds[_prewarmRetryCount];
    _prewarmRetryCount++;
    debugPrint('[AdService] Scheduling banner prewarm reload in ${delaySeconds}s (attempt $_prewarmRetryCount/${retryBackoffSeconds.length}, code=${error?.code}, domain=${error?.domain})');
    _prewarmRetryTimer = Timer(Duration(seconds: delaySeconds), () async {
      if (!_isAppForeground) return;
      if (!await hasNetworkConnectivity()) {
        debugPrint('[AdService] Skipping banner prewarm retry while offline.');
        return;
      }
      prewarmBannerAd(width: width);
    });
  }

  /// Pre-warms a loaded [TemplateType.small] [NativeAd] in memory ahead of screen transitions.
  Future<void> prewarmNativeAd({bool isDark = true}) async {
    if (kIsWeb || _isNativePrewarming || _prewarmedNativeAd != null) return;
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return;
      if (NativeStorageService.isTestEnvironment) return;
    } catch (_) {
      return;
    }

    _isNativePrewarming = true;
    try {
      await ensureInitialized();
      if (!_initialized || !_isAppForeground) {
        _isNativePrewarming = false;
        return;
      }
      late final NativeAd prewarmAd;
      prewarmAd = NativeAd(
        adUnitId: nativeAdUnitId,
        request: buildAdRequest(),
        nativeAdOptions: defaultNativeAdOptions,
        nativeTemplateStyle: buildNativeTemplateStyle(
          templateType: TemplateType.small,
          isDark: isDark,
        ),
        listener: NativeAdListener(
          onAdLoaded: (ad) {
            debugPrint(
              '[AdService] Pre-warmed native ad loaded successfully (${ad.responseInfo?.responseId}).',
            );
            _prewarmedNativeAd = prewarmAd;
            _nativePrewarmRetryCount = 0;
            _isNativePrewarming = false;
          },
          onAdImpression: (ad) {
            debugPrint(
              '[NativeAdCardWidget] Native ad impression recorded (${ad.responseInfo?.responseId}).',
            );
          },
          onAdFailedToLoad: (ad, error) {
            debugPrint(
              '[AdService] Pre-warmed native ad failed to load: code=${error.code}, domain=${error.domain}, message=${error.message}',
            );
            if (error.code == 3) {
              AppDiagnosticLogService.instance.logInfo(
                tag: DiagnosticTag.ads,
                code: 'native-ad-no-fill',
                shortMessage: 'Native ad no-fill (code 3).',
              );
            } else {
              AppDiagnosticLogService.instance.logWarning(
                tag: DiagnosticTag.ads,
                code: 'native-ad-failed-${error.code}',
                shortMessage: 'Native ad failed: ${error.message}',
              );
            }
            ad.dispose();
            _prewarmedNativeAd = null;
            _isNativePrewarming = false;
            _scheduleNativePrewarmRetry(isDark: isDark, error: error);
          },
        ),
      );
      prewarmAd.load();
    } catch (e) {
      _isNativePrewarming = false;
      debugPrint('[AdService] Native prewarm error: $e');
    }
  }

  void _scheduleNativePrewarmRetry({bool isDark = true, LoadAdError? error}) {
    if (NativeStorageService.isTestEnvironment || !_isAppForeground) return;
    _nativePrewarmRetryTimer?.cancel();
    if (_nativePrewarmRetryCount >= retryBackoffSeconds.length) {
      debugPrint(
        '[AdService] Max native prewarm retries reached ($_nativePrewarmRetryCount). Halting prewarm.',
      );
      return;
    }
    final delaySeconds = retryBackoffSeconds[_nativePrewarmRetryCount];
    _nativePrewarmRetryCount++;
    debugPrint(
      '[AdService] Scheduling native prewarm reload in ${delaySeconds}s (attempt $_nativePrewarmRetryCount/${retryBackoffSeconds.length}, code=${error?.code}, domain=${error?.domain})',
    );
    _nativePrewarmRetryTimer = Timer(Duration(seconds: delaySeconds), () async {
      if (!_isAppForeground) return;
      if (!await hasNetworkConnectivity()) {
        debugPrint('[AdService] Skipping native prewarm retry while offline.');
        return;
      }
      prewarmNativeAd(isDark: isDark);
    });
  }

  /// Official Google test Ad Unit IDs during development (to prevent invalid traffic strikes);
  /// live AdMob Ad Unit IDs in release mode.
  String get bannerAdUnitId {
    if (kDebugMode) {
      return Platform.isAndroid ? testAndroidBannerId : testIosBannerId;
    }
    if (Platform.isAndroid) return liveAndroidBannerId;
    if (Platform.isIOS) return liveIosBannerId;
    return '';
  }

  String get nativeAdUnitId {
    if (kDebugMode) {
      return Platform.isAndroid ? testAndroidNativeId : testIosNativeId;
    }
    if (Platform.isAndroid) return liveAndroidNativeId;
    if (Platform.isIOS) return liveIosNativeId;
    return '';
  }

  /// Opens Google Mobile Ads Ad Inspector on test devices to inspect live
  /// native/banner ad request logs and adapter responses.
  void openAdInspector() {
    if (kIsWeb || NativeStorageService.isTestEnvironment) return;
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return;
      MobileAds.instance.openAdInspector((error) {
        debugPrint('[AdInspector] error=$error');
      });
    } catch (e) {
      debugPrint('[AdInspector] Failed to open: $e');
    }
  }

  String get interstitialAdUnitId => '';

  /// Interstitials are disabled across Swift Ride (banner + native only).
  void loadPostRideInterstitial() {
    debugPrint('[AdService] Interstitials disabled: banner + native only mode active.');
  }

  /// Displays the post-ride completion interstitial if preloaded (disabled: banner + native only).
  void showPostRideInterstitial({VoidCallback? onDismissed}) {
    debugPrint('[AdService] Interstitials disabled: proceeding immediately without ad.');
    onDismissed?.call();
  }
}
