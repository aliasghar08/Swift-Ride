import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/location_provider.dart';
import '../../services/location_models.dart';
import 'prominent_disclosure_dialog.dart';

/// Cause-specific bottom sheet / card shown whenever location acquisition fails
/// or is restricted (e.g. Location Services off, permission denied/blocked,
/// approximate-only mode, or slow/broken GPS hardware on older devices).
///
/// Always explains *why* location failed and gives a 1-tap remediation action
/// alongside a seamless "Enter Location Manually" fallback.
class LocationFallbackPrompt extends StatelessWidget {
  final LocationIssue issue;
  final Future<void> Function()? onTurnOnLocation;
  final Future<void> Function()? onAllowLocation;
  final Future<void> Function()? onOpenAppSettings;
  final Future<void> Function()? onEnablePreciseLocation;
  final Future<void> Function()? onRetryGps;
  final VoidCallback? onEnterManually;
  final VoidCallback? onDismiss;
  final bool showManualFallback;

  const LocationFallbackPrompt({
    super.key,
    required this.issue,
    this.onTurnOnLocation,
    this.onAllowLocation,
    this.onOpenAppSettings,
    this.onEnablePreciseLocation,
    this.onRetryGps,
    this.onEnterManually,
    this.onDismiss,
    this.showManualFallback = true,
  });

