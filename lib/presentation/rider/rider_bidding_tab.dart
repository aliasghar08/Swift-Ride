import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/services/app_diagnostic_log_service.dart';
import '../../core/theme/app_theme.dart';
import '../common/in_scaffold_error_log_banner.dart';
import '../common/inline_diagnostic_strip.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/currency_formatter.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/ride_offer_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../../providers/auth_provider.dart';
import '../../providers/ride_provider.dart';
import '../../providers/safety_provider.dart';
import '../common/staggered_animation.dart';

/// Dedicated full-screen "Live Bids" tab shown automatically while a Passenger's
/// ride is in `RideStatus.requested`.
class RiderBiddingTab extends StatelessWidget {
  const RiderBiddingTab({super.key});

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rideProv = CustomChangeNotifierProvider.of<RideProvider>(context);
    final authProv = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final safetyProv = CustomChangeNotifierProvider.maybeOf<SafetyProvider>(context);

    final ride = rideProv.currentRide;
    if (ride == null) {
      return Scaffold(
        backgroundColor: c.canvas,
        body: const Center(child: Text('No active ride request.')),
      );
    }

    final offers = rideProv.currentRideOffers
        .where(
          (o) => o.driverId.isEmpty || o.driverId != authProv.currentUser.id,
        )
        .toList()
      ..sort((a, b) => a.counterFare.compareTo(b.counterFare));

