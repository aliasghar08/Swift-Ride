import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../services/location_models.dart';

/// Contextual bottom sheet for aggressive budget Android OEMs (Infinix, Tecno,
/// itel, Xiaomi/Redmi, Oppo/Realme, Vivo/iQOO) where OS battery managers
/// (e.g. Transsion PhoneMaster, XOS Battery Lab, MIUI Security) throttle GPS.
class OemLocationFixSheet extends StatelessWidget {
  final OemLocationDiagnostics diagnostics;
  final Future<void> Function()? onIgnoredBattery;
  final Future<void> Function()? onOpenedAutoStart;
  final Future<void> Function()? onEnabledAccuracy;
  final VoidCallback? onDismiss;

  const OemLocationFixSheet({
    super.key,
    required this.diagnostics,
    this.onIgnoredBattery,
    this.onOpenedAutoStart,
    this.onEnabledAccuracy,
    this.onDismiss,
  });

  static Future<void> show(
    BuildContext context, {
    required OemLocationDiagnostics diagnostics,
    Future<void> Function()? onIgnoredBattery,
    Future<void> Function()? onOpenedAutoStart,
    Future<void> Function()? onEnabledAccuracy,
    VoidCallback? onDismiss,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => OemLocationFixSheet(
        diagnostics: diagnostics,
        onIgnoredBattery: onIgnoredBattery,
        onOpenedAutoStart: onOpenedAutoStart,
        onEnabledAccuracy: onEnabledAccuracy,
        onDismiss: onDismiss,
      ),
    );
  }

  String get _brandTitle {
    final m = diagnostics.manufacturer.toLowerCase();
    if (m.contains('infinix')) return 'Infinix';
    if (m.contains('tecno')) return 'Tecno';
    if (m.contains('itel')) return 'itel';
    if (m.contains('xiaomi') || m.contains('redmi') || m.contains('poco')) return 'Xiaomi / Redmi';
    if (m.contains('realme') || m.contains('oppo')) return 'Realme / Oppo';
    if (m.contains('vivo') || m.contains('iqoo')) return 'Vivo';
    if (m.contains('samsung')) return 'Samsung';
    return 'your device';
  }

  String get _explanation {
    final m = diagnostics.manufacturer.toLowerCase();
    if (m.contains('infinix') || m.contains('tecno') || m.contains('itel')) {
      return 'XOS Battery Lab & PhoneMaster automatically freeze background GPS and throttle live location callbacks to save battery.';
    }
    if (m.contains('xiaomi') || m.contains('redmi') || m.contains('poco')) {
      return 'MIUI / HyperOS battery saver and security restrict continuous GPS polling when the app is in the background.';
    }
    if (m.contains('realme') || m.contains('oppo')) {
      return 'ColorOS power management aggressively throttles background GPS updates during rides.';
    }
    if (m.contains('vivo') || m.contains('iqoo')) {
      return 'FuntouchOS iManager puts background location services to sleep unless exempt.';
    }
    if (m.contains('samsung')) {
      return 'Samsung OneUI Device Care puts background GPS to sleep unless Swift Ride is set to Unrestricted battery.';
    }
    return 'Your device power optimizer may pause GPS updates when Swift Ride is in the background.';
  }

  String get _autoStartLabel {
    final m = diagnostics.manufacturer.toLowerCase();
    if (m.contains('infinix') || m.contains('tecno') || m.contains('itel')) {
      return 'Open PhoneMaster Auto-Start';
    }
    if (m.contains('xiaomi') || m.contains('redmi') || m.contains('poco')) {
      return 'Open Security Auto-Start';
    }
    if (m.contains('realme') || m.contains('oppo')) {
      return 'Open Startup App Manager';
    }
    if (m.contains('vivo') || m.contains('iqoo')) {
      return 'Open iManager Whitelist';
    }
    if (m.contains('samsung')) {
      return 'Open Device Care Battery';
    }
    return 'Open App Battery Settings';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('oem_fix_sheet'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      decoration: const BoxDecoration(
        color: Color(0xFF1E293B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.accentCyan.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.gps_fixed_rounded,
                    color: AppTheme.accentCyan,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Optimize GPS for $_brandTitle',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Prevent GPS freezes & tracking stalls',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              _explanation,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 18),
            // Action 1: Unrestricted Battery
            ElevatedButton.icon(
              key: const Key('oem_fix_battery_button'),
              onPressed: () async {
                Navigator.of(context).pop();
                if (onIgnoredBattery != null) {
                  await onIgnoredBattery!();
                }
              },
              icon: const Icon(Icons.battery_charging_full_rounded, color: Colors.white),
              label: const Text(
                'Allow Unrestricted Battery (1-Tap)',
                style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.accentCyan,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 10),
            // Action 2: OEM Auto-Start Settings
            OutlinedButton.icon(
              key: const Key('oem_fix_autostart_button'),
              onPressed: () async {
                Navigator.of(context).pop();
                if (onOpenedAutoStart != null) {
                  await onOpenedAutoStart!();
                }
              },
              icon: const Icon(Icons.rocket_launch_rounded, color: AppTheme.accentCyan),
              label: Text(
                _autoStartLabel,
                style: const TextStyle(color: Colors.white),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.white24),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 10),
            // Action 3: Google Location Accuracy
            OutlinedButton.icon(
              key: const Key('oem_fix_accuracy_button'),
              onPressed: () async {
                Navigator.of(context).pop();
                if (onEnabledAccuracy != null) {
                  await onEnabledAccuracy!();
                }
              },
              icon: const Icon(Icons.my_location_rounded, color: Colors.white70),
              label: Text(
                (diagnostics.hasCoarseOnlyLocation ||
                        diagnostics.iosReducedAccuracy)
                    ? 'Enable Precise Location'
                    : 'Turn On High-Accuracy GPS',
                style: const TextStyle(color: Colors.white70),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: Colors.white12),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextButton(
              key: const Key('oem_fix_later_button'),
              onPressed: () {
                Navigator.of(context).pop();
                onDismiss?.call();
              },
              child: const Text(
                "I'll do this later",
                style: TextStyle(color: Colors.white38, fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
