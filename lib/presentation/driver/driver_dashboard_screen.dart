import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../../ai/presentation/dialogs/ai_consent_dialog.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/services/app_diagnostic_log_service.dart';
import '../../core/theme/app_theme.dart';
import '../common/in_scaffold_error_log_banner.dart';
import '../common/inline_diagnostic_strip.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/theme/theme_provider.dart';
import '../../core/utils/currency_formatter.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../domain/models/driver_vehicle_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../../providers/driver_provider.dart';
import '../../providers/ride_provider.dart';
import '../../services/ad_service.dart';
import '../../services/driver_khata_service.dart';
import '../../services/firestore/firestore_driver_service.dart';
import '../common/native_ad_card_widget.dart';
import '../common/staggered_animation.dart';
import '../rider/ride_history_screen.dart';
import '../view_models/driver_view_model.dart';
import '../view_models/responsive_layout_helper.dart';
import 'widgets/driver_khata_sheet.dart';
import 'widgets/driver_status_credibility_dialog.dart';
import 'widgets/vehicle_garage_sheet.dart';

/// Dedicated non-map Driver Dashboard tab with 4 inner tabs:
/// Overview, Garage, Earnings, and Account.
///
/// Never mounts a [NativePlatformMap] so MediaTek / Android single-surface
/// GPU stability is preserved.
class DriverDashboardScreen extends StatefulWidget {
  final int initialTabIndex;
  final ValueChanged<int>? onSwitchOuterTab;

  const DriverDashboardScreen({
    super.key,
    this.initialTabIndex = 0,
    this.onSwitchOuterTab,
  });

  @override
  State<DriverDashboardScreen> createState() => _DriverDashboardScreenState();
}

