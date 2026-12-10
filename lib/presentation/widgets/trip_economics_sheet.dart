import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../../services/ad_service.dart';
import '../../services/fuel_price_service.dart';
import '../../services/map_service.dart';
import '../../services/pricing_ml_service.dart';
import '../common/native_ad_card_widget.dart';
import '../view_models/responsive_layout_helper.dart';

/// Modal bottom sheet and inline card displaying real-time trip economics:
/// - Live fuel rates fetched from the internet (OGRA Pakistan) with manual/auto sync
/// - Seating capacity and seat reservation (1 for bike, 2 for rikshaw, 4 for car)
/// - Fuel consumption and fuel cost calculated with vehicle mileage & petrol rates
/// - Wear-and-tear vehicle maintenance charges
/// - 2% platform service charges
/// - Step-by-step transparent mathematical formulas and calculation breakdown
/// - Net driver take-home profit & earning rate per minute
class TripEconomicsSheet extends StatefulWidget {
  final TripEconomics economics;
  final bool isDriverView;
  final ValueChanged<int>? onSeatCountChanged;
  final CarEngineTier? carEngineTier;
  final bool? acEnabled;
  final List<RouteLegSummary> legs;
  final int stopCount;

  const TripEconomicsSheet({
    super.key,
    required this.economics,
    this.isDriverView = false,
    this.onSeatCountChanged,
    this.carEngineTier,
    this.acEnabled,
    this.legs = const [],
    this.stopCount = 0,
  });

  static TripEconomics _sanitizeEconomics(
    TripEconomics economics, {
    CarEngineTier? carEngineTier,
    bool? acEnabled,
  }) {
    final distInvalid =
        economics.distanceKm.isNaN ||
        economics.distanceKm.isInfinite ||
        economics.distanceKm < 0.5;
    final durInvalid =
        economics.durationMin.isNaN ||
        economics.durationMin.isInfinite ||
        economics.durationMin < 2.0;
    if (!distInvalid && !durInvalid) return economics;

    return TripEconomics.calculate(
      distanceKm: distInvalid ? 0.5 : economics.distanceKm,
      durationMin: durInvalid ? 2.0 : economics.durationMin,
      fare: economics.totalFare.isNaN ? 50.0 : economics.totalFare,
      vehicleType: economics.vehicleType,
      bookedSeats: economics.bookedSeats,
      isAiPredicted: economics.isAiPredicted,
      carEngineTier: carEngineTier ?? economics.carEngineTier,
      acEnabled: acEnabled ?? economics.acEnabled,
      fuelPricePerL: economics.fuelPricePerL,
      fuelPriceSource: economics.fuelPriceSource,
      isFuelPriceLive: economics.isFuelPriceLive,
    );
  }

  static void show(
    BuildContext context, {
    required TripEconomics economics,
    bool isDriverView = false,
    ValueChanged<int>? onSeatCountChanged,
    CarEngineTier? carEngineTier,
    bool? acEnabled,
    List<RouteLegSummary> legs = const [],
    int stopCount = 0,
  }) {
    final safeEconomics = _sanitizeEconomics(
      economics,
      carEngineTier: carEngineTier,
      acEnabled: acEnabled,
    );
    showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => TripEconomicsSheet(
        economics: safeEconomics,
        isDriverView: isDriverView,
        onSeatCountChanged: onSeatCountChanged,
        carEngineTier: carEngineTier,
        acEnabled: acEnabled,
        legs: legs,
        stopCount: stopCount,
      ),
    );
  }

  @override
  State<TripEconomicsSheet> createState() => _TripEconomicsSheetState();
}

class _TripEconomicsSheetState extends State<TripEconomicsSheet> {
  late TripEconomics _econ;
  bool _isRefreshingFuel = false;
  bool _showFormulas = true;

  @override
  void initState() {
    super.initState();
    AdService.instance.pushNativeAdSurface();
    _econ = TripEconomicsSheet._sanitizeEconomics(
      widget.economics,
      carEngineTier: widget.carEngineTier,
      acEnabled: widget.acEnabled,
    );
    // Check for fresh internet fuel rates on open and auto-update
    FuelPriceService().fetchLivePrices().then((live) async {
      if (mounted &&
          (live.petrolPricePerL != _econ.fuelPricePerL ||
              live.isLive != _econ.isFuelPriceLive)) {
        final updated = await _recalculateEconomics(
          fuelPrice: live.petrolPricePerL,
          source: live.source,
          isLive: live.isLive,
        );
        if (mounted) setState(() => _econ = updated);
      }
    });
  }

