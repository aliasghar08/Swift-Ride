import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_theme.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../domain/models/ride_model.dart';

/// Peer-to-peer Raast QR / JazzCash / EasyPaisa settlement sheet shown at
/// drop-off when `paymentMethod != 'cash'`.
class DigitalSettlementSheet extends StatelessWidget {
  final RideModel ride;
  final DriverProfile? driverProfile;
  final bool isDriver;
  final VoidCallback? onPassengerSent;
  final VoidCallback? onDriverConfirmed;
  final VoidCallback? onSwitchToCash;

  const DigitalSettlementSheet({
    super.key,
    required this.ride,
    this.driverProfile,
    required this.isDriver,
    this.onPassengerSent,
    this.onDriverConfirmed,
    this.onSwitchToCash,
  });

  static Future<void> show(
    BuildContext context, {
    required RideModel ride,
    DriverProfile? driverProfile,
    required bool isDriver,
    VoidCallback? onPassengerSent,
    VoidCallback? onDriverConfirmed,
    VoidCallback? onSwitchToCash,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DigitalSettlementSheet(
        ride: ride,
        driverProfile: driverProfile,
        isDriver: isDriver,
        onPassengerSent: onPassengerSent,
        onDriverConfirmed: onDriverConfirmed,
        onSwitchToCash: onSwitchToCash,
      ),
    );
  }

  ({String label, String handle}) _resolveHandle() {
    final method = (ride.paymentMethod ?? 'raast_qr').toLowerCase();
    if (method == 'jazzcash' &&
        (driverProfile?.jazzCashNumber?.isNotEmpty ?? false)) {
      return (label: 'JazzCash', handle: driverProfile!.jazzCashNumber!);
    }
    if (method == 'easypaisa' &&
        (driverProfile?.easyPaisaNumber?.isNotEmpty ?? false)) {
      return (label: 'EasyPaisa', handle: driverProfile!.easyPaisaNumber!);
    }
    if (driverProfile?.raastId?.isNotEmpty ?? false) {
      return (label: 'Raast ID', handle: driverProfile!.raastId!);
    }
    if (driverProfile?.jazzCashNumber?.isNotEmpty ?? false) {
      return (label: 'JazzCash', handle: driverProfile!.jazzCashNumber!);
    }
    if (driverProfile?.easyPaisaNumber?.isNotEmpty ?? false) {
      return (label: 'EasyPaisa', handle: driverProfile!.easyPaisaNumber!);
    }
    return (label: 'Raast ID', handle: 'Not configured by Captain');
  }

  @override
  Widget build(BuildContext context) {
    final fare = (ride.acceptedFare ?? ride.offeredFare).round();
    final info = _resolveHandle();
    final title = driverProfile?.walletAccountTitle?.isNotEmpty == true
        ? driverProfile!.walletAccountTitle!
        : 'Captain Account';
    final qrPayload = 'RAAST|${info.handle}|PKR|$fare|${ride.id}';

    return SafeArea(
      child: Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Digital Settlement • ${info.label}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  'PKR $fare',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: AppTheme.emeraldGreen,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Center(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: CustomPaint(
                  size: const Size(132, 132),
                  painter: _DeterministicQrPainter(qrPayload),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      info.handle,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: info.handle));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('${info.label} copied')),
                      );
                    },
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    label: const Text('Copy'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (!isDriver)
              ElevatedButton(
                onPressed: ride.digitalPaymentConfirmedByPassenger
                    ? null
                    : onPassengerSent,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryBlue,
                  foregroundColor: Colors.white,
                ),
                child: Text(
                  ride.digitalPaymentConfirmedByPassenger
                      ? 'Sent • Waiting for Captain Confirmation'
                      : 'I Have Sent PKR $fare',
                ),
              ),
            if (isDriver)
              ElevatedButton(
                onPressed: ride.digitalPaymentConfirmedByDriver
                    ? null
                    : onDriverConfirmed,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.emeraldGreen,
                  foregroundColor: Colors.white,
                ),
                child: Text(
                  ride.digitalPaymentConfirmedByDriver
                      ? 'Payment Confirmed'
                      : 'Confirm Payment Received',
                ),
              ),
            if (onSwitchToCash != null) ...[
              const SizedBox(height: 6),
              TextButton(
                onPressed: onSwitchToCash,
                child: const Text('Switch to Cash'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DeterministicQrPainter extends CustomPainter {
  final String payload;
  _DeterministicQrPainter(this.payload);

  @override
  void paint(Canvas canvas, Size size) {
    const grid = 21;
    final cell = size.width / grid;
    final paint = Paint()..color = Colors.black;

    void drawFinder(int ox, int oy) {
      for (var y = 0; y < 7; y++) {
        for (var x = 0; x < 7; x++) {
          final border = x == 0 || y == 0 || x == 6 || y == 6;
          final inner = x >= 2 && x <= 4 && y >= 2 && y <= 4;
          if (border || inner) {
            canvas.drawRect(
              Rect.fromLTWH((ox + x) * cell, (oy + y) * cell, cell, cell),
              paint,
            );
          }
        }
      }
    }

    drawFinder(0, 0);
    drawFinder(grid - 7, 0);
    drawFinder(0, grid - 7);

    var seed = payload.codeUnits.fold<int>(0x811c9dc5, (h, c) {
      h ^= c;
      return (h * 0x01000193) & 0x7fffffff;
    });

    for (var y = 0; y < grid; y++) {
      for (var x = 0; x < grid; x++) {
        final inFinder = (x < 8 && y < 8) ||
            (x >= grid - 8 && y < 8) ||
            (x < 8 && y >= grid - 8);
        if (inFinder) continue;
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        if ((seed >> 16) & 1 == 1) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell, cell),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DeterministicQrPainter oldDelegate) =>
      oldDelegate.payload != payload;
}