    return Scaffold(
      backgroundColor: c.canvas,
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: InScaffoldErrorLogBanner.global(),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                children: [
                  _buildHeaderAndPropagationCard(
                    context,
                    c,
                    isDark,
                    ride,
                    rideProv,
                    authProv,
                    safetyProv,
                    offers,
                  ),
                  const SizedBox(height: 12),
                  _buildOfferAndAutoAcceptPanel(context, c, isDark, ride, rideProv),
                  const SizedBox(height: 14),
                  Text(
                    offers.isEmpty
                        ? 'Incoming Captain Offers'
                        : 'Live Captain Offers (${offers.length})',
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (offers.isEmpty)
                    _buildWaitingCard(c, isDark, ride, rideProv)
                  else
                    for (int i = 0; i < offers.length; i++) ...[
                      StaggeredCardReveal(
                        index: i,
                        replayKey: ValueKey(offers[i].id),
                        child: TactilePressScale(
                          child: _buildOfferCard(
                            context,
                            c,
                            isDark,
                            ride,
                            offers[i],
                            rideProv,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                ],
              ),
            ),
            _buildBottomActionDock(
              context,
              c,
              isDark,
              ride,
              rideProv,
              authProv,
              safetyProv,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeaderAndPropagationCard(
    BuildContext context,
    AppColors c,
    bool isDark,
    RideModel ride,
    RideProvider rideProv,
    AuthProvider authProv,
    SafetyProvider? safetyProv,
    List<RideOffer> offers,
  ) {
    final vTitle = VehicleTypeX.fromString(ride.vehicleType).title;
    final notifiedCount = ride.notifiedDriverCount ?? 0;
    final notifiedLabel = (ride.lastPropagatedAt == null && notifiedCount == 0)
        ? '…'
        : '$notifiedCount';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.local_offer_rounded, color: AppTheme.accentCyan, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Live Bids',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Emergency SOS',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.sos_rounded, color: AppTheme.sunsetCoral, size: 20),
                onPressed: () {
                  safetyProv?.triggerSos(
                    rideId: ride.id,
                    userId: authProv.currentUser.id,
                    latitude: ride.pickup.latitude,
                    longitude: ride.pickup.longitude,
                  );
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      behavior: SnackBarBehavior.floating,
                      content: Text('Emergency SOS alert dispatched.'),
                      backgroundColor: AppTheme.sunsetCoral,
                    ),
                  );
                },
              ),
              const SizedBox(width: 4),
              InkWell(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: ride.pin));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      behavior: SnackBarBehavior.floating,
                      content: Text('Boarding PIN ${ride.pin} copied'),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppTheme.accentCyan.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppTheme.accentCyan.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'PIN ${ride.pin}',
                        style: const TextStyle(
                          color: AppTheme.accentCyan,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.copy_rounded, size: 12, color: AppTheme.accentCyan),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (offers.isEmpty) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: const LinearProgressIndicator(
                minHeight: 3,
                color: AppTheme.accentCyan,
                backgroundColor: Color(0x2238BDF8),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  rideProv.propagationMessage,
                  style: TextStyle(
                    color: offers.isNotEmpty ? AppTheme.emeraldGreen : c.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (ride.expiresAt != null) ...[
                const SizedBox(width: 8),
                _RideCountdownPill(expiresAt: ride.expiresAt!),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _buildTelemetryTile(
                  c,
                  label: 'Notified',
                  value: notifiedLabel,
                  icon: Icons.sensors_rounded,
                  accent: AppTheme.accentCyan,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildTelemetryTile(
                  c,
                  label: 'Viewed',
                  value: '${ride.viewedDriverCount}',
                  icon: Icons.visibility_rounded,
                  accent: ride.viewedDriverCount > 0
                      ? AppTheme.emeraldGreen
                      : AppTheme.accentCyan,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildTelemetryTile(
                  c,
                  label: 'Offers',
                  value: '${offers.length}',
                  icon: Icons.local_offer_rounded,
                  accent: offers.isNotEmpty ? AppTheme.emeraldGreen : c.textMuted,
                  highlight: offers.isNotEmpty,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildViewedCounterPill(c, ride),
          if (rideProv.lastError != null && rideProv.lastError!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            InlineDiagnosticStrip(
              level: AppLogLevel.error,
              message: rideProv.lastError!,
              code: 'ride-error',
            ),
          ],
          if (offers.isEmpty) ...[
            const SizedBox(height: 8),
            const ClipRRect(
              borderRadius: BorderRadius.all(Radius.circular(4)),
              child: LinearProgressIndicator(
                minHeight: 3,
                color: AppTheme.accentCyan,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(Icons.my_location_rounded, size: 14, color: AppTheme.emeraldGreen),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  ride.pickup.address,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textPrimary, fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Icon(Icons.location_on_rounded, size: 14, color: AppTheme.sunsetCoral),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  ride.dropoff.address,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textPrimary, fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppTheme.primaryBlue.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  vTitle,
                  style: const TextStyle(
                    color: AppTheme.primaryBlue,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildViewedCounterPill(AppColors c, RideModel ride) {
    final viewed = ride.viewedDriverCount;
    final notified = ride.notifiedDriverCount ?? 0;
    final String label;
    if (viewed <= 0) {
      label = 'Waiting for captains to view request...';
    } else {
      final base =
          '$viewed ${viewed == 1 ? 'captain' : 'captains'} viewed your request';
      label = notified > 0 ? 'Notified $notified nearby • $base' : base;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: (viewed > 0 ? AppTheme.emeraldGreen : AppTheme.accentCyan)
            .withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: (viewed > 0 ? AppTheme.emeraldGreen : AppTheme.accentCyan)
              .withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.visibility_rounded,
            size: 15,
            color: viewed > 0 ? AppTheme.emeraldGreen : AppTheme.accentCyan,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Text(
                label,
                key: ValueKey<String>(label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: c.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOfferAndAutoAcceptPanel(
    BuildContext context,
    AppColors c,
    bool isDark,
    RideModel ride,
    RideProvider rideProv,
  ) {
    final formattedFare = CurrencyFormatter.format(ride.offeredFare);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Your Offered Fare',
                      style: TextStyle(color: c.textMuted, fontSize: 11.5, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formattedFare,
                      style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton(
                onPressed: () => rideProv.boostActiveRideFare(20),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.accentCyan,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: const Size(0, 36),
                ),
                child: const Text('+Rs 20', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () => rideProv.boostActiveRideFare(50),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.emeraldGreen,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: const Size(0, 36),
                ),
                child: const Text('+Rs 50', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          const Divider(height: 18),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Auto-accept ≤ $formattedFare',
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Switch.adaptive(
                value: ride.isAutoNegotiateEnabled,
                activeTrackColor: AppTheme.emeraldGreen,
                onChanged: (val) => rideProv.setAutoNegotiateEnabled(val),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTelemetryTile(
    AppColors c, {
    required String label,
    required String value,
    required IconData icon,
    required Color accent,
    bool highlight = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: highlight
            ? AppTheme.emeraldGreen.withValues(alpha: 0.14)
            : c.surfaceRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlight
              ? AppTheme.emeraldGreen.withValues(alpha: 0.45)
              : c.border,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: accent),
              const SizedBox(width: 4),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: Text(
                  value,
                  key: ValueKey<String>('${label}_$value'),
                  style: TextStyle(
                    color: highlight ? AppTheme.emeraldGreen : c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: c.textMuted,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWaitingCard(
    AppColors c,
    bool isDark,
    RideModel ride,
    RideProvider rideProv,
  ) {
    final viewed = ride.viewedDriverCount;
    final waitingSubtitle = viewed > 0
        ? '$viewed ${viewed == 1 ? 'captain has' : 'captains have'} viewed your request. Offers will appear here immediately.'
        : 'No captain has viewed your request yet — try +Rs 20 to attract faster bids.';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      child: Column(
        children: [
          const Icon(Icons.radar_rounded, size: 36, color: AppTheme.accentCyan),
          const SizedBox(height: 10),
          Text(
            'Waiting for nearby captains to respond...',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            waitingSubtitle,
            textAlign: TextAlign.center,
            style: TextStyle(color: c.textMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildOfferCard(
    BuildContext context,
    AppColors c,
    bool isDark,
    RideModel ride,
    RideOffer offer,
    RideProvider rideProv,
  ) {
    final savings = ride.fare - offer.counterFare;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppTheme.accentCyan.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.16),
                child: const Icon(Icons.person_rounded, color: AppTheme.primaryBlue),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          offer.driverName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: (offer.isLicenseVerified
                                    ? AppTheme.emeraldGreen
                                    : AppTheme.accentCyan)
                                .withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            offer.isLicenseVerified ? 'Verified Captain' : 'CNIC Verified',
                            style: TextStyle(
                              color: offer.isLicenseVerified
                                  ? AppTheme.emeraldGreen
                                  : AppTheme.accentCyan,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '★ ${offer.driverRating.toStringAsFixed(1)} • ${offer.vehicleSummary} • ${offer.etaMinutes} min',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.textMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    CurrencyFormatter.format(offer.counterFare),
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (savings > 0)
                    Container(
                      margin: const EdgeInsets.only(top: 2),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Saves ${CurrencyFormatter.format(savings)}',
                        style: const TextStyle(
                          color: AppTheme.emeraldGreen,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    )
                  else if (savings < 0)
                    Container(
                      margin: const EdgeInsets.only(top: 2),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppTheme.amberWarning.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '+${CurrencyFormatter.format(savings.abs())}',
                        style: const TextStyle(
                          color: AppTheme.amberWarning,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: SizedBox(
                  height: 50,
                  child: ElevatedButton(
                    onPressed: rideProv.isAcceptingOffer
                        ? null
                        : () => rideProv.acceptCounterOffer(ride.id, offer),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.emeraldGreen,
                      foregroundColor: Colors.white,
                    ),
                    child: rideProv.isAcceptingOffer
                        ? const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(width: 8),
                              Text('Confirming…', style: TextStyle(fontWeight: FontWeight.w800)),
                            ],
                          )
                        : Text(
                            'Accept PKR ${offer.counterFare.round()}',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 50,
                  child: OutlinedButton(
                    onPressed: rideProv.isAcceptingOffer
                        ? null
                        : () => rideProv.declineCounterOffer(offer.id),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.sunsetCoral,
                      side: BorderSide(
                        color: AppTheme.sunsetCoral.withValues(alpha: 0.45),
                      ),
                    ),
                    child: const Text('Decline', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBottomActionDock(
    BuildContext context,
    AppColors c,
    bool isDark,
    RideModel ride,
    RideProvider rideProv,
    AuthProvider authProv,
    SafetyProvider? safetyProv,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0F172A) : Colors.white,
        border: Border(
          top: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.1)
                : Colors.black.withValues(alpha: 0.08),
          ),
        ),
      ),
      child: SizedBox(
        width: double.infinity,
        height: 48,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: AppTheme.sunsetCoral,
            side: BorderSide(
              color: AppTheme.sunsetCoral.withValues(alpha: 0.45),
            ),
          ),
          icon: const Icon(Icons.close_rounded, size: 18),
          label: const Text(
            'Cancel Ride',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          onPressed: () => rideProv.cancelRide('Passenger cancelled from Live Bids'),
        ),
      ),
    );
  }
}

class _RideCountdownPill extends StatelessWidget {
  final DateTime expiresAt;
  const _RideCountdownPill({required this.expiresAt});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
      builder: (context, _) {
        final remaining = expiresAt.difference(DateTime.now());
        final secs = remaining.inSeconds.clamp(0, 600);
        final mins = secs ~/ 60;
        final remSecs = (secs % 60).toString().padLeft(2, '0');
        final isLow = secs <= 30;
        final color = isLow ? AppTheme.sunsetCoral : AppTheme.accentCyan;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.4)),
          ),
          child: Text(
            '$mins:$remSecs left',
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        );
      },
    );
  }
}

