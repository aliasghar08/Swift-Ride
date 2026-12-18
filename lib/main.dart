import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'core/provider/custom_provider.dart';
import 'core/routing/app_router.dart';
import 'core/services/app_diagnostic_log_service.dart';
import 'presentation/driver/widgets/global_incoming_ride_overlay.dart';
import 'services/presence_service.dart';
import 'core/services/runtime_device_profiler.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_provider.dart';
import 'providers/admin_provider.dart';
import 'providers/auth_provider.dart';
import 'domain/models/ride_status.dart';
import 'providers/driver_provider.dart';
import 'providers/location_provider.dart';
import 'providers/ride_provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'firebase_options.dart';
import 'providers/safety_provider.dart';
import 'presentation/auth/phone_auth_screen.dart';
import 'presentation/common/reserved_bottom_ad_bar.dart';
import 'services/fuel_price_service.dart';
import 'services/ad_service.dart';
import 'services/native/native_storage_service.dart';
import 'services/push_notification_service.dart';
import 'ai/ai.dart';

Future<void> _activateAppCheck() async {
  try {
    await FirebaseAppCheck.instance
        .activate(
          providerAndroid: kDebugMode
              ? const AndroidDebugProvider()
              : const AndroidPlayIntegrityProvider(),
          providerApple: kDebugMode
              ? const AppleDebugProvider()
              : const AppleDeviceCheckProvider(),
        )
        .timeout(const Duration(seconds: 6));
  } catch (appCheckError) {
    debugPrint('[AppCheck] Non-fatal App Check notice: $appCheckError');
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Guard all global Flutter/framework errors so UI exceptions don't crash the engine
  var isRecordingGlobalError = false;
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('[FlutterError] ${details.exceptionAsString()}');
    if (isRecordingGlobalError) return;
    isRecordingGlobalError = true;
    try {
      AppDiagnosticLogService.instance.logError(
        tag: DiagnosticTag.ui,
        code: 'flutter-error',
        shortMessage: details.exceptionAsString(),
        details: details.stack?.toString().split('\n').take(4).join('\n'),
      );
    } finally {
      isRecordingGlobalError = false;
    }
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('[PlatformDispatcherError] $error');
    if (!isRecordingGlobalError) {
      isRecordingGlobalError = true;
      try {
        AppDiagnosticLogService.instance.logError(
          tag: DiagnosticTag.ui,
          code: 'unhandled-error',
          shortMessage: error.toString(),
          details: stack.toString().split('\n').take(4).join('\n'),
        );
      } finally {
        isRecordingGlobalError = false;
      }
    }
    return true; // Handled, prevent hard crash
  };

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    ).timeout(const Duration(milliseconds: 2500));

    if (!kIsWeb) {
      await RuntimeDeviceProfiler.instance
          .initialize()
          .timeout(const Duration(milliseconds: 500), onTimeout: () {});
      FirebaseFirestore.instance.settings = Settings(
        persistenceEnabled: true,
        cacheSizeBytes: RuntimeDeviceProfiler.instance.firestoreCacheMaxBytes,
      );
    }
    unawaited(_activateAppCheck());
    unawaited(AppDiagnosticLogService.instance.syncRemoteConfig());
  } catch (e) {
    debugPrint('[FirebaseInit] Running in local/test profile: $e');
  }

  // Stagger non-critical post-frame startup warmups sequentially (1.5s, 3.0s, 4.5s)
  // with strict 6s timeouts so cold-boot frames remain responsive on low-RAM devices.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    debugPrint('[Main] First UI frame rendered. Scheduling staggered warmups...');
    if (!kIsWeb && Platform.isIOS) {
      // On iOS, initialize AdService immediately after first frame so ATT prompt
      // and MobileAds initialization run right away without waiting behind AppCheck.
      unawaited(AdService.instance.initialize());
    }
    Future<void>.delayed(const Duration(milliseconds: 1500), () async {
      try {
        await PushNotificationService.instance
            .initialize(onNotificationTap: AppRouter.handleNotificationTap)
            .timeout(const Duration(seconds: 6));
      } catch (pushErr) {
        debugPrint('[FCM] PushNotificationService init notice: $pushErr');
      }
    });
    Future<void>.delayed(const Duration(milliseconds: 3000), () async {
      try {
        await FuelPriceService()
            .fetchLivePrices()
            .timeout(const Duration(seconds: 6));
      } catch (fuelErr) {
        debugPrint('[FuelPrice] Warmup notice: $fuelErr');
      }
    });
    Future<void>.delayed(const Duration(milliseconds: 4500), () async {
      if (kIsWeb || !Platform.isIOS) {
        try {
          await AdService.instance.initialize().timeout(const Duration(seconds: 6));
        } catch (adErr) {
          debugPrint('[AdService] Background init notice: $adErr');
        }
      }
    });
  });

  String startRoute = '/login';
  try {
    await AiConsentDialog.isConsentGranted().timeout(const Duration(milliseconds: 300));
    final cachedProfile = await NativeStorageService()
        .getString('cached_user_profile')
        .timeout(const Duration(milliseconds: 300));
    if (cachedProfile != null && cachedProfile.isNotEmpty) {
      final hasVerifiedPhone = cachedProfile.contains('"phone":"+') ||
          cachedProfile.contains('"phone": "+') ||
          RegExp(r'"phone"\s*:\s*"[0-9+]{7,}').hasMatch(cachedProfile);
      if (hasVerifiedPhone) {
        startRoute = '/';
      } else {
        await NativeStorageService().remove('cached_user_profile');
      }
    }
  } catch (storageErr) {
    debugPrint('[Main] Error reading cached session: $storageErr');
  }

  runApp(
    CustomMultiProvider(
      providers: [
        (child) => CustomChangeNotifierProvider<AuthProvider>(
              notifier: AuthProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<DriverProvider>(
              notifier: DriverProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<LocationProvider>(
              notifier: LocationProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<RideProvider>(
              notifier: RideProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<SafetyProvider>(
              notifier: SafetyProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<AdminProvider>(
              notifier: AdminProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<AiChatProvider>(
              notifier: AiChatProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<EarningsAdvisorProvider>(
              notifier: EarningsAdvisorProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<SafetyCheckProvider>(
              notifier: SafetyCheckProvider(),
              child: child,
            ),
        (child) => CustomChangeNotifierProvider<ThemeProvider>(
              notifier: ThemeProvider(),
              child: child,
            ),
      ],
      child: SwiftRideApp(initialRoute: startRoute),
    ),
  );
}

class SwiftRideApp extends StatefulWidget {
  final String? initialRoute;

  const SwiftRideApp({super.key, this.initialRoute});

  @override
  State<SwiftRideApp> createState() => _SwiftRideAppState();
}

class _SwiftRideAppState extends State<SwiftRideApp> with WidgetsBindingObserver {
  GlobalKey<NavigatorState> get _navigatorKey => AppRouter.navigatorKey;
  int _handledSignOutGen = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(PresenceService.instance.onAppLifecycleChanged(state));
  }

  bool _isAllowedExternalDeepLink(String? routeName) {
    if (routeName == null || routeName.isEmpty) return false;
    final uri = Uri.tryParse(routeName);
    if (uri == null) return false;
    // Only allow /track deep links from the OS; ignore Firebase Auth reCAPTCHA
    // callback links (e.g. com.googleusercontent.apps...://firebaseauth/link)
    // so they never push MainShellScreen on top of the OTP verification screen.
    return uri.path == '/track';
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) {
    final uriString = routeInformation.uri.toString();
    if (!_isAllowedExternalDeepLink(uriString)) {
      return SynchronousFuture<bool>(true);
    }
    return super.didPushRouteInformation(routeInformation);
  }

  @override
  Widget build(BuildContext context) {
    final themeProv = CustomChangeNotifierProvider.maybeOf<ThemeProvider>(context);
    final themeData = themeProv?.themeData ?? AppTheme.darkTheme;
    final themeMode = themeProv != null
        ? (themeProv.isDarkMode ? ThemeMode.dark : ThemeMode.light)
        : ThemeMode.dark;

    return CustomConsumer<AuthProvider>(
      builder: (context, auth, _) {
        final effectiveRoute = widget.initialRoute ?? AppRouter.initialRoute;
        final currentUid = auth.currentUser.id;
        final rideProv = CustomChangeNotifierProvider.maybeOf<RideProvider>(context);
        final activeRide = rideProv?.currentRide;
        final isActiveTrip = activeRide != null &&
            (activeRide.status == RideStatus.accepted ||
                activeRide.status == RideStatus.driverArrived ||
                activeRide.status == RideStatus.inProgress);
        if (currentUid.isNotEmpty) {
          unawaited(
            PresenceService.instance.startForUser(
              currentUid,
              activeRideId: isActiveTrip ? activeRide.id : null,
            ),
          );
        } else if (PresenceService.instance.currentUid != null) {
          unawaited(PresenceService.instance.stop());
        }

        if (auth.signOutGeneration != _handledSignOutGen) {
          _handledSignOutGen = auth.signOutGeneration;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _navigatorKey.currentState?.pushAndRemoveUntil(
              AppRouter.smoothRoute(
                const PhoneAuthScreen(),
                settings: const RouteSettings(name: '/login'),
              ),
              (route) => false,
            );
          });
        }

        return MaterialApp(
          navigatorKey: _navigatorKey,
          title: 'SwiftRide - 2% Commission Platform',
          debugShowCheckedModeBanner: false,
          theme: themeData,
          darkTheme: themeData,
          themeMode: themeMode,
          initialRoute: effectiveRoute,
          onGenerateInitialRoutes: (String initialRouteName) {
            return [
              AppRouter.onGenerateRoute(RouteSettings(name: initialRouteName)),
            ];
          },
          onGenerateRoute: AppRouter.onGenerateRoute,
          builder: (context, child) {
            if (child == null) return const SizedBox.shrink();
            return Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      child,
                      const GlobalIncomingRideOverlay(),
                    ],
                  ),
                ),
                const ReservedBottomAdBar(),
              ],
            );
          },
        );
      },
    );
  }
}