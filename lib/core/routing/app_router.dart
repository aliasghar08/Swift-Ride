import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../provider/custom_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/driver_provider.dart';
import '../../services/fcm_service.dart';
import '../../services/push_notification_service.dart';
import '../../presentation/widgets/ride_chat_sheet.dart';
import '../../providers/ride_provider.dart';
import '../../domain/models/ride_status.dart';
import '../../domain/models/user_role.dart';
import '../../presentation/common/mode_app_bar.dart';
import '../../presentation/rider/rider_bidding_tab.dart';
import '../../presentation/rider/rider_home_screen.dart';
import '../../presentation/driver/driver_home_screen.dart';
import '../../presentation/driver/driver_demand_radar_screen.dart';
import '../../presentation/driver/driver_dashboard_screen.dart';
import '../../presentation/view_models/driver_view_model.dart';
import '../../presentation/admin/admin_dashboard_screen.dart';
import '../../presentation/common/shared_trip_screen.dart';
import '../../ai/ai.dart';
import '../../presentation/auth/phone_auth_screen.dart';
import '../../presentation/rider/ride_history_screen.dart';
import '../../presentation/profile/profile_screen.dart';

/// The central shell displaying the active role view (Rider, Driver, or Admin)
/// with the persistent top ModeAppBar.
class MainShellScreen extends StatefulWidget {
  const MainShellScreen({super.key});

  /// True while [DriverHomeScreen] Cockpit is mounted so [GlobalIncomingRideOverlay]
  /// avoids rendering a duplicate incoming ride card.
  static final ValueNotifier<bool> isDriverCockpitVisible =
      ValueNotifier<bool>(false);

  /// Allows [GlobalIncomingRideOverlay] to switch the Driver bottom nav tab
  /// (e.g., to `0` Cockpit on Accept) from any screen.
  static final ValueNotifier<int?> requestedDriverTab =
      ValueNotifier<int?>(null);

  @override
  State<MainShellScreen> createState() => _MainShellScreenState();
}

class _MainShellScreenState extends State<MainShellScreen> {
  /// Role we last restored state for, so a role switch re-runs restoration.
  UserRole? _restoredForRole;

  final FcmService _fcm = FcmService();
  String? _pushRegisteredFor;
  int _driverTabIndex = 0;
  int _passengerTabIndex = 0;
  String? _lastPassengerRideLifecycleKey;
  String? _seenOffersForRideId;
  final Set<String> _seenOfferIds = <String>{};

  void _onRequestedDriverTabChanged() {
    final target = MainShellScreen.requestedDriverTab.value;
    if (target == null) return;
    MainShellScreen.requestedDriverTab.value = null;
    if (mounted && _driverTabIndex != target) {
      setState(() => _driverTabIndex = target);
    }
  }

