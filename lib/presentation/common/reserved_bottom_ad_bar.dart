import 'package:flutter/material.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../core/theme/design_tokens.dart';
import '../../providers/auth_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/ride_provider.dart';
import '../../services/ad_service.dart';
import 'ad_banner_widget.dart';

/// A reserved bottom ad slot that sits outside the map [PlatformView] surface.
///
/// Ensures zero hardware layer overlap with Google Maps on Mali GPUs (Infinix, Xiaomi),
/// prevents layout jumps by reserving an explicit, unobstructed bar, and strictly hides
/// during active driving for drivers, emergency SOS, or when the keyboard is open.
class ReservedBottomAdBar extends StatelessWidget {
  /// Only full-screen, non-map utility routes (e.g. AddressSearchScreen, Profile,
  /// Wallet, Settings) set this to `true` so maps stay 100% edge-to-edge.
  final bool isUtilityRoute;
  final String? routeName;

  const ReservedBottomAdBar({
    super.key,
    this.isUtilityRoute = false,
    this.routeName,
  });

  /// The reserved height for the bottom ad slot (50 dp banner + 10 dp padding/border).
  static const double barHeight = 60.0;

  @override
  Widget build(BuildContext context) {
    AuthProvider? auth;
    DriverProvider? driverProv;
    RideProvider? rideProv;

    try {
      auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
    } catch (_) {}

    try {
      driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    } catch (_) {}

    try {
      rideProv = CustomChangeNotifierProvider.of<RideProvider>(context);
    } catch (_) {}

    final isKeyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    final c = Theme.of(context).extension<AppColors>() ??
        (Theme.of(context).brightness == Brightness.dark ? AppColors.dark : AppColors.light);

    // Reserved explicit height includes system safe area inset so banner is never clipped to < 50dp
    final totalHeight = barHeight + bottomInset;

    return ListenableBuilder(
      listenable: Listenable.merge([
        AdService.instance.activeNativeAdSurfaces,
        RuntimeDeviceProfiler.instance,
      ]),
      builder: (context, child) {
        final profiler = RuntimeDeviceProfiler.instance;
        final isCriticalMemory = profiler.isCriticalLowRam;
        final activeNativeCount = AdService.instance.activeNativeAdSurfaces.value;

        // Evaluate centralized bottom-banner policy (global default-ON, muted on Native-Ad surfaces
        // or under critical survival-tier memory pressure to free Chromium WebView RAM)
        final policyAllows = AdVisibilityPolicy.shouldShowBannerAds(
          role: auth?.activeRole,
          tripStatus: rideProv?.currentRide?.status,
          isNavigationActive: rideProv?.isNavigationActive ?? false,
          isSosActive: rideProv?.activeSos != null,
          isDriverOnline: driverProv?.isOnline ?? false,
          isNativeAdSurfaceOpen: activeNativeCount > 0,
          routeName: routeName,
        );

        final shouldHide = isKeyboardOpen || isCriticalMemory || !policyAllows;

        return ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: shouldHide ? 0.0 : totalHeight,
            maxHeight: shouldHide ? 0.0 : double.infinity,
          ),
          child: Offstage(
            offstage: shouldHide,
            child: child,
          ),
        );
      },
      child: Container(
        key: const Key('reserved_bottom_ad_bar'),
        width: double.infinity,
        constraints: BoxConstraints(
          maxWidth: 600,
          minHeight: totalHeight,
        ),
        padding: const EdgeInsets.only(top: 8.0),
        decoration: BoxDecoration(
          color: c.surface,
          border: Border(
            top: BorderSide(color: c.border, width: 1.0),
          ),
        ),
        child: SafeArea(
          top: false,
          bottom: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: barHeight - 9.0),
            child: const Center(
              heightFactor: 1.0,
              child: AdBannerWidget(
                padding: EdgeInsets.zero,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
