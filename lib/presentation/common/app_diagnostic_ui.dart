import 'package:flutter/material.dart';

import '../../core/services/app_diagnostic_log_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/error_log_redactor.dart';
import 'app_log_sheet.dart';

/// Layout-safe, redacted feedback helper for release & Play Store builds.
///
/// Records every event to [AppDiagnosticLogService] and displays a concise
/// fixed SnackBar when safe (skipping when the keyboard is open or viewport
/// height < 640dp so Flutter never throws `Floating SnackBar presented off screen`).
class AppFeedback {
  AppFeedback._();

  static final Map<String, DateTime> _snackThrottle = <String, DateTime>{};
  static const Duration _throttleWindow = Duration(seconds: 4);

  static void showInfo(
    BuildContext context, {
    required DiagnosticTag tag,
    required String code,
    required String message,
    int? httpStatus,
    String? details,
    String? rideId,
    String? screen,
  }) {
    AppDiagnosticLogService.instance.logInfo(
      tag: tag,
      code: code,
      shortMessage: message,
      httpStatus: httpStatus,
      details: details,
      rideId: rideId,
      screen: screen,
    );
    _showSafeSnackBar(
      context,
      level: AppLogLevel.info,
      tag: tag,
      code: code,
      httpStatus: httpStatus,
      message: message,
      bgColor: AppTheme.primaryNavy,
    );
  }

  static void showWarning(
    BuildContext context, {
    required DiagnosticTag tag,
    required String code,
    required String message,
    int? httpStatus,
    String? details,
    String? rideId,
    String? screen,
  }) {
    AppDiagnosticLogService.instance.logWarning(
      tag: tag,
      code: code,
      shortMessage: message,
      httpStatus: httpStatus,
      details: details,
      rideId: rideId,
      screen: screen,
    );
    _showSafeSnackBar(
      context,
      level: AppLogLevel.warning,
      tag: tag,
      code: code,
      httpStatus: httpStatus,
      message: message,
      bgColor: const Color(0xFF92400E),
    );
  }

  static void showError(
    BuildContext context, {
    required DiagnosticTag tag,
    required String code,
    required String message,
    int? httpStatus,
    String? details,
    String? rideId,
    String? screen,
  }) {
    AppDiagnosticLogService.instance.logError(
      tag: tag,
      code: code,
      shortMessage: message,
      httpStatus: httpStatus,
      details: details,
      rideId: rideId,
      screen: screen,
    );
    _showSafeSnackBar(
      context,
      level: AppLogLevel.error,
      tag: tag,
      code: code,
      httpStatus: httpStatus,
      message: message,
      bgColor: const Color(0xFF991B1B),
    );
  }

  static void _showSafeSnackBar(
    BuildContext context, {
    required AppLogLevel level,
    required DiagnosticTag tag,
    required String code,
    required int? httpStatus,
    required String message,
    required Color bgColor,
  }) {
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final mq = MediaQuery.maybeOf(context);
    final keyboardOpen = (mq?.viewInsets.bottom ?? 0) > 0;
    final compactHeight = (mq?.size.height ?? 800) < 640;
    if (keyboardOpen || compactHeight) {
      // Rely on inline card strip + compact top log banner when keyboard is up
      // or screen is tight so SnackBars never overflow off-screen.
      return;
    }

    final cleanMsg = redactSensitiveLogText(message);
    final dedupeKey = '${tag.label}|$code|$cleanMsg';
    final now = DateTime.now();
    final last = _snackThrottle[dedupeKey];
    if (last != null && now.difference(last) < _throttleWindow) {
      return;
    }
    _snackThrottle[dedupeKey] = now;

    final prefix = switch (level) {
      AppLogLevel.error => 'ERR',
      AppLogLevel.warning => 'WARN',
      AppLogLevel.info => 'INFO',
    };
    final httpPart = httpStatus != null ? ' (HTTP $httpStatus)' : '';
    final summary = '$prefix [${tag.label}] $code$httpPart: $cleanMsg';

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.fixed,
        backgroundColor: bgColor,
        duration: const Duration(seconds: 4),
        content: Text(
          summary,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 12.5),
        ),
        action: SnackBarAction(
          label: 'Logs',
          textColor: AppTheme.accentCyan,
          onPressed: () {
            if (context.mounted) {
              AppLogSheet.show(context);
            }
          },
        ),
      ),
    );
  }
}
