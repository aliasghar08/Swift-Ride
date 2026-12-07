import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/currency_formatter.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../view_models/responsive_layout_helper.dart';

/// Role-filtered bottom sheet showing Shared Ride Economics.
///
/// - When [isDriverView] is `false` (Passenger View), it strictly hides
///   captain net profit, net margin, and other passengers' private details,
///   displaying only the passenger's own traveled distance, live traffic
///   condition, estimated fuel share, Solo Max -> Current Live Fare savings,
///   and the 2% / 98% platform-to-captain payout split.
/// - When [isDriverView] is `true` (Driver View), it shows full route + detour
///   distance, total fuel consumption at the live petrol rate, wear-and-tear
///   maintenance, per-passenger live fares, platform fee (2% or 0% waiver),
///   and `driverPureNetProfitPkr` with PKR/min earning rate.
class SharedTripEconomicsSheet extends StatelessWidget {
  final RideModel ride;
  final bool isDriverView;
  final double fuelPricePerL;
  final double platformFeeRate;
  final double detourKm;

  const SharedTripEconomicsSheet({
    super.key,
    required this.ride,
    this.isDriverView = false,
    this.fuelPricePerL = 285.0,
    this.platformFeeRate = 0.02,
    this.detourKm = 0.0,
  });

  static Future<void> show(
    BuildContext context, {
    required RideModel ride,
    bool isDriverView = false,
    double fuelPricePerL = 285.0,
    double platformFeeRate = 0.02,
    double detourKm = 0.0,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SharedTripEconomicsSheet(
        ride: ride,
        isDriverView: isDriverView,
        fuelPricePerL: fuelPricePerL,
        platformFeeRate: platformFeeRate,
        detourKm: detourKm,
      ),
    );
  }

  String _trafficLabel(double congestionRatio) {
    if (congestionRatio >= 1.55) return 'Heavy Traffic';
    if (congestionRatio >= 1.2) return 'Moderate Traffic';
    return 'Free-Flow Traffic';
  }