class _DriverDashboardScreenState extends State<DriverDashboardScreen>
    with SingleTickerProviderStateMixin {
  final DriverViewModel _viewModel = DriverViewModel();
  late final TabController _tabController;
  bool _garageBusy = false;
  String? _garageError;
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 4,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 3),
    );
    AdService.instance.pushNativeAdSurface();
  }

  @override
  void dispose() {
    _tabController.dispose();
    AdService.instance.popNativeAdSurface();
    _viewModel.dispose();
    super.dispose();
  }

  Future<void> _refreshDashboard(DriverProvider driverProv) async {
    final uid = driverProv.driverProfile.userId;
    if (uid.isEmpty || _isRefreshing) return;
    setState(() => _isRefreshing = true);
    try {
      await driverProv.loadForUser(uid);
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  IconData _iconForVehicleType(String? rawType) {
    switch ((rawType ?? '').trim().toLowerCase()) {
      case 'bike':
      case 'motorcycle':
      case 'motorbike':
        return Icons.two_wheeler_rounded;
      case 'rikshaw':
      case 'rickshaw':
      case 'auto':
        return Icons.electric_rickshaw_rounded;
      case 'sevenseater':
      case 'seven_seater':
      case '7seater':
      case 'van':
      case 'suv':
        return Icons.airport_shuttle_rounded;
      default:
        return Icons.directions_car_rounded;
    }
  }

  String _categoryLabelForType(String? rawType) {
    switch ((rawType ?? '').trim().toLowerCase()) {
      case 'bike':
      case 'motorcycle':
      case 'motorbike':
        return 'Bike / Moto';
      case 'rikshaw':
      case 'rickshaw':
      case 'auto':
        return 'Auto Rickshaw';
      case 'sevenseater':
      case 'seven_seater':
      case '7seater':
      case 'van':
      case 'suv':
        return '7-Seater Van';
      default:
        return 'Car (4-Seat)';
    }
  }

  String _dispatchScopeForType(String? rawType, {required bool acceptsStandardCar}) {
    switch ((rawType ?? '').trim().toLowerCase()) {
      case 'bike':
        return 'Receives Bike / Moto requests only';
      case 'rikshaw':
        return 'Receives Auto Rickshaw requests only';
      case 'sevenseater':
        return acceptsStandardCar
            ? 'Receives 7-Seater Van & 4-Seat Car requests'
            : 'Receives 7-Seater Van requests only';
      default:
        return 'Receives Car (4-Seat) requests';
    }
  }

  Color _parseColorHex(String? hex, {Color fallback = const Color(0xFF334155)}) {
    if (hex == null || hex.isEmpty) return fallback;
    final clean = hex.replaceFirst('#', '');
    if (clean.length == 6) {
      final parsed = int.tryParse('FF$clean', radix: 16);
      if (parsed != null) return Color(parsed);
    }
    return fallback;
  }

  /// Resolves a [DriverVehicle] list for display even if the `/vehicles` stream
  /// hasn't emitted yet but flat root `driver.vehicle` is configured.
  List<DriverVehicle> _effectiveVehicles(DriverProvider driverProv) {
    if (driverProv.vehicles.isNotEmpty) {
      return driverProv.vehicles;
    }
    final d = driverProv.driverProfile;
    if (!d.vehicle.isConfigured) return const <DriverVehicle>[];
    final vType = VehicleType.values.firstWhere(
      (t) => t.name.toLowerCase() == d.vehicle.type.toLowerCase(),
      orElse: () => VehicleType.car,
    );
    return [
      DriverVehicle(
        id: d.activeVehicleId ?? 'active_root',
        vehicleType: vType,
        makeModel: '${d.vehicle.make} ${d.vehicle.model}'.trim(),
        plateNumber: d.vehicle.plate,
        color: d.vehicle.color.isNotEmpty ? d.vehicle.color : 'Standard',
        year: d.vehicle.year,
        hasAc: d.vehicle.hasAc,
        seats: d.vehicle.seats,
        isVehicleVerified: d.isVerified,
        isActive: true,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final layout = ResponsiveLayoutHelper(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final rideProv = CustomChangeNotifierProvider.maybeOf<RideProvider>(context);
    final driver = driverProv.driverProfile;
    final vehicles = _effectiveVehicles(driverProv);
    final hasActiveRide = rideProv?.activeRide != null;

    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) {
        return Container(
          color: c.canvas,
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                _buildTopNavbar(context, layout, c, driverProv, vehicles.length),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    layout.horizontalPadding,
                    6,
                    layout.horizontalPadding,
                    0,
                  ),
                  child: const InScaffoldErrorLogBanner.global(),
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildOverviewTab(
                        context,
                        layout,
                        c,
                        driverProv,
                        driver,
                        vehicles,
                      ),
                      _buildGarageTab(
                        context,
                        layout,
                        c,
                        driverProv,
                        driver,
                        vehicles,
                        hasActiveRide,
                      ),
                      _buildEarningsTab(
                        context,
                        layout,
                        c,
                        driverProv,
                        driver,
                      ),
                      _buildAccountTab(
                        context,
                        layout,
                        c,
                        driverProv,
                        driver,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopNavbar(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    DriverProvider driverProv,
    int vehicleCount,
  ) {
    final syncState = driverProv.onlineSyncState;
    final Color statusColor = switch (syncState) {
      OnlineSyncState.onlineLive => AppTheme.emeraldGreen,
      OnlineSyncState.onlineSyncing => AppTheme.amberWarning,
      OnlineSyncState.offline => c.textMuted,
    };
    final String statusLabel = switch (syncState) {
      OnlineSyncState.onlineLive => 'ONLINE • Live GPS',
      OnlineSyncState.onlineSyncing => 'ONLINE • Syncing…',
      OnlineSyncState.offline => 'OFFLINE',
    };

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              layout.horizontalPadding,
              layout.scale(10),
              layout.horizontalPadding,
              layout.scale(8),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                Text(
                  'Driver Dashboard',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: layout.fontSize(18),
                    letterSpacing: -0.3,
                  ),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Text(
                        '2% Fee',
                        style: TextStyle(
                          color: AppTheme.emeraldGreen,
                          fontWeight: FontWeight.w700,
                          fontSize: layout.fontSize(11),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: statusColor.withValues(alpha: 0.45)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: statusColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            statusLabel,
                            style: TextStyle(
                              color: statusColor,
                              fontWeight: FontWeight.w700,
                              fontSize: layout.fontSize(11),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Refresh Dashboard',
                      onPressed: _isRefreshing ? null : () => _refreshDashboard(driverProv),
                      icon: _isRefreshing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(Icons.refresh_rounded, color: c.textPrimary, size: 20),
                    ),
                  ],
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabController,
            isScrollable: layout.isCompact,
            tabAlignment: layout.isCompact ? TabAlignment.start : TabAlignment.fill,
            indicatorColor: AppTheme.accentCyan,
            indicatorWeight: 3,
            labelColor: AppTheme.accentCyan,
            unselectedLabelColor: c.textMuted,
            labelStyle: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: layout.fontSize(12),
            ),
            tabs: [
              const Tab(
                icon: Icon(Icons.space_dashboard_rounded, size: 18),
                text: 'Overview',
              ),
              Tab(
                icon: Badge(
                  isLabelVisible: vehicleCount > 0,
                  label: Text('$vehicleCount'),
                  backgroundColor: AppTheme.emeraldGreen,
                  child: const Icon(Icons.directions_car_rounded, size: 18),
                ),
                text: 'Garage',
              ),
              const Tab(
                icon: Icon(Icons.account_balance_wallet_rounded, size: 18),
                text: 'Earnings',
              ),
              const Tab(
                icon: Icon(Icons.verified_user_rounded, size: 18),
                text: 'Account',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTabScrollView(
    ResponsiveLayoutHelper layout,
    List<Widget> children,
  ) {
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        layout.horizontalPadding,
        layout.scale(14),
        layout.horizontalPadding,
        layout.scale(24),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: layout.maxCardWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }

  Widget _cardContainer(
    AppColors c,
    ResponsiveLayoutHelper layout, {
    required Widget child,
    Color? borderColor,
  }) {
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: EdgeInsets.all(layout.scale(14)),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: borderColor ?? c.border),
        ),
        child: child,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: OVERVIEW
  // ---------------------------------------------------------------------------
  Widget _buildOverviewTab(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    DriverProvider driverProv,
    DriverProfile driver,
    List<DriverVehicle> vehicles,
  ) {
    final activeVehicle = driverProv.activeVehicle ?? (vehicles.isNotEmpty ? vehicles.first : null);

    return _buildTabScrollView(layout, [
      // 1. Driver Status & Availability Card
      _cardContainer(
        c,
        layout,
        borderColor: driverProv.isOnline
            ? AppTheme.emeraldGreen.withValues(alpha: 0.45)
            : c.border,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  driverProv.isOnline
                      ? Icons.wifi_tethering_rounded
                      : Icons.pause_circle_outline_rounded,
                  color: driverProv.isOnline ? AppTheme.emeraldGreen : c.textMuted,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    driverProv.isOnline
                        ? 'Online • Live GPS Dispatch'
                        : 'Offline • Alerts Paused',
                    style: TextStyle(
                      color: c.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: layout.fontSize(14.5),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              driverProv.isOnline
                  ? 'Receiving ride requests within 5 km, even when the app is closed, until you switch Offline.'
                  : 'Ride alerts and background GPS are paused until you switch back Online.',
              style: TextStyle(
                color: c.textMuted,
                fontSize: layout.fontSize(12),
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.onSwitchOuterTab != null)
                  OutlinedButton.icon(
                    onPressed: () => widget.onSwitchOuterTab!(0),
                    icon: const Icon(Icons.map_rounded, size: 16),
                    label: const Text('Go to Cockpit'),
                  ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: driverProv.isOnline
                        ? c.surfaceRaised
                        : AppTheme.emeraldGreen,
                    foregroundColor: driverProv.isOnline ? c.textPrimary : Colors.white,
                  ),
                  onPressed: () async {
                    final targetOnline = !driverProv.isOnline;
                    final confirmed = await DriverStatusCredibilityDialog.show(
                      context,
                      isGoingOnline: targetOnline,
                    );
                    if (confirmed != true || !context.mounted) return;
                    final err = await driverProv.toggleOnline(targetOnline);
                    if (err != null && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(err)),
                      );
                    }
                  },
                  icon: Icon(
                    driverProv.isOnline ? Icons.power_settings_new_rounded : Icons.play_arrow_rounded,
                    size: 16,
                  ),
                  label: Text(driverProv.isOnline ? 'Switch Offline' : 'Switch Online'),
                ),
              ],
            ),
          ],
        ),
      ),
      SizedBox(height: layout.scale(12)),

      // 2. Performance & Fee Summary Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: _buildStatBox(
                    context,
                    layout,
                    label: 'Total Rides',
                    subtitle: 'Completed trips',
                    value: '${driver.totalRides}',
                    icon: Icons.check_circle_outline,
                    index: 0,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildStatBox(
                    context,
                    layout,
                    label: 'Rating',
                    subtitle: 'Passenger avg',
                    value: '★ ${driver.rating.toStringAsFixed(1)}',
                    icon: Icons.star_border,
                    index: 1,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildStatBox(
                    context,
                    layout,
                    label: 'Saved Fees',
                    subtitle: 'vs. 20% apps',
                    value: CurrencyFormatter.format(driver.totalEarnings * 0.18),
                    icon: Icons.savings_outlined,
                    index: 2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.emeraldGreen.withValues(alpha: 0.3)),
              ),
              child: Text(
                'Fixed 2% Platform Fee (Always) — You keep 98% of every fare.',
                style: TextStyle(
                  color: AppTheme.emeraldGreen,
                  fontWeight: FontWeight.w700,
                  fontSize: layout.fontSize(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _tabController.animateTo(2),
                icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                label: const Text('View Earnings Details'),
              ),
            ),
          ],
        ),
      ),
      SizedBox(height: layout.scale(12)),

      // 3. Active Vehicle Selection Card (ALWAYS SHOWN — even when vehicles.length == 1)
      _buildOverviewVehicleCard(context, layout, c, driver, vehicles, activeVehicle),
      SizedBox(height: layout.scale(12)),

      // 4. Verification Status Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Verification Status',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(14.5),
              ),
            ),
            const SizedBox(height: 10),
            _buildVerificationRow(
              c,
              layout,
              title: 'CNIC (Required to Go Online)',
              status: driverProv.isCnicVerified ? 'Verified' : 'Action Needed',
              isDone: driverProv.isCnicVerified,
              description: driverProv.isCnicVerified
                  ? 'Your Pakistani CNIC is verified for live dispatch.'
                  : 'Upload front and back CNIC photos to unlock online dispatch.',
            ),
            const Divider(height: 18),
            _buildVerificationRow(
              c,
              layout,
              title: 'Driving License (Optional Boost)',
              status: driverProv.isLicenseVerified
                  ? 'Verified Captain'
                  : 'Not Uploaded — Optional',
              isDone: driverProv.isLicenseVerified,
              isOptional: !driverProv.isLicenseVerified,
              description:
                  'Adds the emerald "Verified Captain" badge on passenger offer cards.',
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).pushNamed('/driver-verification'),
              icon: const Icon(Icons.verified_user_outlined, size: 16),
              label: const Text('Manage Verification'),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget _buildOverviewVehicleCard(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    DriverProfile driver,
    List<DriverVehicle> vehicles,
    DriverVehicle? activeVehicle,
  ) {
    final count = vehicles.length;
    if (activeVehicle == null) {
      return _cardContainer(
        c,
        layout,
        borderColor: AppTheme.amberWarning.withValues(alpha: 0.6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.warning_amber_rounded, color: AppTheme.amberWarning, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Active Vehicle • My Garage (0 of 5)',
                    style: TextStyle(
                      color: c.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: layout.fontSize(14.5),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'No vehicle added yet — Add a vehicle to go online and accept rides.',
              style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(12.5)),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.emeraldGreen,
                foregroundColor: Colors.white,
              ),
              onPressed: () => VehicleGarageSheet.showVehicleForm(
                context,
                driverId: driver.userId,
              ),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('+ Add First Vehicle'),
            ),
          ],
        ),
      );
    }

    final selectionBadge = count <= 1
        ? 'Active • Auto-selected (only vehicle in garage)'
        : 'Active for Dispatch';

    return _cardContainer(
      c,
      layout,
      borderColor: AppTheme.emeraldGreen.withValues(alpha: 0.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Active Vehicle • My Garage',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: layout.fontSize(14.5),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: c.surfaceRaised,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
                child: Text(
                  '$count of 5',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: layout.fontSize(11),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppTheme.emeraldGreen.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.emeraldGreen.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                const Icon(Icons.check_circle_rounded, color: AppTheme.emeraldGreen, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    selectionBadge,
                    style: TextStyle(
                      color: AppTheme.emeraldGreen,
                      fontWeight: FontWeight.w700,
                      fontSize: layout.fontSize(12),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _buildVehicleSpecsBlock(c, layout, activeVehicle, driver.acceptsStandardCarRides),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _tabController.animateTo(1),
                icon: const Icon(Icons.garage_rounded, size: 16),
                label: Text('Manage Garage ($count)'),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.accentCyan,
                  foregroundColor: AppTheme.primaryNavy,
                ),
                onPressed: count >= 5
                    ? null
                    : () => VehicleGarageSheet.showVehicleForm(
                          context,
                          driverId: driver.userId,
                        ),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('+ Add Vehicle'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 2: GARAGE
  // ---------------------------------------------------------------------------
  Widget _buildGarageTab(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    DriverProvider driverProv,
    DriverProfile driver,
    List<DriverVehicle> vehicles,
    bool hasActiveRide,
  ) {
    final count = vehicles.length;
    final activeVehicle = driverProv.activeVehicle ?? (vehicles.isNotEmpty ? vehicles.first : null);

    return _buildTabScrollView(layout, [
      // Summary Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'My Garage ($count of 5 vehicles)',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(15),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'When you have 1 vehicle, Swift Ride selects it automatically for dispatch. Add up to 5 vehicles (Bike, Auto Rickshaw, Car, or 7-Seater) and switch between them before accepting rides.',
              style: TextStyle(
                color: c.textMuted,
                fontSize: layout.fontSize(12),
                height: 1.35,
              ),
            ),
          ],
        ),
      ),
      if (hasActiveRide) ...[
        SizedBox(height: layout.scale(10)),
        _cardContainer(
          c,
          layout,
          borderColor: AppTheme.amberWarning.withValues(alpha: 0.6),
          child: Row(
            children: [
              const Icon(Icons.lock_clock_rounded, color: AppTheme.amberWarning, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Active Ride in Progress — Finish your current trip before switching or deleting vehicles so the passenger sees the correct plate and category.',
                  style: TextStyle(
                    color: AppTheme.amberWarning,
                    fontWeight: FontWeight.w600,
                    fontSize: layout.fontSize(12),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
      if (_garageError != null) ...[
        SizedBox(height: layout.scale(10)),
        InlineDiagnosticStrip(
          level: AppLogLevel.error,
          code: 'garage-error',
          message: _garageError!,
          onDismiss: () => setState(() => _garageError = null),
        ),
      ],
      SizedBox(height: layout.scale(12)),

      if (vehicles.isEmpty)
        _cardContainer(
          c,
          layout,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'No Vehicles Registered',
                style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: layout.fontSize(14),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Add your Bike, Auto Rickshaw, Car, or 7-Seater Van to go online and accept passenger requests.',
                style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(12)),
              ),
            ],
          ),
        )
      else
        ...vehicles.map(
          (v) => Padding(
            padding: EdgeInsets.only(bottom: layout.scale(10)),
            child: _buildGarageVehicleCard(
              context,
              layout,
              c,
              driverProv,
              driver,
              v,
              totalCount: count,
              hasActiveRide: hasActiveRide,
            ),
          ),
        ),

      // Cross-Dispatch Rules Card
      if (activeVehicle != null) ...[
        SizedBox(height: layout.scale(4)),
        _cardContainer(
          c,
          layout,
          child: activeVehicle.vehicleType == VehicleType.sevenSeater
              ? SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: driver.acceptsStandardCarRides,
                  activeThumbColor: AppTheme.emeraldGreen,
                  title: Text(
                    'Also accept 4-seat Car requests',
                    style: TextStyle(
                      color: c.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: layout.fontSize(13.5),
                    ),
                  ),
                  subtitle: Text(
                    'Receive standard 4-seat Car requests in addition to 7-Seater Van trips.',
                    style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(12)),
                  ),
                  onChanged: (val) => driverProv.setAcceptsStandardCarRides(val),
                )
              : Row(
                  children: [
                    Icon(
                      _iconForVehicleType(activeVehicle.vehicleType.name),
                      color: AppTheme.accentCyan,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        activeVehicle.vehicleType == VehicleType.bike
                            ? 'Bike / Moto accounts only receive Bike / Moto requests (car dispatch is turned off automatically).'
                            : _dispatchScopeForType(
                                activeVehicle.vehicleType.name,
                                acceptsStandardCar: driver.acceptsStandardCarRides,
                              ),
                        style: TextStyle(
                          color: c.textMuted,
                          fontSize: layout.fontSize(12),
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ],
      SizedBox(height: layout.scale(14)),

      // Footer Add Vehicle CTA
      SizedBox(
        height: layout.touchTarget(48),
        child: ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.emeraldGreen,
            foregroundColor: Colors.white,
          ),
          onPressed: _garageBusy || count >= 5
              ? null
              : () => VehicleGarageSheet.showVehicleForm(
                    context,
                    driverId: driver.userId,
                  ),
          icon: const Icon(Icons.add_rounded),
          label: Text(
            count >= 5
                ? 'Garage limit reached (5 of 5)'
                : (count == 0 ? '+ Add First Vehicle' : '+ Add Another Vehicle'),
          ),
        ),
      ),
    ]);
  }

  Widget _buildGarageVehicleCard(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    DriverProvider driverProv,
    DriverProfile driver,
    DriverVehicle v, {
    required int totalCount,
    required bool hasActiveRide,
  }) {
    final isSelected = v.isActive || driver.activeVehicleId == v.id || totalCount == 1;
    final activeText = totalCount == 1
        ? 'Active • Auto-selected'
        : 'Active • Selected for Dispatch';

    return _cardContainer(
      c,
      layout,
      borderColor: isSelected ? AppTheme.emeraldGreen : c.border,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isSelected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                color: isSelected ? AppTheme.emeraldGreen : c.textMuted,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${v.makeModel} (${v.year})',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: layout.fontSize(14.5),
                  ),
                ),
              ),
              if (isSelected) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      activeText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.emeraldGreen,
                        fontWeight: FontWeight.w700,
                        fontSize: layout.fontSize(10.5),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          _buildVehicleSpecsBlock(c, layout, v, driver.acceptsStandardCarRides),
          const SizedBox(height: 10),
          if (!isSelected && totalCount > 1) ...[
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.accentCyan,
                  foregroundColor: AppTheme.primaryNavy,
                ),
                onPressed: _garageBusy || hasActiveRide
                    ? null
                    : () async {
                        setState(() {
                          _garageBusy = true;
                          _garageError = null;
                        });
                        try {
                          await driverProv.setActiveVehicle(v.id);
                        } catch (e) {
                          if (mounted) {
                            setState(() => _garageError = e.toString().replaceFirst('Exception: ', ''));
                          }
                        } finally {
                          if (mounted) setState(() => _garageBusy = false);
                        }
                      },
                child: const Text('Use This Vehicle'),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _garageBusy
                      ? null
                      : () => VehicleGarageSheet.showVehicleForm(
                            context,
                            driverId: driver.userId,
                            existing: v,
                          ),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Edit'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.sunsetCoral,
                  ),
                  onPressed: _garageBusy
                      ? null
                      : () async {
                          if (hasActiveRide) {
                            setState(() => _garageError = 'Finish your active ride before deleting a vehicle.');
                            return;
                          }
                          if (isSelected && driverProv.isOnline) {
                            setState(() => _garageError = 'Go offline or switch vehicles before deleting your active vehicle.');
                            return;
                          }
                          setState(() {
                            _garageBusy = true;
                            _garageError = null;
                          });
                          try {
                            await FirestoreDriverService().deleteDriverVehicle(driver.userId, v.id);
                          } catch (e) {
                            if (mounted) {
                              setState(() => _garageError = e.toString().replaceFirst('Exception: ', ''));
                            }
                          } finally {
                            if (mounted) setState(() => _garageBusy = false);
                          }
                        },
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('Delete'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVehicleSpecsBlock(
    AppColors c,
    ResponsiveLayoutHelper layout,
    DriverVehicle v,
    bool acceptsStandardCar,
  ) {
    final categoryLabel = _categoryLabelForType(v.vehicleType.name);
    final seatLabel = '${v.seats} Passenger ${v.seats == 1 ? 'Seat' : 'Seats'}';
    final acLabel = v.hasAc ? 'AC Equipped' : 'No AC';
    final dispatchText = _dispatchScopeForType(
      v.vehicleType.name,
      acceptsStandardCar: acceptsStandardCar,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: AppTheme.emeraldGreen.withValues(alpha: 0.14),
              child: Icon(
                _iconForVehicleType(v.vehicleType.name),
                color: AppTheme.emeraldGreen,
                size: 19,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${v.makeModel} (${v.year})',
                    style: TextStyle(
                      color: c.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: layout.fontSize(14),
                    ),
                  ),
                  Text(
                    categoryLabel,
                    style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(12)),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _specChip(c, layout, Icons.confirmation_number_outlined, v.plateNumber),
            _specChipWithDot(c, layout, v.color, _parseColorHex(v.colorHex)),
            _specChip(c, layout, Icons.event_seat_outlined, seatLabel),
            _specChip(c, layout, Icons.ac_unit_rounded, acLabel),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          dispatchText,
          style: TextStyle(
            color: c.textMuted,
            fontSize: layout.fontSize(12),
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _specChip(
    AppColors c,
    ResponsiveLayoutHelper layout,
    IconData icon,
    String text,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: c.textMuted),
          const SizedBox(width: 4),
          Text(
            text,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: layout.fontSize(11.5),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _specChipWithDot(
    AppColors c,
    ResponsiveLayoutHelper layout,
    String text,
    Color dotColor,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white54, width: 0.8),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: layout.fontSize(11.5),
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 3: EARNINGS
  // ---------------------------------------------------------------------------
  Widget _buildEarningsTab(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    DriverProvider driverProv,
    DriverProfile driver,
  ) {
    final earnings = driverProv.earnings;
    final available = driverProv.availablePayoutBalance;
    final pending = earnings?.committedPayouts ?? 0.0;
    final paidOut = earnings?.paidOut ?? 0.0;
    final todayEarnings = earnings?.todayEarnings ?? 0.0;
    final totalGross = earnings?.totalEarnings ?? driver.totalEarnings;
    final platformFeePaid = totalGross * driverProv.effectivePlatformFeeRate;
    final savedVs20 = totalGross * 0.18;

    return _buildTabScrollView(layout, [
      // Balance & Payout Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Balance & Payouts',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(15),
              ),
            ),
            const SizedBox(height: 10),
            _buildMetricLine(
              c,
              layout,
              title: 'Available to Withdraw',
              caption: 'Cleared earnings ready for JazzCash, EasyPaisa, or Raast transfer',
              value: CurrencyFormatter.format(available),
              highlight: true,
            ),
            const Divider(height: 16),
            _buildMetricLine(
              c,
              layout,
              title: 'Pending / Committed Payouts',
              caption: 'Withdrawal requests currently processing',
              value: CurrencyFormatter.format(pending),
            ),
            const Divider(height: 16),
            _buildMetricLine(
              c,
              layout,
              title: 'Total Paid Out',
              caption: 'Cumulative earnings transferred to your wallet or bank',
              value: CurrencyFormatter.format(paidOut),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: layout.touchTarget(48),
              child: ElevatedButton.icon(
                icon: const Icon(Icons.account_balance_wallet, color: AppTheme.primaryNavy),
                label: Text(
                  'Withdraw Earnings (${CurrencyFormatter.format(available)})',
                  overflow: TextOverflow.ellipsis,
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.accentCyan,
                  foregroundColor: AppTheme.primaryNavy,
                ),
                onPressed: _viewModel.isProcessingPayout || available <= 0
                    ? null
                    : () => _showPayoutSheet(driver, available),
              ),
            ),
          ],
        ),
      ),
      SizedBox(height: layout.scale(12)),

      // Trip & Commission Summary Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Trip & Commission Summary',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(15),
              ),
            ),
            const SizedBox(height: 10),
            _buildMetricLine(
              c,
              layout,
              title: "Today's Earnings",
              caption: 'Gross fare collected today',
              value: CurrencyFormatter.format(todayEarnings),
            ),
            const Divider(height: 16),
            _buildMetricLine(
              c,
              layout,
              title: 'Total Gross Earnings',
              caption: 'Across ${driver.totalRides} completed trips',
              value: CurrencyFormatter.format(totalGross),
            ),
            const Divider(height: 16),
            _buildMetricLine(
              c,
              layout,
              title: driverProv.isFeeWaiverActive
                  ? 'Platform Fee Paid (0% Waiver Active)'
                  : 'Platform Fee Paid (Fixed 2%)',
              caption: driverProv.isFeeWaiverActive && driver.feeWaiverUntil != null
                  ? '0% waiver active until ${driver.feeWaiverUntil!.toLocal().toString().split(' ').first}'
                  : 'You keep 98% of every ride fare',
              value: CurrencyFormatter.format(platformFeePaid),
            ),
            const Divider(height: 16),
            _buildMetricLine(
              c,
              layout,
              title: 'Standard Fees Saved vs. 20% Apps',
              caption: 'Extra income kept in your pocket',
              value: CurrencyFormatter.format(savedVs20),
              highlight: true,
            ),
          ],
        ),
      ),
      SizedBox(height: layout.scale(12)),

      // Quick Tool Cards
      ListenableBuilder(
        listenable: DriverKhataService(),
        builder: (ctx, _) {
          final khata = DriverKhataService().todayKhata;
          return _buildQuickActionCard(
            context,
            layout,
            icon: Icons.account_balance_wallet_rounded,
            accentColor: AppTheme.emeraldGreen,
            title: 'Daily Khata (Aaj Ki Bachat)',
            subtitle:
                "Track today's cash collected, fuel cost, maintenance wear, and net profit (${CurrencyFormatter.format(khata.netCashProfit)}).",
            onTap: () => DriverKhataSheet.show(context),
          );
        },
      ),
      SizedBox(height: layout.scale(10)),
      _buildQuickActionCard(
        context,
        layout,
        icon: Icons.history_rounded,
        accentColor: AppTheme.accentCyan,
        title: 'Trip History & Receipts',
        subtitle: 'Review completed and cancelled rides, fares, and passenger ratings.',
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const RideHistoryScreen()),
        ),
      ),
      SizedBox(height: layout.scale(12)),

      // Fee Policy & Waiver Info Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Fixed 2% Fee (Always) & Referral Bonus',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(14),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              driverProv.isFeeWaiverActive
                  ? 'Your 0% platform fee waiver is active. After it ends, Swift Ride charges a flat 2% fee.'
                  : 'Swift Ride charges a flat 2% platform fee on completed rides. Share your invite code to unlock 0% fee waivers.',
              style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(12), height: 1.35),
            ),
            if (driver.captainInviteCode != null && driver.captainInviteCode!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: c.surfaceRaised,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border),
                ),
                child: Text(
                  'Captain Invite Code: ${driver.captainInviteCode}',
                  style: TextStyle(
                    color: AppTheme.accentCyan,
                    fontWeight: FontWeight.w700,
                    fontSize: layout.fontSize(12),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      const NativeAdCardWidget(
        templateType: TemplateType.medium,
        debugSource: 'driver_dashboard',
        margin: EdgeInsets.only(top: 14),
      ),
    ]);
  }

  // ---------------------------------------------------------------------------
  // TAB 4: ACCOUNT
  // ---------------------------------------------------------------------------
  Widget _buildAccountTab(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    DriverProvider driverProv,
    DriverProfile driver,
  ) {
    final isFemaleEligible =
        driver.gender?.toLowerCase() == 'female' && driverProv.isCnicVerified;

    return _buildTabScrollView(layout, [
      // Verification & Documents Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Verification & Documents',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(15),
              ),
            ),
            const SizedBox(height: 10),
            _buildVerificationRow(
              c,
              layout,
              title: 'Pakistani CNIC (Front & Back)',
              status: driverProv.isCnicVerified ? 'Verified' : 'Required',
              isDone: driverProv.isCnicVerified,
              description: 'Mandatory identity check before going online.',
            ),
            const Divider(height: 16),
            _buildVerificationRow(
              c,
              layout,
              title: 'Vehicle Details',
              status: driver.vehicle.isConfigured ? 'Configured' : 'Required',
              isDone: driver.vehicle.isConfigured,
              description: 'Active vehicle in My Garage used for passenger matching.',
            ),
            const Divider(height: 16),
            _buildVerificationRow(
              c,
              layout,
              title: 'Driving License',
              status: driverProv.isLicenseVerified ? 'Verified Captain' : 'Optional',
              isDone: driverProv.isLicenseVerified,
              isOptional: !driverProv.isLicenseVerified,
              description: 'Optional credibility boost — unlocks the Verified Captain badge.',
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: () => Navigator.of(context).pushNamed('/driver-verification'),
              icon: const Icon(Icons.verified_user_rounded, size: 17),
              label: const Text('Open Verification'),
            ),
          ],
        ),
      ),
      SizedBox(height: layout.scale(12)),

      // Dispatch & Always-On Info Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Dispatch & Background Alerts',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(15),
              ),
            ),
            const SizedBox(height: 10),
            if (isFemaleEligible) ...[
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: driverProv.femalePassengersOnly,
                activeThumbColor: AppTheme.emeraldGreen,
                title: Text(
                  'Female Passengers Only',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: layout.fontSize(13.5),
                  ),
                ),
                subtitle: Text(
                  'Only receive ride requests from female passengers.',
                  style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(12)),
                ),
                onChanged: (val) async {
                  final err = await driverProv.toggleFemalePassengersOnly(val);
                  if (err != null && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
                  }
                },
              ),
              const Divider(height: 16),
            ],
            _buildInfoLine(
              c,
              layout,
              icon: Icons.power_settings_new_rounded,
              title: 'Manual-Only Offline Rule',
              body: 'You stay Online until you tap Offline (or tap Go Offline in the Android notification).',
            ),
            const SizedBox(height: 10),
            _buildInfoLine(
              c,
              layout,
              icon: Icons.battery_charging_full_rounded,
              title: 'Background Alerts & Battery',
              body: 'Set Battery Usage to Unrestricted in Android App Info so alerts arrive even when Swift Ride is closed.',
            ),
          ],
        ),
      ),
      SizedBox(height: layout.scale(12)),

      // Swift Cargo Settings Card
      _buildCargoSettingsCard(context, layout, driverProv),
      SizedBox(height: layout.scale(12)),

      // Quick Controls & Legal Card
      _cardContainer(
        c,
        layout,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Quick Controls & Legal',
              style: TextStyle(
                color: c.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: layout.fontSize(15),
              ),
            ),
            const SizedBox(height: 6),
            if (widget.onSwitchOuterTab != null) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.map_rounded, color: AppTheme.accentCyan),
                title: Text('Driver Cockpit (Map)', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600)),
                trailing: Icon(Icons.chevron_right_rounded, color: c.textMuted),
                onTap: () => widget.onSwitchOuterTab!(0),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.radar_rounded, color: AppTheme.emeraldGreen),
                title: Text('Position Radar (Demand & Competition)', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600)),
                trailing: Icon(Icons.chevron_right_rounded, color: c.textMuted),
                onTap: () => widget.onSwitchOuterTab!(1),
              ),
            ],
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.palette_outlined, color: AppTheme.accentCyan),
              title: Text('Appearance & Theme', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600)),
              trailing: Icon(Icons.chevron_right_rounded, color: c.textMuted),
              onTap: () {
                final themeProv = CustomChangeNotifierProvider.maybeOf<ThemeProvider>(context);
                if (themeProv != null) {
                  final nextPreset = Theme.of(context).brightness == Brightness.dark
                      ? SwiftThemePreset.daylightPearl
                      : SwiftThemePreset.obsidianGlass;
                  themeProv.setPreset(nextPreset);
                }
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.psychology_outlined, color: AppTheme.emeraldGreen),
              title: Text('Privacy & AI Consent', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600)),
              trailing: Icon(Icons.chevron_right_rounded, color: c.textMuted),
              onTap: () => AiConsentDialog.ensureConsent(context),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.gavel_rounded, color: AppTheme.amberWarning),
              title: Text('Driver Terms', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600)),
              subtitle: Text(
                'Captains must hold a valid driving license under Punjab traffic law.',
                style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(11.5)),
              ),
              trailing: Icon(Icons.chevron_right_rounded, color: c.textMuted),
              onTap: () => Navigator.of(context).pushNamed('/legal'),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.support_agent_rounded, color: AppTheme.accentCyan),
              title: Text('Report Issue / Feedback', style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600)),
              trailing: Icon(Icons.chevron_right_rounded, color: c.textMuted),
              onTap: () => Navigator.of(context).pushNamed('/profile'),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget _buildVerificationRow(
    AppColors c,
    ResponsiveLayoutHelper layout, {
    required String title,
    required String status,
    required bool isDone,
    required String description,
    bool isOptional = false,
  }) {
    final badgeColor = isDone
        ? AppTheme.emeraldGreen
        : (isOptional ? AppTheme.accentCyan : AppTheme.amberWarning);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              isDone ? Icons.check_circle_rounded : Icons.info_outline_rounded,
              color: badgeColor,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: layout.fontSize(13),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: badgeColor,
                    fontWeight: FontWeight.w700,
                    fontSize: layout.fontSize(10.5),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          description,
          style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(11.5)),
        ),
      ],
    );
  }

  Widget _buildMetricLine(
    AppColors c,
    ResponsiveLayoutHelper layout, {
    required String title,
    required String caption,
    required String value,
    bool highlight = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: layout.fontSize(13),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                caption,
                style: TextStyle(color: c.textMuted, fontSize: layout.fontSize(11.5)),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Text(
          value,
          style: TextStyle(
            color: highlight ? AppTheme.emeraldGreen : c.textPrimary,
            fontWeight: FontWeight.w800,
            fontSize: layout.fontSize(14),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _buildInfoLine(
    AppColors c,
    ResponsiveLayoutHelper layout, {
    required IconData icon,
    required String title,
    required String body,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppTheme.accentCyan, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: layout.fontSize(13),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                body,
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: layout.fontSize(12),
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatBox(
    BuildContext context,
    ResponsiveLayoutHelper layout, {
    required String label,
    required String subtitle,
    required String value,
    required IconData icon,
    required int index,
  }) {
    final c = AppColors.of(context);
    return StaggeredEntryWidget(
      index: index,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: layout.scale(8),
          vertical: layout.scale(10),
        ),
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border),
        ),
        child: Column(
          children: [
            Icon(icon, color: AppTheme.accentCyan, size: layout.scale(18)),
            const SizedBox(height: 5),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                style: TextStyle(
                  color: c.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: layout.fontSize(14),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.textPrimary,
                fontSize: layout.fontSize(10.5),
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.textMuted,
                fontSize: layout.fontSize(9.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCargoSettingsCard(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    DriverProvider driverProv,
  ) {
    final c = AppColors.of(context);
    final driver = driverProv.driverProfile;
    final isBike = driver.vehicle.type.toLowerCase() == 'bike';
    final effectiveCapKg = isBike ? (driver.hasDeliveryRack ? 15 : 10) : 25;

    return _cardContainer(
      c,
      layout,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppTheme.amberWarning.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.inventory_2_rounded,
                  color: AppTheme.amberWarning,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Swift Cargo Settings',
                      style: TextStyle(
                        color: c.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: layout.fontSize(13.5),
                      ),
                    ),
                    Text(
                      'Max $effectiveCapKg kg • Fixed 2% fee',
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: layout.fontSize(11.5),
                      ),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: driver.acceptsCargo,
                activeThumbColor: AppTheme.emeraldGreen,
                onChanged: (val) => driverProv.updateCargoSettings(acceptsCargo: val),
              ),
            ],
          ),
          if (isBike) ...[
            const Divider(height: 18),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Rear Delivery Rack Installed',
                        style: TextStyle(
                          color: c.textPrimary,
                          fontWeight: FontWeight.w600,
                          fontSize: layout.fontSize(12.5),
                        ),
                      ),
                      Text(
                        'Unlocks up to 15 kg medium parcels on motorbike',
                        style: TextStyle(
                          color: c.textMuted,
                          fontSize: layout.fontSize(11),
                        ),
                      ),
                    ],
                  ),
                ),
                Switch.adaptive(
                  key: const Key('delivery_rack_switch'),
                  value: driver.hasDeliveryRack,
                  activeThumbColor: AppTheme.amberWarning,
                  onChanged: driver.acceptsCargo
                      ? (val) => driverProv.updateCargoSettings(hasDeliveryRack: val)
                      : null,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuickActionCard(
    BuildContext context,
    ResponsiveLayoutHelper layout, {
    required IconData icon,
    required Color accentColor,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final c = AppColors.of(context);
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.all(layout.scale(14)),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: accentColor, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: c.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: layout.fontSize(14),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: layout.fontSize(12),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showPayoutSheet(
    DriverProfile driver,
    double availableBalance,
  ) async {
    final c = AppColors.of(context);
    String selectedMethod = 'JazzCash';
    final accountController = TextEditingController();

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 24,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Withdraw ${CurrencyFormatter.format(availableBalance)}',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: c.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'JazzCash', label: Text('JazzCash')),
                      ButtonSegment(value: 'EasyPaisa', label: Text('EasyPaisa')),
                      ButtonSegment(value: 'Raast', label: Text('Raast')),
                    ],
                    selected: {selectedMethod},
                    onSelectionChanged: (val) =>
                        setModalState(() => selectedMethod = val.first),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: accountController,
                    keyboardType: TextInputType.phone,
                    style: TextStyle(color: c.textPrimary),
                    decoration: InputDecoration(
                      labelText: selectedMethod == 'Raast'
                          ? 'IBAN / Raast Mobile'
                          : '$selectedMethod Mobile Number',
                      hintText: '0300-1234567',
                    ),
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primaryBlue,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () async {
                      final acc = accountController.text.trim();
                      if (acc.isEmpty) return;
                      Navigator.pop(ctx);
                      await _processPayout(driver, availableBalance, selectedMethod, acc);
                    },
                    child: const Text('Confirm Payout'),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _processPayout(
    DriverProfile driver,
    double amount,
    String method,
    String account,
  ) async {
    final result = await _viewModel.requestPayout(
      amount: amount,
      rail: method.toLowerCase(),
      destination: account,
    );

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: result.accepted ? AppTheme.emeraldGreen : AppTheme.sunsetCoral,
      ),
    );
  }
}
