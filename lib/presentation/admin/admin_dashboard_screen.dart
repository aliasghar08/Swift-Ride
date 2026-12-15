import 'package:flutter/material.dart';
import 'admin_operations_screen.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/currency_formatter.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../domain/models/driver_document_model.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/ride_status.dart';
import '../../providers/admin_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/ride_provider.dart';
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
      adminProv.watchPendingDrivers();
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

    final filteredDrivers = _viewModel.filterDrivers(adminProv.pendingDrivers);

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

                // Driver Verification Portal Section
                Card(
                  elevation: 1,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  child: Padding(
                    padding: EdgeInsets.all(layout.scale(16)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  const Icon(Icons.badge, color: AppTheme.primaryBlue),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'AI Verification Audit Log',
                                      style: TextStyle(fontSize: layout.fontSize(15), fontWeight: FontWeight.w700),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${filteredDrivers.length} Audited',
                              style: TextStyle(color: AppTheme.slateMuted, fontWeight: FontWeight.w600, fontSize: layout.fontSize(13)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        // Search filter box
                        TextField(
                          onChanged: (q) => _viewModel.setSearchQuery(q),
                          decoration: InputDecoration(
                            hintText: 'Search by driver ID, license, or plate...',
                            prefixIcon: const Icon(Icons.search, size: 20),
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: c.border),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),

                        if (filteredDrivers.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(20),
                            alignment: Alignment.center,
                            child: const Text('All submitted driver documents are verified and up to date!'),
                          )
                        else
                          ...filteredDrivers.asMap().entries.map(
                                (entry) => _buildDriverQueueItem(layout, entry.value, adminProv, entry.key),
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

  Widget _buildDriverQueueItem(
    ResponsiveLayoutHelper layout,
    DriverProfile driver,
    AdminProvider adminProv,
    int index,
  ) {
    final c = AppColors.of(layout.context);
    return StaggeredEntryWidget(
      index: index,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: EdgeInsets.all(layout.scale(12)),
        decoration: BoxDecoration(
          color: c.canvas,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border),
          boxShadow: AppTheme.subtleElevation,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.1),
                  child: const Icon(Icons.person, color: AppTheme.primaryBlue),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(driver.userId, style: TextStyle(fontWeight: FontWeight.w700, fontSize: layout.fontSize(13))),
                      Text(
                        '${driver.vehicle.color} ${driver.vehicle.make} ${driver.vehicle.model} (${driver.vehicle.plate})',
                        style: TextStyle(fontSize: layout.fontSize(11), color: AppTheme.slateMuted),
                      ),
                      Text(
                        'License: ${driver.licenseNumber} • Background Check: Submitted',
                        style: TextStyle(fontSize: layout.fontSize(10), color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Builder(
              builder: (context) {
                final isVerified = driver.isVerified;
                final matchPct = ((driver.aiConfidence ?? 0.96) * 100).round();
                final rejectText = driver.rejectionReason ??
                    driver.cnicRejectionReason ??
                    'Incomplete or invalid AI document scan.';
                return Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: (isVerified ? AppTheme.emeraldGreen : AppTheme.sunsetCoral)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: (isVerified ? AppTheme.emeraldGreen : AppTheme.sunsetCoral)
                              .withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isVerified ? Icons.verified_rounded : Icons.gpp_bad_rounded,
                            size: 14,
                            color: isVerified ? AppTheme.emeraldGreen : AppTheme.sunsetCoral,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              isVerified
                                  ? 'AI Verified ($matchPct% Match)'
                                  : 'AI Auto-Rejected: $rejectText',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: isVerified ? AppTheme.emeraldGreen : AppTheme.sunsetCoral,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      height: layout.touchTarget(38),
                      child: OutlinedButton.icon(
                        onPressed: () => _showDriverDocumentsModal(layout.context, driver, adminProv),
                        icon: const Icon(Icons.document_scanner_rounded, size: 14),
                        label: const Text('Inspect AI Docs', style: TextStyle(fontSize: 12)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.accentCyan,
                          side: BorderSide(color: AppTheme.accentCyan.withValues(alpha: 0.5)),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                      ),
                    ),
                    if (!isVerified)
                      SizedBox(
                        height: layout.touchTarget(38),
                        child: ElevatedButton.icon(
                          onPressed: () async {
                            final ok = await adminProv.verifyDriver(
                              driver.userId,
                              true,
                              notes: 'Manually verified by admin',
                            );
                            if (layout.context.mounted) {
                              ScaffoldMessenger.of(layout.context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? 'Driver manually verified (MANUAL_ADMIN).'
                                        : 'Failed to verify driver.',
                                  ),
                                  backgroundColor: ok ? AppTheme.emeraldGreen : AppTheme.sunsetCoral,
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.verified_user_rounded, size: 14),
                          label: const Text('Manually Verify', style: TextStyle(fontSize: 12)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.emeraldGreen,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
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

  void _showDriverDocumentsModal(
    BuildContext context,
    DriverProfile driver,
    AdminProvider adminProv,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF0F172A) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.75,
          minChildSize: 0.4,
          maxChildSize: 0.95,
          expand: false,
          builder: (sheetContext, scrollController) {
            return FutureBuilder<List<DriverDocumentModel>>(
              future: adminProv.fetchDriverDocuments(driver.userId),
              builder: (context, snapshot) {
                return Column(
                  children: [
                    Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        color: Colors.grey.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: [
                          const Icon(Icons.verified_user_rounded, color: AppTheme.accentCyan, size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'AI Document Verification',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 16,
                                    color: c.textPrimary,
                                  ),
                                ),
                                Text(
                                  'Driver: ${driver.userId} • Plate: ${driver.vehicle.plate}',
                                  style: TextStyle(fontSize: 12, color: c.textMuted),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                    const Divider(),
                    Expanded(
                      child: Builder(
                        builder: (context) {
                          if (snapshot.connectionState == ConnectionState.waiting) {
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
                          }
                          if (snapshot.hasError) {
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'Failed to load documents: ${snapshot.error}',
                                  style: const TextStyle(color: AppTheme.sunsetCoral),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            );
                          }
                          final docs = snapshot.data ?? [];
                          if (docs.isEmpty) {
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.inventory_2_outlined, size: 48, color: c.textMuted),
                                    const SizedBox(height: 12),
                                    Text(
                                      'No documents uploaded yet by this driver.',
                                      style: TextStyle(color: c.textMuted, fontSize: 13),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }

                          return ListView.separated(
                            controller: scrollController,
                            padding: const EdgeInsets.all(16),
                            itemCount: docs.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 12),
                            itemBuilder: (context, i) {
                              final doc = docs[i];
                              final statusColor = doc.status == DocVerificationStatus.verified
                                  ? AppTheme.emeraldGreen
                                  : doc.status == DocVerificationStatus.needsReview
                                      ? AppTheme.amberWarning
                                      : doc.status == DocVerificationStatus.rejected
                                          ? AppTheme.sunsetCoral
                                          : Colors.grey;

                              return Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF8FAFC),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: statusColor.withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            doc.type.displayName,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 14,
                                            ),
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: statusColor.withValues(alpha: 0.15),
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            doc.status.code,
                                            style: TextStyle(
                                              color: statusColor,
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        const Icon(Icons.auto_awesome, color: AppTheme.accentCyan, size: 14),
                                        const SizedBox(width: 4),
                                        Text(
                                          'AI Match: ${(doc.confidence * 100).toStringAsFixed(0)}%',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 12,
                                            color: AppTheme.accentCyan,
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (doc.summary.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        doc.summary,
                                        style: TextStyle(fontSize: 11.5, color: c.textMuted),
                                      ),
                                    ],
                                    if (doc.extractedFields.hasAnyField) ...[
                                      const SizedBox(height: 8),
                                      Container(
                                        padding: const EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: isDark ? const Color(0xFF0F172A) : Colors.white,
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: c.border.withValues(alpha: 0.5)),
                                        ),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            if (doc.extractedFields.fullName != null)
                                              _buildDocDetail('Name', doc.extractedFields.fullName!),
                                            if (doc.extractedFields.fatherName != null)
                                              _buildDocDetail('Father Name', doc.extractedFields.fatherName!),
                                            if (doc.extractedFields.idNumber != null)
                                              _buildDocDetail('Doc / CNIC #', doc.extractedFields.idNumber!),
                                            if (doc.extractedFields.expiryDate != null)
                                              _buildDocDetail('Expiry Date', doc.extractedFields.expiryDate!),
                                            if (doc.extractedFields.address != null)
                                              _buildDocDetail('Address', doc.extractedFields.address!),
                                            if (doc.extractedFields.vehiclePlate != null)
                                              _buildDocDetail('Plate #', doc.extractedFields.vehiclePlate!),
                                          ],
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 10),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: ElevatedButton.icon(
                                            onPressed: () async {
                                              final ok = await adminProv.adminManualVerifyDocument(
                                                driverId: driver.userId,
                                                type: doc.type,
                                                approve: true,
                                              );
                                              if (ctx.mounted) {
                                                ScaffoldMessenger.of(ctx).showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                      ok
                                                          ? '${doc.type.displayName} manually verified.'
                                                          : 'Failed to verify ${doc.type.displayName}.',
                                                    ),
                                                    backgroundColor: ok
                                                        ? AppTheme.emeraldGreen
                                                        : AppTheme.sunsetCoral,
                                                  ),
                                                );
                                                if (ok) Navigator.of(ctx).pop();
                                              }
                                            },
                                            icon: const Icon(Icons.check_circle_outline, size: 15),
                                            label: Text(
                                              (doc.type == DriverDocumentType.cnicFront ||
                                                      doc.type == DriverDocumentType.cnicBack)
                                                  ? 'Manually Verify CNIC'
                                                  : 'Manually Verify',
                                              style: const TextStyle(fontSize: 12),
                                            ),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: AppTheme.emeraldGreen,
                                              foregroundColor: Colors.white,
                                              padding: const EdgeInsets.symmetric(vertical: 8),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            onPressed: () async {
                                              final ok = await adminProv.adminManualVerifyDocument(
                                                driverId: driver.userId,
                                                type: doc.type,
                                                approve: false,
                                                rejectionReason: 'Rejected by admin during review.',
                                              );
                                              if (ctx.mounted) {
                                                ScaffoldMessenger.of(ctx).showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                      ok
                                                          ? '${doc.type.displayName} rejected.'
                                                          : 'Failed to reject ${doc.type.displayName}.',
                                                    ),
                                                    backgroundColor: AppTheme.sunsetCoral,
                                                  ),
                                                );
                                                if (ok) Navigator.of(ctx).pop();
                                              }
                                            },
                                            icon: const Icon(Icons.cancel_outlined, size: 15),
                                            label: const Text('Reject', style: TextStyle(fontSize: 12)),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: AppTheme.sunsetCoral,
                                              side: BorderSide(
                                                color: AppTheme.sunsetCoral.withValues(alpha: 0.5),
                                              ),
                                              padding: const EdgeInsets.symmetric(vertical: 8),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildDocDetail(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text(
            '$label: ',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 11),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