  @override
  void dispose() {
    AdService.instance.popNativeAdSurface();
    super.dispose();
  }

  Future<TripEconomics> _recalculateEconomics({
    required double fuelPrice,
    required String source,
    required bool isLive,
    int? overrideSeats,
  }) async {
    final seats = overrideSeats ?? _econ.bookedSeats;
    final effectiveTier = widget.carEngineTier ?? _econ.carEngineTier;
    final effectiveAc = widget.acEnabled ??
        _econ.acEnabled ??
        (_econ.vehicleType == VehicleType.car || _econ.vehicleType == VehicleType.sevenSeater);

    if (_econ.isAiPredicted) {
      return await PricingMLService().predictTripEconomics(
        distanceKm: _econ.distanceKm,
        durationMin: _econ.durationMin.round(),
        vehicleType: _econ.vehicleType,
        bookedSeats: seats,
        fuelPrice: fuelPrice,
        carEngineTier: effectiveTier,
        acEnabled: effectiveAc,
        platformFeeRate: _econ.platformFeeRate,
      );
    } else {
      return TripEconomics.calculate(
        distanceKm: _econ.distanceKm,
        durationMin: _econ.durationMin,
        fare: _econ.totalFare,
        vehicleType: _econ.vehicleType,
        bookedSeats: seats,
        fuelPricePerL: fuelPrice,
        fuelPriceSource: source,
        isFuelPriceLive: isLive,
        isAiPredicted: _econ.isAiPredicted,
        carEngineTier: effectiveTier,
        acEnabled: effectiveAc,
        platformFeeRate: _econ.platformFeeRate,
      );
    }
  }

