import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/currency_formatter.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../providers/driver_provider.dart';
import '../../services/ad_service.dart';
import '../../services/driver_khata_service.dart';
import '../common/native_ad_card_widget.dart';
import '../common/staggered_animation.dart';
import '../rider/ride_history_screen.dart';
import '../view_models/driver_view_model.dart';
import '../view_models/responsive_layout_helper.dart';
import 'widgets/driver_khata_sheet.dart';

/// Dedicated non-map Driver Dashboard tab hosting earnings metrics,
/// payout withdrawal, Daily Khata ("Aaj Ki Bachat"), and Trip History.
class DriverDashboardScreen extends StatefulWidget {
  const DriverDashboardScreen({super.key});

  @override
  State<DriverDashboardScreen> createState() => _DriverDashboardScreenState();
}

class _DriverDashboardScreenState extends State<DriverDashboardScreen> {
  final DriverViewModel _viewModel = DriverViewModel();

  @override
  void initState() {
    super.initState();
    AdService.instance.pushNativeAdSurface();
  }

  @override
  void dispose() {
    AdService.instance.popNativeAdSurface();
    _viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final layout = ResponsiveLayoutHelper(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final driver = driverProv.driverProfile;

    return ListenableBuilder(
      listenable: _viewModel,
      builder: (context, _) {
        return Container(
          color: c.canvas,
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                layout.horizontalPadding,
                layout.scale(16),
                layout.horizontalPadding,
                layout.scale(24),
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: layout.maxCardWidth),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Header: Title + unclipped Fixed 2% Fee badge
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          Text(
                            'Driver Dashboard',
                            style: TextStyle(
                              color: c.textPrimary,
                              fontWeight: FontWeight.w800,
                              fontSize: layout.fontSize(20),
                              letterSpacing: -0.3,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.emeraldGreen.withValues(
                                alpha: 0.16,
                              ),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: AppTheme.emeraldGreen.withValues(
                                  alpha: 0.4,
                                ),
                              ),
                            ),
                            child: Text(
                              'Fixed 2% Fee (Always)',
                              style: TextStyle(
                                color: AppTheme.emeraldGreen,
                                fontWeight: FontWeight.w700,
                                fontSize: layout.fontSize(11.5),
                              ),
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: layout.scale(16)),

                      // 3-column metrics row: Total Rides, Rating, Saved Fees
                      Row(
                        children: [
                          _buildStatBox(
                            context,
                            layout,
                            label: 'Total Rides',
                            value: '${driver.totalRides}',
                            icon: Icons.check_circle_outline,
                            index: 0,
                          ),
                          const SizedBox(width: 10),
                          _buildStatBox(
                            context,
                            layout,
                            label: 'Rating',
                            value: '★ ${driver.rating.toStringAsFixed(1)}',
                            icon: Icons.star_border,
                            index: 1,
                          ),
                          const SizedBox(width: 10),
                          _buildStatBox(
                            context,
                            layout,
                            label: 'Saved Fees (PKR)',
                            value: CurrencyFormatter.format(
                              driver.totalEarnings * 0.13,
                            ),
                            icon: Icons.savings_outlined,
                            index: 2,
                          ),
                        ],
                      ),
                      SizedBox(height: layout.scale(16)),

                      // Primary Withdraw Earnings Card
                      Container(
                        padding: EdgeInsets.all(layout.scale(16)),
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Available Balance',
                                  style: TextStyle(
                                    color: c.textMuted,
                                    fontSize: layout.fontSize(12),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  CurrencyFormatter.format(
                                    driverProv.availablePayoutBalance,
                                  ),
                                  style: TextStyle(
                                    color: c.textPrimary,
                                    fontSize: layout.fontSize(16),
                                    fontWeight: FontWeight.w800,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            SizedBox(height: layout.scale(12)),
                            SizedBox(
                              height: layout.touchTarget(48),
                              child: ElevatedButton.icon(
                                icon: const Icon(
                                  Icons.account_balance_wallet,
                                  color: AppTheme.primaryNavy,
                                ),
                                label: Text(
                                  'Withdraw Earnings (${CurrencyFormatter.format(driverProv.availablePayoutBalance)})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppTheme.accentCyan,
                                  foregroundColor: AppTheme.primaryNavy,
                                ),
                                onPressed:
                                    _viewModel.isProcessingPayout ||
                                        driverProv.availablePayoutBalance <= 0
                                    ? null
                                    : () => _showPayoutSheet(
                                        driver,
                                        driverProv.availablePayoutBalance,
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: layout.scale(16)),

                      // Quick-Action: Daily Khata (Aaj Ki Bachat)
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
                                'Today\'s net cash profit: ${CurrencyFormatter.format(khata.netCashProfit)}',
                            onTap: () => DriverKhataSheet.show(context),
                          );
                        },
                      ),
                      SizedBox(height: layout.scale(10)),

                      // Quick-Action: Trip History
                      _buildQuickActionCard(
                        context,
                        layout,
                        icon: Icons.history_rounded,
                        accentColor: AppTheme.accentCyan,
                        title: 'Trip History',
                        subtitle: 'View completed rides, fares, and receipts',
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const RideHistoryScreen(),
                          ),
                        ),
                      ),
                      SizedBox(height: layout.scale(10)),

                      // Swift Cargo Settings Card
                      _buildCargoSettingsCard(context, layout, driverProv),
                      const NativeAdCardWidget(
                        templateType: TemplateType.medium,
                        debugSource: 'driver_dashboard',
                        margin: EdgeInsets.only(top: 16),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStatBox(
    BuildContext context,
    ResponsiveLayoutHelper layout, {
    required String label,
    required String value,
    required IconData icon,
    required int index,
  }) {
    final c = AppColors.of(context);
    return Expanded(
      child: StaggeredEntryWidget(
        index: index,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: layout.scale(8),
            vertical: layout.scale(12),
          ),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.border),
          ),
          child: Column(
            children: [
              Icon(icon, color: AppTheme.accentCyan, size: layout.scale(20)),
              const SizedBox(height: 6),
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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: layout.fontSize(10.5),
                ),
              ),
            ],
          ),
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
    final isBike = driver.vehicleCategory == 'BIKE';
    final maxKg = driver.effectiveMaxCargoWeightKg.toStringAsFixed(0);

    return Material(
      key: const Key('driver_cargo_settings_card'),
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: c.border),
      ),
      child: Padding(
        padding: EdgeInsets.all(layout.scale(14)),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppTheme.amberWarning.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.local_shipping_rounded,
                  color: AppTheme.amberWarning,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Swift Cargo Settings',
                  style: TextStyle(
                    fontSize: layout.fontSize(14.5),
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
              ),
              Container(
                key: const Key('cargo_weight_limit_pill'),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppTheme.amberWarning.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Max $maxKg kg',
                  style: const TextStyle(
                    color: AppTheme.amberWarning,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            key: const Key('accept_cargo_switch'),
            contentPadding: EdgeInsets.zero,
            value: driver.acceptsCargo,
            activeThumbColor: AppTheme.emeraldGreen,
            title: Text(
              'Accept Cargo Deliveries',
              style: TextStyle(
                fontSize: layout.fontSize(13),
                fontWeight: FontWeight.w600,
                color: c.textPrimary,
              ),
            ),
            subtitle: Text(
              'Receive parcel requests up to $maxKg kg on your radar',
              style: TextStyle(
                fontSize: layout.fontSize(11.5),
                color: c.textSecondary,
              ),
            ),
            onChanged: (val) => driverProv.updateCargoSettings(acceptsCargo: val),
          ),
          if (isBike)
            SwitchListTile.adaptive(
              key: const Key('delivery_rack_switch'),
              contentPadding: EdgeInsets.zero,
              value: driver.hasDeliveryRack,
              activeThumbColor: AppTheme.amberWarning,
              title: Text(
                'Rear Delivery Rack Installed',
                style: TextStyle(
                  fontSize: layout.fontSize(13),
                  fontWeight: FontWeight.w600,
                  color: c.textPrimary,
                ),
              ),
              subtitle: Text(
                'Unlocks 15 kg bike cargo limit (10 kg without rack)',
                style: TextStyle(
                  fontSize: layout.fontSize(11.5),
                  color: c.textSecondary,
                ),
              ),
              onChanged: (val) => driverProv.updateCargoSettings(hasDeliveryRack: val),
            ),
        ],
      ),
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
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: EdgeInsets.all(layout.scale(14)),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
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
                        fontSize: layout.fontSize(11.5),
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
    const rails = <({String id, String label, String hint})>[
      (
        id: 'jazzcash',
        label: 'JazzCash wallet',
        hint: 'Mobile number, e.g. 03001234567',
      ),
      (
        id: 'easypaisa',
        label: 'Easypaisa wallet',
        hint: 'Mobile number, e.g. 03451234567',
      ),
      (
        id: 'raast',
        label: 'Raast / bank transfer',
        hint: 'IBAN, e.g. PK36SCBL0000001123456702',
      ),
      (
        id: 'manual',
        label: 'Manual settlement',
        hint: 'Account note for our team',
      ),
    ];

    var selectedRail = rails.first.id;
    final destinationController = TextEditingController();

    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final c = AppColors.of(ctx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) => Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Withdraw ${CurrencyFormatter.format(availableBalance)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 17,
                    color: c.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Your final available balance is confirmed by the server.',
                  style: TextStyle(fontSize: 12, color: c.textMuted),
                ),
                const SizedBox(height: 16),
                for (final rail in rails)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    onTap: () => setSheetState(() => selectedRail = rail.id),
                    leading: Icon(
                      selectedRail == rail.id
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: selectedRail == rail.id
                          ? AppTheme.primaryBlue
                          : c.textMuted,
                    ),
                    title: Text(
                      rail.label,
                      style: TextStyle(fontSize: 14, color: c.textPrimary),
                    ),
                  ),
                const SizedBox(height: 4),
                TextField(
                  controller: destinationController,
                  decoration: InputDecoration(
                    labelText: 'Destination',
                    hintText: rails
                        .firstWhere((r) => r.id == selectedRail)
                        .hint,
                  ),
                ),
                const SizedBox(height: 18),
                ElevatedButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('Request payout'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (confirmed != true) return;

    final destination = destinationController.text.trim();
    if (destination.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Enter the wallet number or IBAN to pay out to.'),
          backgroundColor: AppTheme.sunsetCoral,
        ),
      );
      return;
    }

    final result = await _viewModel.requestPayout(
      amount: availableBalance,
      rail: selectedRail,
      destination: destination,
    );

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: result.accepted
            ? AppTheme.emeraldGreen
            : AppTheme.sunsetCoral,
        duration: Duration(seconds: result.accepted ? 4 : 8),
      ),
    );
  }
}
