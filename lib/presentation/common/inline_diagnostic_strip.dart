import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/services/app_diagnostic_log_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/error_log_redactor.dart';
import 'app_log_sheet.dart';

/// Compact, theme-reactive inline warning/error/info strip mounted directly
/// inside affected cards (`PhoneAuthScreen`, `RiderBiddingTab`, `DriverHomeScreen`,
/// `DriverDashboardScreen`, `RideHistoryScreen`, `DriverVerificationScreen`).
class InlineDiagnosticStrip extends StatelessWidget {
  final AppLogLevel level;
  final String message;
  final String? code;
  final int? httpStatus;
  final VoidCallback? onRetry;
  final VoidCallback? onDismiss;
  final bool showLogsAction;
  final String? uid;
  final bool isAdmin;

  const InlineDiagnosticStrip({
    super.key,
    required this.level,
    required this.message,
    this.code,
    this.httpStatus,
    this.onRetry,
    this.onDismiss,
    this.showLogsAction = true,
    this.uid,
    this.isAdmin = false,
  });

  @override
  Widget build(BuildContext context) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return const SizedBox.shrink();
    if (!AppDiagnosticLogService.instance.isEnabledFor(uid: uid, isAdmin: isAdmin)) {
      return const SizedBox.shrink();
    }

    final c = AppColors.of(context);
    final accent = switch (level) {
      AppLogLevel.error => AppTheme.sunsetCoral,
      AppLogLevel.warning => AppTheme.amberWarning,
      AppLogLevel.info => AppTheme.accentCyan,
    };
    final icon = switch (level) {
      AppLogLevel.error => Icons.error_outline_rounded,
      AppLogLevel.warning => Icons.warning_amber_rounded,
      AppLogLevel.info => Icons.info_outline_rounded,
    };

    final cleanMessage = redactSensitiveLogText(trimmed);
    final codePrefix = (code != null && code!.isNotEmpty)
        ? '${redactSensitiveLogText(code!)}${httpStatus != null ? " (HTTP $httpStatus)" : ""}: '
        : '';
    final fullText = '$codePrefix$cleanMessage';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 16, color: accent),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: SelectableText(
                  fullText,
                  maxLines: 3,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
          if (onRetry != null || onDismiss != null || showLogsAction) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (onRetry != null)
                  _StripChip(
                    label: 'Retry',
                    icon: Icons.refresh_rounded,
                    color: accent,
                    onTap: onRetry!,
                  ),
                _StripChip(
                  label: 'Copy',
                  icon: Icons.copy_rounded,
                  color: c.textMuted,
                  onTap: () => Clipboard.setData(ClipboardData(text: fullText)),
                ),
                if (showLogsAction)
                  _StripChip(
                    label: 'Logs',
                    icon: Icons.terminal_rounded,
                    color: AppTheme.accentCyan,
                    onTap: () => AppLogSheet.show(context),
                  ),
                if (onDismiss != null)
                  _StripChip(
                    label: 'Dismiss',
                    icon: Icons.close_rounded,
                    color: c.textMuted,
                    onTap: onDismiss!,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _StripChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _StripChip({
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