  @override
  void initState() {
    super.initState();
    MainShellScreen.requestedDriverTab.addListener(_onRequestedDriverTabChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);

    // Signed out: drop this device's token and cancel active Firestore streams so
    // it stops receiving the previous account's alerts or ride updates.
    if (auth.currentUser.id.isEmpty ||
        (auth.signOutGeneration > 0 && !auth.isAuthenticated)) {
      if (_pushRegisteredFor != null || _restoredForRole != null) {
        _pushRegisteredFor = null;
        _restoredForRole = null;
        _fcm.unregister();
        PushNotificationService.instance.removeCurrentTokenOnLogout();
        final rideProv = CustomChangeNotifierProvider.of<RideProvider>(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) rideProv.resetOnLogout();
        });
      }
      return;
    }

    final role = auth.activeRole;
    if (_restoredForRole == role) return;
    _restoredForRole = role;

    final rideProv = CustomChangeNotifierProvider.of<RideProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final asDriver = role == UserRole.driver;

    // Deferred: these notify listeners immediately, which is illegal during the
    // build phase.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Register this device for push. Without it `fcmTokens` stayed empty and
      // every backend push — SOS included — reached nobody.
      final uid = auth.currentUser.id;
      if (uid.isNotEmpty && _pushRegisteredFor != uid) {
        _pushRegisteredFor = uid;
        _fcm.onMessageOpened = (message) {
          debugPrint('[Shell] notification opened: type=${message.data['type']}');
          AppRouter.handleNotificationTap(message.data);
        };
        _fcm.initialize(userId: uid);
        PushNotificationService.instance.initialize(
          onNotificationTap: AppRouter.handleNotificationTap,
        );
      }

      driverProv.loadForUser(auth.currentUser.id);
      if (asDriver) {
        PushNotificationService.instance.ensurePermissionAndSyncToken(
          userId: auth.currentUser.id,
        );
        rideProv.watchAvailableRides();
      } else if (driverProv.isOnline) {
        // Keep incoming ride stream alive when an online driver browses Passenger mode.
        rideProv.watchAvailableRides();
      } else {
        rideProv.stopWatchingAvailableRides();
      }
      // Restore an in-flight trip after a relaunch, so backgrounding the app
      // mid-ride does not lose the live trip.
      rideProv.resumeActiveRide(auth.currentUser.id, asDriver: asDriver);
    });
  }

  @override
  void dispose() {
    MainShellScreen.requestedDriverTab.removeListener(_onRequestedDriverTabChanged);
    _fcm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CustomConsumer<AuthProvider>(
      builder: (context, auth, _) {
        if (auth.signOutGeneration > 0 && !auth.isAuthenticated) {
          return const PhoneAuthScreen();
        }

        return CustomConsumer<RideProvider>(
          builder: (context, rideProv, _) {
            final passengerRide = rideProv.currentRide;
            final isSearchingOffers = auth.activeRole == UserRole.passenger &&
                passengerRide?.status == RideStatus.requested;
            final lifecycleKey =
                '${passengerRide?.id}_${passengerRide?.status.name}';

            if (auth.activeRole == UserRole.passenger &&
                _lastPassengerRideLifecycleKey != lifecycleKey) {
              _lastPassengerRideLifecycleKey = lifecycleKey;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                if (isSearchingOffers) {
                  if (_passengerTabIndex != 1) {
                    setState(() => _passengerTabIndex = 1);
                  }
                } else {
                  if (passengerRide?.status == RideStatus.accepted) {
                    Navigator.of(context, rootNavigator: true)
                        .popUntil((r) => r.isFirst);
                  }
                  if (_passengerTabIndex != 0) {
                    setState(() => _passengerTabIndex = 0);
                  }
                }
              });
            }

            if (auth.activeRole == UserRole.passenger) {
              if (!isSearchingOffers) {
                _seenOffersForRideId = null;
                _seenOfferIds.clear();
              } else {
                final curRideId = passengerRide?.id;
                if (_seenOffersForRideId != curRideId) {
                  _seenOffersForRideId = curRideId;
                  _seenOfferIds.clear();
                }
                final currentOfferIds = rideProv.currentRideOffers.map((o) => o.id).toList();
                final hasNewOffer = currentOfferIds.any((id) => !_seenOfferIds.contains(id));
                if (hasNewOffer) {
                  _seenOfferIds.addAll(currentOfferIds);
                  if (_passengerTabIndex != 1) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!mounted) return;
                      HapticFeedback.mediumImpact();
                      setState(() => _passengerTabIndex = 1);
                    });
                  }
                }
              }
            }

            Widget activeView;
            switch (auth.activeRole) {
              case UserRole.driver:
              case UserRole.both:
                // CRITICAL GPU RULE: Never keep two NativePlatformMap instances mounted
                // simultaneously in an IndexedStack. Conditionally mount only the active tab.
                activeView = switch (_driverTabIndex) {
                  1 => DriverDemandRadarScreen(
                      onNavigateToHotspot: (hotspot) {
                        DriverViewModel().setTargetHotspot(hotspot);
                        setState(() => _driverTabIndex = 0);
                      },
                    ),
                  2 => DriverDashboardScreen(
                      onSwitchOuterTab: (idx) =>
                          setState(() => _driverTabIndex = idx),
                    ),
                  _ => const DriverHomeScreen(),
                };
                break;
              case UserRole.admin:
                activeView = const AdminDashboardScreen();
                break;
              case UserRole.passenger:
                // CRITICAL GPU RULE: Unmount RiderHomeScreen's NativePlatformMap while
                // Live Bids tab is active.
                activeView = (isSearchingOffers && _passengerTabIndex == 1)
                    ? const RiderBiddingTab()
                    : const RiderHomeScreen();
                break;
            }

            final offersCount = rideProv.currentRideOffers.length;
            final Widget? bottomNav;
            if (auth.activeRole == UserRole.driver ||
                auth.activeRole == UserRole.both) {
              bottomNav = NavigationBar(
                selectedIndex: _driverTabIndex,
                height: 62,
                onDestinationSelected: (idx) =>
                    setState(() => _driverTabIndex = idx),
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.directions_car_outlined),
                    selectedIcon: Icon(Icons.directions_car_rounded),
                    label: 'Cockpit',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.radar_rounded),
                    selectedIcon: Icon(Icons.radar_rounded),
                    label: 'Radar',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.dashboard_outlined),
                    selectedIcon: Icon(Icons.dashboard_rounded),
                    label: 'Dashboard',
                  ),
                ],
              );
            } else if (isSearchingOffers) {
              bottomNav = NavigationBar(
                selectedIndex: _passengerTabIndex.clamp(0, 1),
                height: 62,
                onDestinationSelected: (idx) =>
                    setState(() => _passengerTabIndex = idx),
                destinations: [
                  const NavigationDestination(
                    icon: Icon(Icons.map_outlined),
                    selectedIcon: Icon(Icons.map_rounded),
                    label: 'Ride',
                  ),
                  NavigationDestination(
                    icon: Badge(
                      isLabelVisible: offersCount > 0,
                      label: Text('$offersCount'),
                      child: const Icon(Icons.local_offer_outlined),
                    ),
                    selectedIcon: Badge(
                      isLabelVisible: offersCount > 0,
                      label: Text('$offersCount'),
                      child: const Icon(Icons.local_offer_rounded),
                    ),
                    label: 'Live Bids',
                  ),
                ],
              );
            } else {
              bottomNav = null;
            }

            return Scaffold(
              appBar: const ModeAppBar(title: 'SwiftRide'),
              body: activeView,
              bottomNavigationBar: bottomNav,
            );
          },
        );
      },
    );
  }
}