  Future<void> _refreshLiveFuel() async {
    setState(() => _isRefreshingFuel = true);
    final live = await FuelPriceService().fetchLivePrices(force: true);
    if (!mounted) return;
    final updated = await _recalculateEconomics(
      fuelPrice: live.petrolPricePerL,
      source: live.source,
      isLive: live.isLive,
    );
    if (!mounted) return;
    setState(() {
      _isRefreshingFuel = false;
      _econ = updated;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Live Rates Updated: PKR ${live.petrolPricePerL.toStringAsFixed(1)}/L (${live.source})',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: AppTheme.emeraldGreen,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final c = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final vType = _econ.vehicleType;
    final screenSize = MediaQuery.sizeOf(context);
    final horizontalPad = (screenSize.width * 0.045).clamp(16.0, 22.0);
    final sectionGap = (screenSize.height * 0.015).clamp(12.0, 16.0);

    return SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 600,
            maxHeight: screenSize.height * 0.88,
          ),
          child: Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF131927) : Colors.white,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.3),
                  blurRadius: 20,
                  offset: const Offset(0, -4),
                ),
              ],
            ),
            padding: EdgeInsets.fromLTRB(
              horizontalPad,
              0,
              horizontalPad,
              MediaQuery.of(context).padding.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Drag handle
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 14),
                    child: Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.grey.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),

                  // Row 1: Vehicle Icon Badge, Full-Width Title, Close Button
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: AppTheme.primaryBlue.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          vType.icon,
                          color: AppTheme.primaryBlue,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${vType.title} • Trip Economics',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: layout.fontSize(17.5),
                                fontWeight: FontWeight.w800,
                                height: 1.2,
                                color: c.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${_econ.distanceKm.toStringAsFixed(1)} km • ${_econ.durationMin.round()} mins',
                              style: TextStyle(
                                fontSize: layout.fontSize(13),
                                color: AppTheme.slateMuted,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Material(
                        color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.08),
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => Navigator.of(context).pop(),
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 12),

                  // Row 2: Commission & AI Predictive Badges
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: AppTheme.emeraldGreen.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.verified_rounded,
                              color: AppTheme.emeraldGreen,
                              size: 14,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '2% Platform Fee • 98% to Driver',
                              style: TextStyle(
                                fontSize: layout.fontSize(11),
                                fontWeight: FontWeight.w800,
                                color: AppTheme.emeraldGreen,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (widget.stopCount > 0 || widget.legs.length > 1)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppTheme.amberWarning.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: AppTheme.amberWarning.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Text(
                            '${widget.stopCount > 0 ? widget.stopCount : (widget.legs.length - 1)} Transit Stop(s) • 3 min free/stop',
                            style: TextStyle(
                              fontSize: layout.fontSize(11),
                              fontWeight: FontWeight.w800,
                              color: AppTheme.amberWarning,
                            ),
                          ),
                        ),
                      if (_econ.isAiPredicted)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: AppTheme.emeraldGreen.withValues(alpha: 0.6),
                              width: 1.2,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.auto_awesome,
                                color: AppTheme.emeraldGreen,
                                size: 13,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'AI Predictive Model',
                                style: TextStyle(
                                  fontSize: layout.fontSize(10.5),
                                  fontWeight: FontWeight.w800,
                                  color: AppTheme.emeraldGreen,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),

                  SizedBox(height: sectionGap),

            // Live Fuel Internet Rates Banner with Sync Button
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: _econ.isFuelPriceLive
                    ? AppTheme.emeraldGreen.withValues(alpha: 0.10)
                    : Colors.amber.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _econ.isFuelPriceLive
                      ? AppTheme.emeraldGreen.withValues(alpha: 0.35)
                      : Colors.amber.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _econ.isFuelPriceLive ? Icons.sensors_rounded : Icons.cloud_done_rounded,
                    color: _econ.isFuelPriceLive ? AppTheme.emeraldGreen : Colors.amber.shade800,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              'LIVE PETROL PRICE: ',
                              style: TextStyle(
                                fontSize: layout.fontSize(10),
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                                color: _econ.isFuelPriceLive
                                    ? AppTheme.emeraldGreen
                                    : Colors.amber.shade900,
                              ),
                            ),
                            Text(
                              'PKR ${_econ.fuelPricePerL.toStringAsFixed(1)} / Liter',
                              style: TextStyle(
                                fontSize: layout.fontSize(11),
                                fontWeight: FontWeight.w900,
                                color: isDark ? Colors.white : c.textPrimary,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          'Source: ${_econ.fuelPriceSource}',
                          style: TextStyle(
                            fontSize: layout.fontSize(9.5),
                            color: AppTheme.slateMuted,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: _isRefreshingFuel ? null : _refreshLiveFuel,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: _isRefreshingFuel
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(
                              Icons.refresh_rounded,
                              size: 18,
                              color: AppTheme.accentCyan,
                            ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Seating Reservation Selector / Indicator
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.04)
                    : Colors.grey.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.airline_seat_recline_normal_rounded,
                            size: 18,
                            color: AppTheme.accentCyan,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Seating Reservation',
                            style: TextStyle(
                              fontSize: layout.fontSize(13),
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        '${_econ.bookedSeats} of ${vType.seats} ${_econ.bookedSeats == 1 ? 'Seat' : 'Seats'}',
                        style: TextStyle(
                          fontSize: layout.fontSize(12.5),
                          fontWeight: FontWeight.w800,
                          color: AppTheme.primaryBlue,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    vType == VehicleType.bike
                        ? '1 Passenger Seat (Solo Passenger • Direct Trip)'
                        : vType == VehicleType.rikshaw
                            ? 'Private Auto Rikshaw (Direct Trip)'
                            : vType == VehicleType.sevenSeater
                                ? 'Shared MPV (1-5 Seats) or Entire Van (6 Seats)'
                                : 'Shared Carpool (1-3 Seats) or Entire Car (4 Seats)',
                    style: TextStyle(
                      fontSize: layout.fontSize(11),
                      color: AppTheme.slateMuted,
                    ),
                  ),
                  if (widget.onSeatCountChanged != null &&
                      (vType == VehicleType.car || vType == VehicleType.sevenSeater)) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: List.generate(vType.seats, (idx) {
                        final seatNum = idx + 1;
                        final isSelected = seatNum == _econ.bookedSeats;
                        return Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(right: idx < vType.seats - 1 ? 6 : 0),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () async {
                                widget.onSeatCountChanged?.call(seatNum);
                                final updated = await _recalculateEconomics(
                                  fuelPrice: _econ.fuelPricePerL,
                                  source: _econ.fuelPriceSource,
                                  isLive: _econ.isFuelPriceLive,
                                  overrideSeats: seatNum,
                                );
                                if (mounted) setState(() => _econ = updated);
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? AppTheme.primaryBlue
                                      : isDark
                                          ? Colors.white.withValues(alpha: 0.05)
                                          : Colors.grey.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: isSelected ? AppTheme.primaryBlue : c.border,
                                    width: isSelected ? 1.5 : 1,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    Icon(
                                      Icons.person,
                                      size: 16,
                                      color: isSelected ? Colors.white : AppTheme.slateMuted,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      seatNum == vType.seats && vType.seats > 2
                                          ? '$seatNum (Full)'
                                          : '$seatNum ${seatNum == 1 ? 'Seat' : 'Seats'}',
                                      style: TextStyle(
                                        fontSize: layout.fontSize(10.5),
                                        fontWeight: FontWeight.w700,
                                        color: isSelected ? Colors.white : c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Economics Breakdown Items
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1B2335) : const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: c.border),
              ),
              child: Column(
                children: [
                  _buildRow(
                    layout: layout,
                    c: c,
                    icon: Icons.local_gas_station_rounded,
                    iconColor: Colors.amber.shade700,
                    title: widget.isDriverView
                        ? (_econ.isPredictedFromGoogleMaps
                            ? 'Fuel (Google Maps Traffic Calibrated)'
                            : 'Fuel Consumption')
                        : 'Estimated Fuel Cost',
                    subtitle: _econ.trafficConditionNote != null
                        ? '${_econ.distanceKm.toStringAsFixed(1)}km @ ${_econ.vehicleMileageKmPerL.toStringAsFixed(1)} km/L · ${_econ.trafficConditionNote}'
                        : '${_econ.distanceKm.toStringAsFixed(1)}km @ ${_econ.vehicleMileageKmPerL.toStringAsFixed(0)} km/L (Rs ${_econ.fuelPricePerL.toInt()}/L)',
                    trailing: widget.isDriverView
                        ? '- PKR ${_econ.fuelCost.toStringAsFixed(0)}'
                        : 'PKR ${_econ.fuelCost.toStringAsFixed(0)}',
                    trailingColor: Colors.orange.shade700,
                  ),
                  Divider(height: 28, color: c.border.withValues(alpha: 0.6)),
                  _buildRow(
                    layout: layout,
                    c: c,
                    icon: Icons.build_circle_rounded,
                    iconColor: Colors.blueGrey,
                    title: widget.isDriverView
                        ? 'Maintenance & Wear'
                        : 'Vehicle Operating & Maintenance',
                    subtitle:
                        'Oil, tires, brakes @ Rs ${_econ.maintenanceRatePerKm.toStringAsFixed(1)}/km',
                    trailing: widget.isDriverView
                        ? '- PKR ${_econ.maintenanceCost.toStringAsFixed(0)}'
                        : 'PKR ${_econ.maintenanceCost.toStringAsFixed(0)}',
                    trailingColor: Colors.blueGrey,
                  ),
                  Divider(height: 28, color: c.border.withValues(alpha: 0.6)),
                  _buildRow(
                    layout: layout,
                    c: c,
                    icon: Icons.shield_rounded,
                    iconColor: AppTheme.emeraldGreen,
                    title: 'Swift Ride Service Fee (2%)',
                    subtitle: 'Permanent 2% platform facilitation fee (98% to driver)',
                    trailing: widget.isDriverView
                        ? '- PKR ${_econ.serviceCharges.toStringAsFixed(1)}'
                        : 'PKR ${_econ.serviceCharges.toStringAsFixed(1)}',
                    trailingColor: AppTheme.emeraldGreen,
                  ),
                  Divider(height: 28, color: c.border.withValues(alpha: 0.6)),
                  _buildRow(
                    layout: layout,
                    c: c,
                    icon: Icons.account_balance_wallet_rounded,
                    iconColor: AppTheme.emeraldGreen,
                    title: widget.isDriverView
                        ? 'Driver Net Payout (98% Gross)'
                        : 'Captain Payout (98%)',
                    subtitle: widget.isDriverView
                        ? 'Gross fare retained before fuel & wear deductions'
                        : '98% of your fare goes directly to the captain',
                    trailing: 'PKR ${(_econ.totalFare - _econ.serviceCharges).toStringAsFixed(1)}',
                    trailingColor: AppTheme.emeraldGreen,
                    isBold: true,
                  ),
                  if (widget.isDriverView) ...[
                    Divider(height: 28, color: c.border.withValues(alpha: 0.6)),
                    _buildRow(
                      layout: layout,
                      c: c,
                      icon: Icons.savings_rounded,
                      iconColor: AppTheme.accentCyan,
                      title: 'Real Take-Home (After Fuel & Wear)',
                      subtitle: 'Net retained earnings after fuel, wear, and 2% fee',
                      trailing: 'PKR ${_econ.driverNetProfit.toStringAsFixed(1)}',
                      trailingColor: AppTheme.accentCyan,
                      isBold: true,
                    ),
                  ],
                  Divider(height: 28, color: c.border.withValues(alpha: 0.6)),
                  _buildRow(
                    layout: layout,
                    c: c,
                    icon: Icons.receipt_long_rounded,
                    iconColor: AppTheme.primaryBlue,
                    title: 'Total Passenger Fare',
                    subtitle: widget.isDriverView
                        ? 'Gross amount paid by passenger'
                        : 'Agreed trip payment',
                    trailing: 'PKR ${_econ.totalFare.toStringAsFixed(0)}',
                    trailingColor: c.textPrimary,
                    isBold: true,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Step-by-Step Transparent Mathematical Formulas & Proof Card
            Container(
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF161F30) : const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: AppTheme.accentCyan.withValues(alpha: 0.35),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => setState(() => _showFormulas = !_showFormulas),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(
                        children: [
                          const Icon(Icons.calculate_rounded, color: AppTheme.accentCyan, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Live Mathematical Calculations & Formulas',
                              style: TextStyle(
                                fontSize: layout.fontSize(12.5),
                                fontWeight: FontWeight.w800,
                                color: isDark ? Colors.white : c.textPrimary,
                              ),
                            ),
                          ),
                          Icon(
                            _showFormulas ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                            color: AppTheme.accentCyan,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_showFormulas) ...[
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildFormulaStep(
                            step: _econ.isAiPredicted
                                ? '1. ⛽ AI Predicted Fuel Consumption'
                                : '1. Fuel Needed',
                            formula: _econ.isAiPredicted
                                ? 'Multi-Output Neural Net (TFLite)'
                                : 'Distance ÷ Mileage',
                            calculation: _econ.isAiPredicted
                                ? 'Payload & friction inferred'
                                : '${_econ.distanceKm.toStringAsFixed(1)} km ÷ ${_econ.vehicleMileageKmPerL.toStringAsFixed(1)} km/L',
                            result: '${_econ.fuelConsumedLiters.toStringAsFixed(2)} Liters',
                            layout: layout,
                            c: c,
                          ),
                          const SizedBox(height: 10),
                          _buildFormulaStep(
                            step: '2. Fuel Cost',
                            formula: 'Liters × Live Petrol Rate',
                            calculation:
                                '${_econ.fuelConsumedLiters.toStringAsFixed(2)} L × PKR ${_econ.fuelPricePerL.toStringAsFixed(1)}/L',
                            result: 'PKR ${_econ.fuelCost.toStringAsFixed(1)}',
                            layout: layout,
                            c: c,
                          ),
                          const SizedBox(height: 10),
                          _buildFormulaStep(
                            step: _econ.isAiPredicted
                                ? '3. 🔧 AI Route Wear & Stress'
                                : '3. Vehicle Maintenance',
                            formula: _econ.isAiPredicted
                                ? 'Neural Stress Regression'
                                : 'Distance × Wear Rate',
                            calculation: _econ.isAiPredicted
                                ? 'Stop-and-go congestion stress adjusted'
                                : '${_econ.distanceKm.toStringAsFixed(1)} km × PKR ${_econ.maintenanceRatePerKm.toStringAsFixed(1)}/km',
                            result: 'PKR ${_econ.maintenanceCost.toStringAsFixed(1)}',
                            layout: layout,
                            c: c,
                          ),
                          const SizedBox(height: 10),
                          _buildFormulaStep(
                            step: '4. Service Charges',
                            formula: 'Platform Facilitation Fee',
                            calculation: 'Swift Ride Service Fee (2%): -PKR ${_econ.serviceCharges.toStringAsFixed(1)}',
                            result: 'PKR ${_econ.serviceCharges.toStringAsFixed(1)}',
                            layout: layout,
                            c: c,
                          ),
                          const SizedBox(height: 10),
                          if (widget.isDriverView)
                            _buildFormulaStep(
                              step: '5. Real Take-Home (After Fuel & Wear)',
                              formula: 'Fare - (Fuel + Maint + 2% Service Fee)',
                              calculation:
                                  'PKR ${_econ.totalFare.toStringAsFixed(0)} - (PKR ${_econ.fuelCost.toStringAsFixed(1)} + PKR ${_econ.maintenanceCost.toStringAsFixed(1)} + PKR ${_econ.serviceCharges.toStringAsFixed(1)})',
                              result: 'PKR ${_econ.driverNetProfit.toStringAsFixed(1)} Real Take-Home',
                              layout: layout,
                              c: c,
                              isHighlighted: true,
                            )
                          else
                            _buildFormulaStep(
                              step: '5. Direct Captain Payout (98%)',
                              formula: 'Total Fare - 2% Platform Fee',
                              calculation:
                                  'PKR ${_econ.totalFare.toStringAsFixed(0)} - PKR ${_econ.serviceCharges.toStringAsFixed(1)}',
                              result: 'PKR ${(_econ.totalFare - _econ.serviceCharges).toStringAsFixed(0)} to Captain',
                              layout: layout,
                              c: c,
                              isHighlighted: true,
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Driver Net Profit / Rider Fairness Highlight Banner
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    AppTheme.emeraldGreen.withValues(alpha: 0.18),
                    AppTheme.accentCyan.withValues(alpha: 0.12),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: AppTheme.emeraldGreen.withValues(alpha: 0.45),
                  width: 1.5,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: const BoxDecoration(
                      color: AppTheme.emeraldGreen,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      widget.isDriverView
                          ? Icons.account_balance_wallet_rounded
                          : Icons.volunteer_activism_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.isDriverView
                              ? 'YOUR REAL TAKE-HOME PROFIT'
                              : 'FAIR FARE SPLIT (98% TO CAPTAIN)',
                          style: TextStyle(
                            fontSize: layout.fontSize(11),
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                            color: AppTheme.emeraldGreen,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.isDriverView
                              ? 'PKR ${_econ.driverNetProfit.toStringAsFixed(0)}'
                              : 'PKR ${(_econ.totalFare - _econ.serviceCharges).toStringAsFixed(0)}',
                          style: TextStyle(
                            fontSize: layout.fontSize(22),
                            fontWeight: FontWeight.w900,
                            color: isDark ? Colors.white : AppTheme.darkNavy,
                          ),
                        ),
                        Text(
                          widget.isDriverView
                              ? 'Earning rate: ~Rs ${_econ.profitPerMinute.toStringAsFixed(1)} / minute after all expenses'
                              : '98% goes directly to your captain • Swift Ride charges only 2% platform fee',
                          style: TextStyle(
                            fontSize: layout.fontSize(11),
                            fontWeight: FontWeight.w500,
                            color: AppTheme.slateMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),

            // Dismiss Button
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Text(
                'Done',
                style: TextStyle(
                  fontSize: layout.fontSize(14),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),

            const SizedBox(height: 12),
            const NativeAdCardWidget(
              templateType: TemplateType.medium,
              debugSource: 'trip_economics',
              margin: EdgeInsets.zero,
            ),
          ],
        ),
      ),
    ),
  ),
),
);
  }

  Widget _buildFormulaStep({
    required String step,
    required String formula,
    required String calculation,
    required String result,
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    bool isHighlighted = false,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isHighlighted
            ? AppTheme.emeraldGreen.withValues(alpha: 0.12)
            : Colors.black.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
        border: isHighlighted
            ? Border.all(color: AppTheme.emeraldGreen.withValues(alpha: 0.4))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            step,
            style: TextStyle(
              fontSize: layout.fontSize(12),
              fontWeight: FontWeight.w800,
              color: isHighlighted ? AppTheme.emeraldGreen : AppTheme.accentCyan,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            formula,
            style: TextStyle(
              fontSize: layout.fontSize(10.5),
              fontStyle: FontStyle.italic,
              color: AppTheme.slateMuted,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  calculation,
                  style: TextStyle(
                    fontSize: layout.fontSize(11),
                    fontFamily: 'monospace',
                    color: c.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                result,
                style: TextStyle(
                  fontSize: layout.fontSize(11.5),
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: isHighlighted ? AppTheme.emeraldGreen : c.textPrimary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRow({
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required String trailing,
    required Color trailingColor,
    bool isBold = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(icon, size: 18, color: iconColor),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: layout.fontSize(12.5),
                  fontWeight: isBold ? FontWeight.w800 : FontWeight.w600,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: layout.fontSize(10.5),
                  color: AppTheme.slateMuted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Text(
          trailing,
          style: TextStyle(
            fontSize: layout.fontSize(13.5),
            fontWeight: isBold ? FontWeight.w800 : FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: trailingColor,
          ),
        ),
      ],
    );
  }
}
