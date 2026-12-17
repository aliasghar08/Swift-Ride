import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/config/app_config.dart';
import '../../core/services/app_diagnostic_log_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/error_log_redactor.dart';
import 'app_log_sheet.dart';

/// Compact, dark-obsidian in-Scaffold error log panel so captains/testers can
/// inspect and copy redacted accept/offer failures without disappearing SnackBars
/// or bottom-sheet button overlap.
class InScaffoldErrorLogBanner extends StatefulWidget {
  final List<RideErrorLogEntry> entries;
  final VoidCallback onClear;
  final VoidCallback? onOpenGarage;
  final bool showTechnicalDetails;
  final bool listenToGlobalDiagnostics;

  const InScaffoldErrorLogBanner({
    super.key,
    required this.entries,
    required this.onClear,
    this.onOpenGarage,
    this.showTechnicalDetails = kShowInAppErrorLogs,
    this.listenToGlobalDiagnostics = false,
  });

  const InScaffoldErrorLogBanner.global({
    super.key,
    this.onOpenGarage,
    this.showTechnicalDetails = kShowInAppErrorLogs,
  })  : entries = const <RideErrorLogEntry>[],
        onClear = _noopClear,
        listenToGlobalDiagnostics = true;

  static void _noopClear() {}

  static bool isVehicleMissingError(RideErrorLogEntry entry) {
    final text = '${entry.code} ${entry.message}'.toLowerCase();
    return text.contains('no_vehicle_configured') ||
        text.contains('my garage') ||
        text.contains('active vehicle');
  }

  @override
  State<InScaffoldErrorLogBanner> createState() => _InScaffoldErrorLogBannerState();
}

class _InScaffoldErrorLogBannerState extends State<InScaffoldErrorLogBanner> {
  bool _expanded = false;
  bool _copied = false;

  Future<void> _copyLogs() async {
    final text = widget.entries.map((e) => e.formatFull()).join('\n\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty && widget.listenToGlobalDiagnostics) {
      return ListenableBuilder(
        listenable: AppDiagnosticLogService.instance,
        builder: (context, _) => _buildGlobalBanner(context),
      );
    }
    if (widget.entries.isEmpty) {
      return const SizedBox.shrink();
    }

    final latest = widget.entries.first;
    final count = widget.entries.length;

    return Listener(
      behavior: HitTestBehavior.deferToChild,
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xF20F172A),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: const Color(0xFFEF4444).withValues(alpha: 0.75),
              width: 1.1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.error_outline_rounded,
                      color: Color(0xFFF87171),
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      widget.showTechnicalDetails
                          ? latest.headerLine
                          : latest.message,
                      maxLines: 3,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  if (widget.onOpenGarage != null &&
                      InScaffoldErrorLogBanner.isVehicleMissingError(latest))
                    _BannerActionChip(
                      icon: Icons.garage_rounded,
                      label: 'Open My Garage',
                      onTap: widget.onOpenGarage!,
                    ),
                  if (widget.showTechnicalDetails)
                    _BannerActionChip(
                      icon: _expanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      label: 'Logs ($count)',
                      onTap: () => setState(() => _expanded = !_expanded),
                    ),
                  _BannerActionChip(
                    icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
                    label: _copied ? 'Copied' : 'Copy',
                    onTap: _copyLogs,
                  ),
                  _BannerActionChip(
                    icon: Icons.close_rounded,
                    label: 'Dismiss',
                    onTap: widget.onClear,
                  ),
                ],
              ),
              if (_expanded && widget.showTechnicalDetails) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 220),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF020617),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.12),
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      widget.entries.map((e) => e.formatFull()).join('\n\n'),
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 11,
                        fontFamily: 'monospace',
                        height: 1.35,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGlobalBanner(BuildContext context) {
    final service = AppDiagnosticLogService.instance;
    if (!service.isEnabledFor() || service.isOverlayHidden) {
      return const SizedBox.shrink();
    }
    final latest = service.latestErrorOrWarning;
    if (latest == null) {
      return const SizedBox.shrink();
    }

    final errCount = service.errorCount;
    final warnCount = service.warningCount;
    final isErr = latest.level == AppLogLevel.error;
    final borderColor = isErr
        ? const Color(0xFFEF4444).withValues(alpha: 0.75)
        : AppTheme.amberWarning.withValues(alpha: 0.75);

    return Material(
      color: Colors.transparent,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xF20F172A),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: borderColor, width: 1.1),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isErr ? Icons.error_outline_rounded : Icons.warning_amber_rounded,
                  color: isErr ? const Color(0xFFF87171) : AppTheme.amberWarning,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Text(
                  '$errCount ERR • $warnCount WARN',
                  style: TextStyle(
                    color: isErr ? const Color(0xFFF87171) : AppTheme.amberWarning,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    latest.headerLine,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                _BannerActionChip(
                  icon: Icons.terminal_rounded,
                  label: 'Logs',
                  onTap: () => AppLogSheet.show(context),
                ),
                _BannerActionChip(
                  icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
                  label: _copied ? 'Copied' : 'Copy',
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: service.exportFormattedText()));
                    if (!mounted) return;
                    setState(() => _copied = true);
                    Future<void>.delayed(const Duration(seconds: 2), () {
                      if (mounted) setState(() => _copied = false);
                    });
                  },
                ),
                _BannerActionChip(
                  icon: Icons.close_rounded,
                  label: 'Hide',
                  onTap: service.hideOverlay,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BannerActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _BannerActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: Colors.white),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