/// Pure Flutter route generator supporting the main app shell, phone auth, and deep-linked trip tracking.
class AppRouter {
  static const String initialRoute = '/';
  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  /// Handles notification tap routing for ride dispatch, offers, and safety alerts.
  static void handleNotificationTap(Map<String, dynamic> data) {
    debugPrint('[NotificationTap] Routing payload: $data');
    final type = data['type']?.toString();
    final rideId = data['rideId']?.toString();

    final context = navigatorKey.currentContext;
    if (context != null) {
      if (type == 'NEW_RIDE_REQUEST' || type == 'RIDE_REQUEST') {
        try {
          final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
          if (auth.activeRole != UserRole.driver) {
            auth.switchRole(UserRole.driver);
          }
        } catch (_) {}
      }
    }

    if (type == 'NEW_CHAT_MESSAGE' && rideId != null) {
      navigatorKey.currentState?.pushNamedAndRemoveUntil('/', (route) => false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = navigatorKey.currentContext;
        if (ctx != null) {
          try {
            final auth = CustomChangeNotifierProvider.of<AuthProvider>(ctx);
            final currentUserId = auth.currentUser.id;
            final isDriver = auth.activeRole == UserRole.driver;
            RideChatSheet.show(
              ctx,
              rideId: rideId,
              currentUserId: currentUserId,
              currentUserRole: isDriver ? 'driver' : 'rider',
              otherUserName: isDriver ? 'Passenger' : 'Driver',
              otherUserId: '',
            );
          } catch (_) {}
        }
      });
      return;
    }

    // Route active ride / dispatch / offer notifications to active screen
    if (type == 'NEW_RIDE_REQUEST' ||
        type == 'COUNTER_OFFER' ||
        type == 'OFFER_ACCEPTED' ||
        type == 'DRIVER_ARRIVED' ||
        type == 'SAFETY_ALERT' ||
        type == 'SOS' ||
        type == 'RIDE_REQUEST' ||
        rideId != null) {
      navigatorKey.currentState?.pushNamedAndRemoveUntil('/', (route) => false);
    }
  }

  /// Smooth fade + gentle slide transition for pushReplacement and route navigation.
  static Route<T> smoothRoute<T>(
    Widget page, {
    RouteSettings? settings,
  }) {
    return PageRouteBuilder<T>(
      settings: settings,
      transitionDuration: const Duration(milliseconds: 260),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (context, animation, secondaryAnimation) => page,
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        final offsetAnimation = Tween<Offset>(
          begin: const Offset(0.03, 0.0),
          end: Offset.zero,
        ).animate(curved);
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: offsetAnimation,
            child: child,
          ),
        );
      },
    );
  }

  static Route<dynamic> onGenerateRoute(RouteSettings settings) {
    final rawName = settings.name ?? '/';
    final uri = Uri.parse(rawName);

    if (uri.path == '/login' ||
        uri.path == '/auth' ||
        uri.path == '/link' ||
        rawName.contains('firebaseauth') ||
        rawName.contains('googleusercontent') ||
        rawName.contains('deep_link_id')) {
      return smoothRoute(
        const PhoneAuthScreen(),
        settings: settings,
      );
    }

    if (uri.path == '/track') {
      final token = uri.queryParameters['token'];
      return smoothRoute(
        SharedTripScreen(token: token),
        settings: settings,
      );
    }

    if (uri.path == '/ai-chat') {
      return smoothRoute(
        const AiChatScreen(),
        settings: settings,
      );
    }

    if (uri.path == '/earnings-advisor') {
      return smoothRoute(
        const EarningsAdvisorScreen(),
        settings: settings,
      );
    }

    if (uri.path == '/history') {
      return smoothRoute(
        const RideHistoryScreen(),
        settings: settings,
      );
    }

    if (uri.path == '/profile') {
      return smoothRoute(
        const ProfileScreen(),
        settings: settings,
      );
    }

    return smoothRoute(
      const MainShellScreen(),
      settings: settings,
    );
  }
}

