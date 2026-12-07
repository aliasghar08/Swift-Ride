import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import 'adaptive_ask_ai_button.dart';

/// Reusable, GPU-safe glassmorphic bottom sheet that starts collapsed (~82dp)
/// so 85%+ of the navigation map stays unobstructed by default.
///
/// Dragging upward or tapping the handle bar expands the sheet smoothly into a
/// scrollable detail drawer. Whenever [resetKey] changes (e.g., new ride offer
/// or trip phase), the sheet automatically resets to its collapsed state.
class CollapsibleRouteSheet extends StatefulWidget {
  /// Compact 1-line primary summary shown in the collapsed bar (e.g. "PKR 85 • 2.5 km").
  final String compactTitle;

  /// Optional secondary 1-line subtitle shown beneath [compactTitle] when collapsed.
  final String? compactSubtitle;

  /// Optional semantics label for [compactTitle] (e.g., live trip status).
  final String? compactTitleSemanticsLabel;

  /// Whether [compactTitle] should be announced as an accessibility live region.
  final bool compactTitleLiveRegion;

  /// Optional compact primary CTA button shown on the right of the collapsed bar.
  final Widget? compactAction;

  /// Full scrollable content displayed when the sheet is expanded.
  final Widget expandedChild;

  /// Optional cue label shown next to the chevron when collapsed.
  /// Defaults to `'Drag up to see route details'`.
  final String dragUpCue;

  /// Key used to reset the sheet back to collapsed whenever a new ride,
  /// offer, or trip phase begins.
  final String? resetKey;

  /// Whether the sheet starts expanded. Defaults to `false` (collapsed).
  final bool initiallyExpanded;

  /// Optional maximum width constraint (e.g. for tablet/desktop layouts).
  final double? maxWidth;

  /// Optional maximum expanded height. Capped at `MediaQuery.sizeOf(context).height * 0.58`.
  final double? maxExpandedHeight;

  /// Horizontal padding inside the sheet.
  final double horizontalPadding;

  /// Reports the rendered height of the sheet whenever it changes.
  final ValueChanged<double>? onHeightChanged;

  const CollapsibleRouteSheet({
    super.key,
    required this.compactTitle,
    this.compactSubtitle,
    this.compactTitleSemanticsLabel,
    this.compactTitleLiveRegion = false,
    this.compactAction,
    required this.expandedChild,
    this.dragUpCue = 'Drag up to see route details',
    this.resetKey,
    this.initiallyExpanded = false,
    this.maxWidth,
    this.maxExpandedHeight,
    this.horizontalPadding = 16.0,
    this.onHeightChanged,
  });

  @override
  State<CollapsibleRouteSheet> createState() => _CollapsibleRouteSheetState();
}

class _CollapsibleRouteSheetState extends State<CollapsibleRouteSheet>
    with SingleTickerProviderStateMixin {
  late bool _isExpanded;
  double _dragDeltaY = 0.0;

  @override
  void initState() {
    super.initState();
    _isExpanded = widget.initiallyExpanded;
  }

  @override
  void didUpdateWidget(covariant CollapsibleRouteSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey && !widget.initiallyExpanded) {
      _isExpanded = false;
    }
  }

  void _setExpanded(bool expanded) {
    if (_isExpanded == expanded) return;
    HapticFeedback.selectionClick();
    setState(() => _isExpanded = expanded);
  }

  void _handleDragStart(DragStartDetails _) {
    _dragDeltaY = 0.0;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    _dragDeltaY += details.delta.dy;
  }

  void _handleDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    if (!_isExpanded && (_dragDeltaY < -20.0 || velocity < -150.0)) {
      _setExpanded(true);
    } else if (_isExpanded && (_dragDeltaY > 20.0 || velocity > 150.0)) {
      _setExpanded(false);
    }
    _dragDeltaY = 0.0;
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final maxCap = screenHeight * 0.62;
    final effectiveMaxHeight = widget.maxExpandedHeight != null
        ? widget.maxExpandedHeight!.clamp(160.0, maxCap)
        : maxCap;

    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: widget.maxWidth ?? double.infinity,
        ),
        child: MeasureSize(
          onChange: (size) => widget.onHeightChanged?.call(size.height),
          child: Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xF7111827) : const Color(0xFAFFFFFF),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(24),
              ),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.08),
                width: 1.0,
              ),
              boxShadow: isDark
                  ? AppTheme.darkElevation
                  : AppTheme.premiumElevation,
            ),
            child: AnimatedSize(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              alignment: Alignment.bottomCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Drag & tap handle header
                  GestureDetector(
                    behavior: HitTestBehavior.deferToChild,
                    onTap: () => _setExpanded(!_isExpanded),
                    onVerticalDragStart: _handleDragStart,
                    onVerticalDragUpdate: _handleDragUpdate,
                    onVerticalDragEnd: _handleDragEnd,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        widget.horizontalPadding,
                        8,
                        widget.horizontalPadding,
                        _isExpanded ? 6 : 10,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Centered drag pill (40x4dp)
                          Center(
                            child: Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                color: isDark
                                    ? Colors.white.withValues(alpha: 0.28)
                                    : Colors.black.withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                          const SizedBox(height: 5),
                          // Up/down chevron + explicit instruction cue
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _isExpanded
                                    ? Icons.keyboard_arrow_down_rounded
                                    : Icons.keyboard_arrow_up_rounded,
                                size: 16,
                                color: AppTheme.accentCyan,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  _isExpanded
                                      ? 'Drag down to collapse'
                                      : widget.dragUpCue,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: c.textMuted,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (!_isExpanded) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Semantics(
                                        liveRegion: widget.compactTitleLiveRegion,
                                        label: widget.compactTitleSemanticsLabel,
                                        child: Text(
                                          widget.compactTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: c.textPrimary,
                                            fontWeight: FontWeight.w800,
                                            fontSize: 13.5,
                                          ),
                                        ),
                                      ),
                                      if (widget.compactSubtitle != null &&
                                          widget
                                              .compactSubtitle!
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 1),
                                        Text(
                                          widget.compactSubtitle!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: c.textMuted,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (widget.compactAction != null) ...[
                                  const SizedBox(width: 10),
                                  widget.compactAction!,
                                ],
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  // Scrollable expanded body
                  if (_isExpanded)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: effectiveMaxHeight - 52,
                      ),
                      child: SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(
                          widget.horizontalPadding,
                          0,
                          widget.horizontalPadding,
                          12,
                        ),
                        child: widget.expandedChild,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
