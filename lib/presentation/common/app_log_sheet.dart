import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/services/app_diagnostic_log_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';

/// Expandable release-safe bottom sheet displaying redacted diagnostic logs
/// with level filters (`All | Errors | Warnings | Info`), Copy All, Clear, and Hide.
class AppLogSheet extends StatefulWidget {
  const AppLogSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppLogSheet(),
    );
  }

  @override
  State<AppLogSheet> createState() => _AppLogSheetState();
}

class _AppLogSheetState extends State<AppLogSheet> {
  AppLogLevel? _selectedLevel;
  bool _copied = false;
  final Set<String> _expandedIds = <String>{};

  Future<void> _copyAll() async {
    final text = AppDiagnosticLogService.instance.exportFormattedText();
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final service = AppDiagnosticLogService.instance;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.78,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: c.border),
      ),
      child: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: service,
          builder: (context, _) {
            final filtered = service.entriesForLevel(_selectedLevel);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.terminal_rounded, color: AppTheme.accentCyan, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'App Logs (${service.errorCount} ERR • ${service.warningCount} WARN)',
                          style: TextStyle(
                            color: c.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(Icons.close_rounded, color: c.textMuted),
                      ),
                    ],
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      _filterChip(c, 'All', null),
                      const SizedBox(width: 6),
                      _filterChip(c, 'Errors', AppLogLevel.error),
                      const SizedBox(width: 6),
                      _filterChip(c, 'Warnings', AppLogLevel.warning),
                      const SizedBox(width: 6),
                      _filterChip(c, 'Info', AppLogLevel.info),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: filtered.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Center(
                            child: Text(
                              'No diagnostic entries recorded.',
                              style: TextStyle(color: c.textMuted, fontSize: 13),
                            ),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, idx) {
                            final e = filtered[idx];
                            final color = switch (e.level) {
                              AppLogLevel.error => AppTheme.sunsetCoral,
                              AppLogLevel.warning => AppTheme.amberWarning,
                              AppLogLevel.info => AppTheme.accentCyan,
                            };
                            final badge = switch (e.level) {
                              AppLogLevel.error => 'ERR',
                              AppLogLevel.warning => 'WARN',
                              AppLogLevel.info => 'INFO',
                            };
                            final hh = e.timestamp.hour.toString().padLeft(2, '0');
                            final mm = e.timestamp.minute.toString().padLeft(2, '0');
                            final ss = e.timestamp.second.toString().padLeft(2, '0');
                            final hasDetails = e.details != null && e.details!.trim().isNotEmpty;
                            final isExpanded = _expandedIds.contains(e.id);

                            return Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: c.surfaceRaised,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: color.withValues(alpha: 0.35)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: color.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          badge,
                                          style: TextStyle(
                                            color: color,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        '$hh:$mm:$ss',
                                        style: TextStyle(
                                          color: c.textMuted,
                                          fontSize: 11,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                      if (e.screen != null && e.screen!.isNotEmpty)
                                        Text(
                                          e.screen!,
                                          style: TextStyle(color: c.textMuted, fontSize: 11),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  SelectableText(
                                    e.headerLine,
                                    style: TextStyle(
                                      color: c.textPrimary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      height: 1.3,
                                    ),
                                  ),
                                  if (hasDetails) ...[
                                    const SizedBox(height: 4),
                                    InkWell(
                                      onTap: () {
                                        setState(() {
                                          if (isExpanded) {
                                            _expandedIds.remove(e.id);
                                          } else {
                                            _expandedIds.add(e.id);
                                          }
                                        });
                                      },
                                      child: Text(
                                        isExpanded ? 'Hide details ▲' : 'Show details ▼',
                                        style: const TextStyle(
                                          color: AppTheme.accentCyan,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (isExpanded) ...[
                                      const SizedBox(height: 4),
                                      SelectableText(
                                        e.details!,
                                        style: TextStyle(
                                          color: c.textMuted,
                                          fontSize: 11,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ],
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.end,
                    children: [
                      OutlinedButton.icon(
                        onPressed: service.entries.isEmpty ? null : _copyAll,
                        icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 16),
                        label: Text(_copied ? 'Copied' : 'Copy All'),
                      ),
                      OutlinedButton.icon(
                        onPressed: service.entries.isEmpty ? null : service.clear,
                        icon: const Icon(Icons.delete_outline_rounded, size: 16),
                        label: const Text('Clear'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () {
                          service.hideOverlay();
                          Navigator.of(context).pop();
                        },
                        icon: const Icon(Icons.visibility_off_outlined, size: 16),
                        label: const Text('Hide'),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _filterChip(AppColors c, String label, AppLogLevel? level) {
    final selected = _selectedLevel == level;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _selectedLevel = level),
      selectedColor: AppTheme.accentCyan.withValues(alpha: 0.2),
      labelStyle: TextStyle(
        color: selected ? AppTheme.accentCyan : c.textMuted,
        fontWeight: FontWeight.w700,
        fontSize: 12,
      ),
    );
  }
}