  Color _trafficColor(double congestionRatio) {
    if (congestionRatio >= 1.55) return const Color(0xFFEF4444);
    if (congestionRatio >= 1.2) return const Color(0xFFF59E0B);
    return AppTheme.emeraldGreen;
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final c = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final vType = VehicleTypeX.fromString(ride.vehicleType);
    final profile = VehiclePoolingProfile.forVehicle(vType);

    final primaryLeg = ride.activeLegs.isNotEmpty
        ? ride.activeLegs.first
        : SharedPassengerLeg(
            passengerUid: ride.riderId,
            rideId: ride.id,
            bookedSeats: ride.bookedSeats,
            soloDistanceKm: ride.distanceKm,
            sharedDistanceKm: 0.0,
            soloMaxFare: ride.soloMaxFare,
            currentFare: ride.currentEffectiveFare,
          );

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.86,
      ),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0F172A) : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: c.textMuted.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 14, 10),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.people_alt_rounded,
                    color: AppTheme.emeraldGreen,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isDriverView
                            ? 'Shared Trip Captain Economics'
                            : 'Shared Passenger Fare Breakdown',
                        style: TextStyle(
                          fontSize: layout.fontSize(15.5),
                          fontWeight: FontWeight.w800,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        '${vType.title} • Corridor ≤ ${profile.maxDetourKm.toStringAsFixed(1)} km',
                        style: TextStyle(
                          fontSize: layout.fontSize(11.5),
                          color: c.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded, color: c.textMuted),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
              child: isDriverView
                  ? _buildDriverBody(context, layout, c, isDark, vType)
                  : _buildPassengerBody(
                      context,
                      layout,
                      c,
                      isDark,
                      vType,
                      primaryLeg,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPassengerBody(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    bool isDark,
    VehicleType vType,
    SharedPassengerLeg leg,
  ) {
    final trafficLabel = _trafficLabel(leg.congestionRatio);
    final trafficColor = _trafficColor(leg.congestionRatio);
    final kmPerL = vType == VehicleType.rikshaw
        ? 25.0
        : (vType == VehicleType.sevenSeater ? 10.5 : 14.0);
    final fallbackFuel =
        ((leg.totalDistanceKm > 0 ? leg.totalDistanceKm : ride.distanceKm) /
                kmPerL) *
            fuelPricePerL *
            (1 + (leg.congestionRatio - 1).clamp(0.0, 2.0) * 0.35);
    final fuelSharePkr =
        leg.estimatedFuelSharePkr > 0 ? leg.estimatedFuelSharePkr : fallbackFuel;
    final feePct = (platformFeeRate * 100).round();
    final captainPct = 100 - feePct;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppTheme.emeraldGreen.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppTheme.emeraldGreen.withValues(alpha: 0.32),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Solo Max Fare',
                      style: TextStyle(
                        fontSize: layout.fontSize(11),
                        color: c.textMuted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      CurrencyFormatter.format(ride.soloMaxFare),
                      style: TextStyle(
                        fontSize: layout.fontSize(14),
                        fontWeight: FontWeight.w700,
                        decoration: ride.totalSavedPkr > 0
                            ? TextDecoration.lineThrough
                            : null,
                        color: ride.totalSavedPkr > 0
                            ? c.textMuted
                            : c.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Current Live Fare',
                      style: TextStyle(
                        fontSize: layout.fontSize(11),
                        color: c.textMuted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      CurrencyFormatter.format(ride.currentEffectiveFare),
                      style: TextStyle(
                        fontSize: layout.fontSize(16),
                        fontWeight: FontWeight.w800,
                        color: AppTheme.emeraldGreen,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Saved So Far',
                    style: TextStyle(
                      fontSize: layout.fontSize(11),
                      color: c.textMuted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    CurrencyFormatter.format(ride.totalSavedPkr),
                    style: TextStyle(
                      fontSize: layout.fontSize(14.5),
                      fontWeight: FontWeight.w800,
                      color: AppTheme.accentCyan,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _infoCard(
          isDark: isDark,
          c: c,
          children: [
            _metricRow(
              layout: layout,
              c: c,
              label: 'Your Solo Distance',
              value: '${leg.soloDistanceKm.toStringAsFixed(1)} km',
            ),
            const SizedBox(height: 8),
            _metricRow(
              layout: layout,
              c: c,
              label: 'Your Shared Corridor Distance',
              value: '${leg.sharedDistanceKm.toStringAsFixed(1)} km',
              valueColor: AppTheme.emeraldGreen,
            ),
            const SizedBox(height: 8),
            _metricRow(
              layout: layout,
              c: c,
              label: 'Live Traffic Condition',
              value: trafficLabel,
              valueColor: trafficColor,
            ),
            const SizedBox(height: 8),
            _metricRow(
              layout: layout,
              c: c,
              label: 'Estimated Fuel Share',
              value: CurrencyFormatter.format(fuelSharePkr),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppTheme.accentCyan.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: AppTheme.accentCyan.withValues(alpha: 0.3),
            ),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.verified_user_rounded,
                size: 18,
                color: AppTheme.accentCyan,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$feePct% Swift Ride Platform Fee • $captainPct% Captain Payout',
                  style: TextStyle(
                    fontSize: layout.fontSize(12),
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDriverBody(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    bool isDark,
    VehicleType vType,
  ) {
    final legs = ride.activeLegs.isNotEmpty
        ? ride.activeLegs
        : [
            SharedPassengerLeg(
              passengerUid: ride.riderId,
              rideId: ride.id,
              bookedSeats: ride.bookedSeats,
              soloDistanceKm: ride.distanceKm,
              sharedDistanceKm: 0.0,
              soloMaxFare: ride.soloMaxFare,
              currentFare: ride.currentEffectiveFare,
            ),
          ];

    final totalRouteKm = ride.distanceKm + detourKm;
    final avgCongestion = legs
            .map((l) => l.congestionRatio)
            .fold<double>(0.0, (a, b) => a + b) /
        legs.length;
    final kmPerL = vType == VehicleType.rikshaw
        ? 25.0
        : (vType == VehicleType.sevenSeater ? 10.5 : 14.0);
    final fuelLiters = (totalRouteKm / kmPerL) *
        (1 + (avgCongestion - 1).clamp(0.0, 2.0) * 0.35);
    final totalFuelCost = fuelLiters * fuelPricePerL;
    final wearPerKm = vType == VehicleType.rikshaw
        ? 4.0
        : (vType == VehicleType.sevenSeater ? 11.5 : 8.5);
    final totalWearCost =
        totalRouteKm * wearPerKm * (1 + (avgCongestion - 1).clamp(0.0, 2.0) * 0.50);

    final totalPassengerFares = legs.fold<double>(
      0.0,
      (sum, l) => sum + l.currentFare,
    );
    final totalPlatformFee = legs.fold<double>(0.0, (sum, l) {
      if (l.platformFeePkr > 0) return sum + l.platformFeePkr;
      return sum + (l.currentFare * platformFeeRate);
    });
    final effectivePlatformFee =
        platformFeeRate <= 0 ? 0.0 : totalPlatformFee;
    final driverPureNetProfitPkr =
        totalPassengerFares - effectivePlatformFee - totalFuelCost - totalWearCost;
    final durationMin = ride.durationMin > 0 ? ride.durationMin : 15;
    final pkrPerMin = driverPureNetProfitPkr / durationMin;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: AppTheme.emeraldGreen.withValues(alpha: 0.38),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Driver Pure Net Profit',
                      style: TextStyle(
                        fontSize: layout.fontSize(11),
                        color: c.textMuted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      CurrencyFormatter.format(driverPureNetProfitPkr),
                      style: TextStyle(
                        fontSize: layout.fontSize(18),
                        fontWeight: FontWeight.w900,
                        color: driverPureNetProfitPkr >= 0
                            ? AppTheme.emeraldGreen
                            : const Color(0xFFEF4444),
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Earning Rate',
                    style: TextStyle(
                      fontSize: layout.fontSize(11),
                      color: c.textMuted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'PKR ${pkrPerMin.toStringAsFixed(1)}/min',
                    style: TextStyle(
                      fontSize: layout.fontSize(14),
                      fontWeight: FontWeight.w800,
                      color: AppTheme.accentCyan,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _infoCard(
          isDark: isDark,
          c: c,
          children: [
            _metricRow(
              layout: layout,
              c: c,
              label: 'Total Route + Detour Distance',
              value:
                  '${ride.distanceKm.toStringAsFixed(1)} + ${detourKm.toStringAsFixed(1)} km',
            ),
            const SizedBox(height: 8),
            _metricRow(
              layout: layout,
              c: c,
              label:
                  'Fuel (${fuelLiters.toStringAsFixed(2)} L @ PKR ${fuelPricePerL.toStringAsFixed(0)}/L)',
              value: '-${CurrencyFormatter.format(totalFuelCost)}',
              valueColor: const Color(0xFFF59E0B),
            ),
            const SizedBox(height: 8),
            _metricRow(
              layout: layout,
              c: c,
              label: 'Maintenance & Traffic Wear',
              value: '-${CurrencyFormatter.format(totalWearCost)}',
              valueColor: const Color(0xFFF59E0B),
            ),
            const SizedBox(height: 8),
            _metricRow(
              layout: layout,
              c: c,
              label: platformFeeRate <= 0
                  ? 'Platform Fee (0% Waiver)'
                  : 'Platform Fee (${(platformFeeRate * 100).round()}%)',
              value: '-${CurrencyFormatter.format(effectivePlatformFee)}',
            ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          'Per-Passenger Live Fares (${legs.length})',
          style: TextStyle(
            fontSize: layout.fontSize(13),
            fontWeight: FontWeight.w800,
            color: c.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        ...List.generate(legs.length, (i) {
          final leg = legs[i];
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _infoCard(
              isDark: isDark,
              c: c,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Passenger ${i + 1} (${leg.bookedSeats} seat${leg.bookedSeats > 1 ? 's' : ''})',
                        style: TextStyle(
                          fontSize: layout.fontSize(12.5),
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      CurrencyFormatter.format(leg.currentFare),
                      style: TextStyle(
                        fontSize: layout.fontSize(13),
                        fontWeight: FontWeight.w800,
                        color: AppTheme.emeraldGreen,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Solo ${leg.soloDistanceKm.toStringAsFixed(1)} km • Shared ${leg.sharedDistanceKm.toStringAsFixed(1)} km • ${_trafficLabel(leg.congestionRatio)}',
                  style: TextStyle(
                    fontSize: layout.fontSize(11),
                    color: c.textMuted,
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _infoCard({
    required bool isDark,
    required AppColors c,
    required List<Widget> children,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF161F30) : const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: c.textMuted.withValues(alpha: 0.18),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _metricRow({
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required String label,
    required String value,
    Color? valueColor,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: layout.fontSize(12),
              color: c.textMuted,
            ),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: layout.fontSize(12.5),
            fontWeight: FontWeight.w700,
            color: valueColor ?? c.textPrimary,
          ),
        ),
      ],
    );
  }
}