  static Future<void> show(
    BuildContext context, {
    required LocationProvider locationProvider,
    VoidCallback? onEnterManually,
    VoidCallback? onDismiss,
    bool showManualFallback = true,
  }) {
    final issue = locationProvider.currentIssue;
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => LocationFallbackPrompt(
        issue: issue,
        showManualFallback: showManualFallback,
        onTurnOnLocation: () async {
          final ok = await locationProvider.promptLocationAccuracy();
          if (!ok) {
            await locationProvider.openLocationSettings();
          }
          await locationProvider.evaluateLocationState();
          if (sheetCtx.mounted &&
              locationProvider.issueType == LocationIssueType.none) {
            Navigator.of(sheetCtx).pop();
          }
        },
        onAllowLocation: () async {
          final granted = await ProminentDisclosureDialog.show(
            sheetCtx,
            icon: Icons.location_on_rounded,
            title: 'Allow Location Access',
            message:
                'Swift Ride uses your location to detect your pickup point, match nearby drivers, and show live arrival updates.',
            bullets: const [
              'Automatically pins your pickup spot on the map',
              'Matches you with the closest available captains',
              'Only shared during active trips',
            ],
            onContinue: () => locationProvider.requestPermission(),
          );
          if (granted) {
            await locationProvider.evaluateLocationState();
            if (sheetCtx.mounted &&
                locationProvider.issueType == LocationIssueType.none) {
              Navigator.of(sheetCtx).pop();
            }
          } else {
            await locationProvider.evaluateLocationState(fetchIfReady: false);
          }
        },
        onOpenAppSettings: () async {
          await locationProvider.openAppSettings();
        },
        onEnablePreciseLocation: () async {
          final granted = await locationProvider.requestPermission();
          if (!granted) {
            await locationProvider.openAppSettings();
          }
          await locationProvider.evaluateLocationState();
          if (sheetCtx.mounted &&
              locationProvider.issueType == LocationIssueType.none) {
            Navigator.of(sheetCtx).pop();
          }
        },
        onRetryGps: () async {
          await locationProvider.retryLocationResolution();
          if (sheetCtx.mounted &&
              locationProvider.issueType == LocationIssueType.none) {
            Navigator.of(sheetCtx).pop();
          }
        },
        onEnterManually: () {
          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
          onEnterManually?.call();
        },
        onDismiss: () {
          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
          onDismiss?.call();
        },
      ),
    );
  }

  IconData get _icon {
    return switch (issue.type) {
      LocationIssueType.serviceDisabled => Icons.location_off_rounded,
      LocationIssueType.permissionDenied => Icons.location_searching_rounded,
      LocationIssueType.permissionPermanentlyDenied => Icons.lock_outline_rounded,
      LocationIssueType.approximateOnly => Icons.gps_not_fixed_rounded,
      LocationIssueType.hardwareOrTimeout => Icons.satellite_alt_rounded,
      LocationIssueType.none => Icons.location_on_rounded,
    };
  }

  Color get _accentColor {
    return switch (issue.type) {
      LocationIssueType.serviceDisabled => const Color(0xFFF59E0B),
      LocationIssueType.permissionDenied => AppTheme.primaryBlue,
      LocationIssueType.permissionPermanentlyDenied => const Color(0xFFEF4444),
      LocationIssueType.approximateOnly => const Color(0xFFF59E0B),
      LocationIssueType.hardwareOrTimeout => const Color(0xFFEF4444),
      LocationIssueType.none => AppTheme.primaryBlue,
    };
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF151922) : Colors.white;
    final textColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subTextColor = isDark ? Colors.white70 : const Color(0xFF475569);
    final accent = _accentColor;

    return Container(
      key: const Key('location_fallback_prompt'),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 20,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 12,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: subTextColor.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(_icon, color: accent, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  issue.title.isNotEmpty ? issue.title : 'Location Issue',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: textColor,
                  ),
                ),
              ),
              IconButton(
                icon: Icon(Icons.close_rounded, color: subTextColor),
                tooltip: 'Dismiss',
                onPressed: onDismiss ?? () => Navigator.of(context).maybePop(),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            issue.message,
            style: TextStyle(
              fontSize: 14,
              height: 1.45,
              color: subTextColor,
            ),
          ),
          const SizedBox(height: 20),
          ..._buildActions(context, textColor),
        ],
      ),
    );
  }

  List<Widget> _buildActions(BuildContext context, Color textColor) {
    final actions = <Widget>[];

    switch (issue.type) {
      case LocationIssueType.serviceDisabled:
        actions.add(
          _PrimaryActionButton(
            key: const Key('location_fallback_primary_btn'),
            icon: Icons.location_on_rounded,
            label: 'Turn On Location',
            onPressed: onTurnOnLocation,
          ),
        );
        if (showManualFallback) {
          actions.add(const SizedBox(height: 10));
          actions.add(
            _SecondaryActionButton(
              key: const Key('location_fallback_manual_btn'),
              icon: Icons.edit_location_alt_rounded,
              label: 'Enter Location Manually',
              textColor: textColor,
              onPressed: onEnterManually,
            ),
          );
        }
        break;

      case LocationIssueType.permissionDenied:
        actions.add(
          _PrimaryActionButton(
            key: const Key('location_fallback_primary_btn'),
            icon: Icons.my_location_rounded,
            label: 'Allow Location',
            onPressed: onAllowLocation,
          ),
        );
        if (showManualFallback) {
          actions.add(const SizedBox(height: 10));
          actions.add(
            _SecondaryActionButton(
              key: const Key('location_fallback_manual_btn'),
              icon: Icons.edit_location_alt_rounded,
              label: 'Enter Location Manually',
              textColor: textColor,
              onPressed: onEnterManually,
            ),
          );
        }
        break;

      case LocationIssueType.permissionPermanentlyDenied:
        actions.add(
          _PrimaryActionButton(
            key: const Key('location_fallback_primary_btn'),
            icon: Icons.settings_rounded,
            label: 'Open App Settings',
            onPressed: onOpenAppSettings,
          ),
        );
        if (showManualFallback) {
          actions.add(const SizedBox(height: 10));
          actions.add(
            _SecondaryActionButton(
              key: const Key('location_fallback_manual_btn'),
              icon: Icons.edit_location_alt_rounded,
              label: 'Enter Location Manually',
              textColor: textColor,
              onPressed: onEnterManually,
            ),
          );
        }
        break;

      case LocationIssueType.approximateOnly:
        actions.add(
          _PrimaryActionButton(
            key: const Key('location_fallback_primary_btn'),
            icon: Icons.gps_fixed_rounded,
            label: 'Enable Precise Location',
            onPressed: onEnablePreciseLocation,
          ),
        );
        if (showManualFallback) {
          actions.add(const SizedBox(height: 10));
          actions.add(
            _SecondaryActionButton(
              key: const Key('location_fallback_manual_btn'),
              icon: Icons.edit_location_alt_rounded,
              label: 'Enter Location Manually',
              textColor: textColor,
              onPressed: onEnterManually,
            ),
          );
        }
        break;

      case LocationIssueType.hardwareOrTimeout:
        if (showManualFallback) {
          actions.add(
            _PrimaryActionButton(
              key: const Key('location_fallback_manual_btn'),
              icon: Icons.edit_location_alt_rounded,
              label: 'Enter Location Manually',
              onPressed: onEnterManually,
            ),
          );
          actions.add(const SizedBox(height: 10));
          actions.add(
            _SecondaryActionButton(
              key: const Key('location_fallback_retry_btn'),
              icon: Icons.refresh_rounded,
              label: 'Try GPS Again',
              textColor: textColor,
              onPressed: onRetryGps,
            ),
          );
        } else {
          actions.add(
            _PrimaryActionButton(
              key: const Key('location_fallback_retry_btn'),
              icon: Icons.refresh_rounded,
              label: 'Try GPS Again',
              onPressed: onRetryGps,
            ),
          );
        }
        break;

      case LocationIssueType.none:
        break;
    }

    return actions;
  }
}

class _PrimaryActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  const _PrimaryActionButton({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(
          label,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.primaryBlue,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          elevation: 0,
        ),
      ),
    );
  }
}

class _SecondaryActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color textColor;
  final VoidCallback? onPressed;

  const _SecondaryActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.textColor,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18, color: textColor),
        label: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            color: textColor,
          ),
        ),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 13),
          side: BorderSide(color: textColor.withValues(alpha: 0.25)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
    );
  }
}
