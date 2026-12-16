import 'package:flutter/material.dart';
import 'admin_operations_screen.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/currency_formatter.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/ride_status.dart';
import '../../providers/admin_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/ride_provider.dart';
import '../../services/native/native_launcher_service.dart';
import '../common/glass_container.dart';
import '../common/skeleton.dart';
import '../common/staggered_animation.dart';
import '../view_models/admin_view_model.dart';
import '../view_models/responsive_layout_helper.dart';

class AdminDashboardScreen extends StatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  State<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends State<AdminDashboardScreen> {
  late final AdminViewModel _viewModel;
  bool _adminDataRequested = false;

  @override
  void initState() {
    super.initState();
    _viewModel = AdminViewModel();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_adminDataRequested) return;
    _adminDataRequested = true;

    // Pull real platform metrics and the live verification queue. The dashboard
    // previously showed only locally-computed figures from this session.
    //
    // Deferred to after the frame: loadStats() notifies listeners immediately
    // (to show its loading state), which is illegal during the build phase.
    final adminProv = CustomChangeNotifierProvider.of<AdminProvider>(context);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      adminProv.watchFeedbackReports();
      adminProv.loadStats();
      adminProv.loadPlatformRides();
      // The ride log previously showed only rides completed in this session.
    });
  }

  @override
  void dispose() {
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final c = AppColors.of(context);
    final adminProv = CustomChangeNotifierProvider.of<AdminProvider>(context);
    final rideProv = CustomChangeNotifierProvider.of<RideProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);

    final kpis = adminProv.getKpis(
      rideHistory: rideProv.rideHistory,
      currentRide: rideProv.currentRide,
      allDrivers: [driverProv.driverProfile],
    );

    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: c.canvas,
          body: SingleChildScrollView(
            padding: EdgeInsets.all(layout.horizontalPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Admin Header
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'SwiftRide Operations & Admin Dashboard',
                      style: TextStyle(
                        fontSize: layout.fontSize(18),
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      key: const Key('open_operations_console_btn'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const AdminOperationsScreen(),
                        ),
                      ),
                      icon: const Icon(Icons.tune_rounded, size: 16),
                      label: const Text('Open Fleet & Campaign Operations Console'),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '2% Low Commission Platform Monitoring • Regional Fleet Operations',
                      style: TextStyle(fontSize: layout.fontSize(11), color: Colors.grey.shade600),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.emeraldGreen.withValues(alpha: 0.3)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.verified, color: AppTheme.emeraldGreen, size: 14),
                          SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'Fixed 2% Platform Commission (Always)',
                              style: TextStyle(
                                color: AppTheme.emeraldGreen,
                                fontWeight: FontWeight.w700,
                                fontSize: 11,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: layout.scale(16)),

                // Metrics loading / failure surface. Previously the grid
                // rendered zeros with no indication that data had failed to load.
                if (adminProv.isLoadingStats && !adminProv.hasServerStats)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: SkeletonCard(lines: 2),
                  )
                else if (adminProv.statsError != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: GlassContainer(
                      borderRadius: 14,
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Icon(Icons.cloud_off, color: c.danger, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              adminProv.statsError!,
                              style: TextStyle(color: c.textPrimary, fontSize: 12.5),
                            ),
                          ),
                          TextButton(
                            onPressed: adminProv.loadStats,
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  ),

                // Top KPI Cards Grid
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isWide = constraints.maxWidth > 700;
                    final isCompact = constraints.maxWidth < 360;
                    final cardWidth = isWide
                        ? (constraints.maxWidth - 36) / 4
                        : (isCompact ? constraints.maxWidth : (constraints.maxWidth - 12) / 2);

                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _buildKpiCard(
                          layout: layout,
                          title: 'Gross Booking Volume',
                          value: CurrencyFormatter.format(kpis.grossMarketplaceValue),
                          subtitle: '${kpis.totalRides} rides booked',
                          icon: Icons.payments,
                          iconColor: AppTheme.primaryBlue,
                          width: cardWidth,
                        ),
                        _buildKpiCard(
                          layout: layout,
                          title: 'Driver Savings (98% Retained)',
                          value: CurrencyFormatter.format(kpis.driverCommissionSavings),
                          subtitle: 'Saved vs 13% commission',
                          icon: Icons.savings,
                          iconColor: AppTheme.emeraldGreen,
                          width: cardWidth,
                        ),
                        _buildKpiCard(
                          layout: layout,
                          // Now a genuine platform aggregate from
                          // getDashboardStats (it previously reported this
                          // device's own session as if it were the fleet).
                          title: 'Active Fleet Online',
                          value: '${kpis.activeDrivers}',
                          subtitle: adminProv.hasServerStats
                              ? 'Verified drivers online now'
                              : 'Connect to load live fleet',
                          icon: Icons.directions_car,
                          iconColor: AppTheme.accentCyan,
                          width: cardWidth,
                        ),
                        _buildKpiCard(
                          layout: layout,
                          title: 'Safety Alerts (SOS)',
                          // A platform-wide figure from getDashboardStats. This
                          // read a local list that only ever held alerts raised
                          // on this admin's own device, so it showed 0 while a
                          // rider could be in an active emergency.
                          value: kpis.unresolvedSafetyEvents == null
                              ? '—'
                              : '${kpis.unresolvedSafetyEvents}',
                          subtitle: kpis.unresolvedSafetyEvents == null
                              ? 'Connect to load alerts'
                              : (kpis.unresolvedSafetyEvents == 0
                                  ? 'No open alerts'
                                  : 'Open alerts — act now'),
                          icon: Icons.warning_amber_rounded,
                          iconColor: (kpis.unresolvedSafetyEvents ?? 0) > 0
                              ? AppTheme.sunsetCoral
                              : Colors.grey,
                          width: cardWidth,
                        ),
                      ],
                    );
                  },
                ),
                SizedBox(height: layout.scale(20)),

                // Web Verification Audit Portal Action Card
                Card(
                  elevation: 1,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  child: Padding(
                    padding: EdgeInsets.all(layout.scale(16)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.verified_user_outlined, color: AppTheme.primaryBlue),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Web Verification Audit Portal',
                                style: TextStyle(
                                  fontSize: layout.fontSize(15),
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'AI and manual driver verification logs have moved to the dedicated admin web portal.',
                          style: TextStyle(
                            fontSize: layout.fontSize(12.5),
                            color: c.textMuted,
                          ),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: () {
                              NativeLauncherService().launchUrl(
                                'https://swift-ride-5ab75.web.app/verification-audit',
                              );
                            },
                            icon: const Icon(Icons.open_in_new, size: 18),
                            label: const Text('Open Verification Audit Portal'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.primaryBlue,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(height: layout.scale(20)),

                // Live Ride Activity Section
                GlassContainer(
                  borderRadius: 20,
                  blur: 16,
                  padding: EdgeInsets.all(layout.scale(16)),
                  shadows: AppTheme.subtleElevation,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.receipt_long, color: AppTheme.primaryBlue),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Live Ride Activity & Completed Trips Log',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (adminProv.platformRides.isEmpty &&
                          !adminProv.isLoadingRides &&
                          adminProv.ridesError != null)
                        Container(
                          padding: const EdgeInsets.all(20),
                          alignment: Alignment.center,
                          child: Column(
                            children: [
                              Icon(Icons.cloud_off, color: c.danger, size: 22),
                              const SizedBox(height: 8),
                              Text(
                                adminProv.ridesError!,
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 12.5, color: c.textMuted),
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton(
                                onPressed: () => adminProv.loadPlatformRides(),
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        )
                      else if (adminProv.platformRides.isEmpty && !adminProv.isLoadingRides)
                        Container(
                          padding: const EdgeInsets.all(20),
                          alignment: Alignment.center,
                          child: Text(
                            'No rides on the platform yet.',
                            style: TextStyle(fontSize: 12.5, color: c.textMuted),
                          ),
                        )
                      else ...[
                        ...adminProv.platformRides.asMap().entries.map(
                              (e) => _buildRideLogTile(
                                layout,
                                e.value,
                                // Still in flight, as reported by the server.
                                isActive: e.value.status != RideStatus.completed &&
                                    e.value.status != RideStatus.cancelled,
                                index: e.key,
                              ),
                            ),
                        if (adminProv.isLoadingRides)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: SkeletonCard(lines: 1),
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: OutlinedButton(
                              onPressed: () => adminProv.loadPlatformRides(),
                              child: const Text('Refresh'),
                            ),
                          ),
                    ],
                      ],
                    ),
                  ),
                SizedBox(height: layout.scale(20)),

                // Feedback / Issue Reports & Verification Appeals Section
                GlassContainer(
                  borderRadius: 20,
                  blur: 16,
                  padding: EdgeInsets.all(layout.scale(16)),
                  shadows: AppTheme.subtleElevation,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.feedback_outlined, color: AppTheme.primaryBlue),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Feedback / Issue Reports',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (adminProv.feedbackReports.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(16),
                          alignment: Alignment.center,
                          child: Text(
                            'No feedback reports or verification appeals yet.',
                            style: TextStyle(fontSize: 12.5, color: c.textMuted),
                          ),
                        )
                      else
                        ...adminProv.feedbackReports.map((report) {
                          final isAppeal = report.isVerificationAppeal;
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: c.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isAppeal
                                    ? AppTheme.amberWarning.withValues(alpha: 0.45)
                                    : c.border,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: (isAppeal
                                                ? AppTheme.amberWarning
                                                : AppTheme.primaryBlue)
                                            .withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        report.category,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: isAppeal
                                              ? AppTheme.amberWarning
                                              : AppTheme.primaryBlue,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      report.isResolved ? 'Resolved' : 'Open',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: report.isResolved
                                            ? AppTheme.emeraldGreen
                                            : c.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  report.subject,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: c.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  report.message,
                                  style: TextStyle(fontSize: 12, color: c.textSecondary),
                                ),
                                if (isAppeal &&
                                    !report.isResolved &&
                                    report.driverId != null &&
                                    report.driverId!.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  ElevatedButton.icon(
                                    onPressed: () async {
                                      final ok = await adminProv.upholdVerificationAppeal(
                                        report.id,
                                        report.driverId!,
                                      );
                                      if (!layout.context.mounted) return;
                                      ScaffoldMessenger.of(layout.context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            ok
                                                ? 'Appeal upheld & captain verified.'
                                                : 'Could not uphold appeal. Please try again.',
                                          ),
                                          backgroundColor: ok
                                              ? AppTheme.emeraldGreen
                                              : AppTheme.sunsetCoral,
                                        ),
                                      );
                                    },
                                    icon: const Icon(Icons.verified_user_rounded, size: 15),
                                    label: const Text('Uphold Appeal & Verify'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppTheme.emeraldGreen,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 8),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        }),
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

  Widget _buildKpiCard({
    required ResponsiveLayoutHelper layout,
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color iconColor,
    required double width,
    int index = 0,
  }) {
    final c = AppColors.of(layout.context);
    return StaggeredEntryWidget(
      index: index,
      child: GlassContainer(
        width: width,
        borderRadius: 16,
        blur: 16,
        padding: EdgeInsets.all(layout.scale(12)),
        shadows: AppTheme.glowShadow(iconColor, opacity: 0.08, blur: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(color: AppTheme.slateMuted, fontSize: layout.fontSize(11), fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                    boxShadow: AppTheme.glowShadow(iconColor, opacity: 0.2, blur: 8),
                  ),
                  child: Icon(icon, color: iconColor, size: 14),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(value, style: TextStyle(fontSize: layout.fontSize(18), fontWeight: FontWeight.w800, color: c.textPrimary)),
            const SizedBox(height: 4),
            Text(subtitle, style: TextStyle(fontSize: layout.fontSize(10), color: Colors.grey.shade500), maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }

  Widget _buildRideLogTile(
    ResponsiveLayoutHelper layout,
    RideModel ride, {
    required bool isActive,
    int index = 0,
  }) {
    final c = AppColors.of(layout.context);
    return StaggeredEntryWidget(
      index: index,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: EdgeInsets.all(layout.scale(12)),
        decoration: BoxDecoration(
          color: isActive ? AppTheme.primaryBlue.withValues(alpha: 0.04) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: isActive ? AppTheme.primaryBlue.withValues(alpha: 0.3) : c.border),
          boxShadow: isActive ? AppTheme.glowShadow(AppTheme.primaryBlue, opacity: 0.1, blur: 8) : AppTheme.subtleElevation,
        ),
        child: Row(
          children: [
            Icon(
              isActive ? Icons.play_circle_filled : Icons.check_circle,
              color: isActive ? AppTheme.primaryBlue : AppTheme.emeraldGreen,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'Ride #${ride.id.toUpperCase()}',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: layout.fontSize(12)),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: isActive ? AppTheme.primaryBlue.withValues(alpha: 0.12) : Colors.grey.shade200,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          isActive ? 'IN PROGRESS (PIN: ${ride.pin})' : 'COMPLETED',
                          style: TextStyle(
                            fontSize: layout.fontSize(9),
                            fontWeight: FontWeight.bold,
                            color: isActive ? AppTheme.primaryBlue : Colors.black87,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    '${ride.pickup.address} → ${ride.dropoff.address}',
                    style: TextStyle(fontSize: layout.fontSize(11), color: AppTheme.slateMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Text(
              CurrencyFormatter.format(ride.acceptedFare ?? ride.offeredFare),
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: layout.fontSize(14), color: c.textPrimary),
            ),
          ],
        ),
      ),
    );
  }

}
