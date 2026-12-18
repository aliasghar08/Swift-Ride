import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import 'adaptive_ask_ai_button.dart';

/// Reusable, GPU-safe glassmorphic bottom sheet that supports continuous
/// finger-tracking drag physics and smooth `Curves.easeOutCubic` settling.
///
/// Defaults to collapsed (~82dp) so 85%+ of the navigation map stays
/// unobstructed by default, or can start expanded via [initialExpanded].
/// Whenever [resetKey] changes, the sheet resets to its initial state.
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

  /// Key used to reset the sheet back to [initialExpanded] whenever a new ride,
  /// offer, or trip phase begins.
  final String? resetKey;

  /// Whether the sheet starts expanded. Defaults to `false` (collapsed).
  final bool initialExpanded;

  /// Alias for [initialExpanded] kept for backward compatibility.
  final bool initiallyExpanded;

  /// Optional maximum width constraint (e.g. for tablet/desktop layouts).
  final double? maxWidth;

  /// Optional maximum expanded height. Capped at `MediaQuery.sizeOf(context).height * 0.62`.
  final double? maxExpandedHeight;

  /// Horizontal padding inside the sheet.
  final double horizontalPadding;

  /// Incrementing this value smoothly expands the sheet even if previously minimized.
  final int expandNonce;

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
    this.initialExpanded = false,
    this.initiallyExpanded = false,
    this.expandNonce = 0,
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
  late final AnimationController _controller;
  late final CurvedAnimation _curved;
  final ScrollController _scrollController = ScrollController();

  bool _isDragging = false;
  double _dragStartValue = 0.0;

  // Scroll-to-collapse handoff state when expanded body is at offset <= 0.
  bool _handoffDragging = false;
  Offset _handoffDownPos = Offset.zero;
  double _lastPointerY = 0.0;
  VelocityTracker? _handoffVelocityTracker;

  bool get _defaultExpanded => widget.initialExpanded || widget.initiallyExpanded;

  /// Exposed for testing intermediate drag progress (`0.0` .. `1.0`).
  @visibleForTesting
  double get progress => _controller.value;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 220),
      value: _defaultExpanded ? 1.0 : 0.0,
    );
    _curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeOutCubic,
    );
  }

  @override
  void didUpdateWidget(covariant CollapsibleRouteSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) {
      _isDragging = false;
      _handoffDragging = false;
      _controller.value = _defaultExpanded ? 1.0 : 0.0;
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _toggleExpanded() {
    _isDragging = false;
    _handoffDragging = false;
    HapticFeedback.selectionClick();
    if (_controller.value >= 0.5) {
      _controller.reverse();
    } else {
      _controller.forward();
    }
  }

  void _handleDragStart(DragStartDetails _) {
    _controller.stop();
    _dragStartValue = _controller.value;
    setState(() => _isDragging = true);
  }

  void _handleDragUpdate(DragUpdateDetails details, double dragRange) {
    final next =
        (_controller.value - details.delta.dy / dragRange).clamp(0.0, 1.0);
    _controller.value = next;
  }

  void _handleDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    setState(() => _isDragging = false);
    HapticFeedback.selectionClick();
    final isOpeningDrag = _controller.value >= _dragStartValue;
    final shouldExpand = velocity < -250.0 ||
        (velocity <= 250.0 &&
            (isOpeningDrag
                ? _controller.value >= 0.25
                : _controller.value > 0.75));
    if (shouldExpand) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  void _onBodyPointerDown(PointerDownEvent event) {
    _handoffDownPos = event.position;
    _lastPointerY = event.position.dy;
    _handoffDragging = false;
    _handoffVelocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onBodyPointerMove(PointerMoveEvent event, double dragRange) {
    _handoffVelocityTracker?.addPosition(event.timeStamp, event.position);
    final dy = event.position.dy - _lastPointerY;
    _lastPointerY = event.position.dy;

    final hasSingleScrollPos =
        _scrollController.hasClients && _scrollController.positions.length == 1;
    final atTop = !hasSingleScrollPos || _scrollController.offset <= 0.5;
    if (!_handoffDragging) {
      final totalDx = event.position.dx - _handoffDownPos.dx;
      final totalDy = event.position.dy - _handoffDownPos.dy;
      if (_controller.value >= 0.99 &&
          atTop &&
          totalDy > 8.0 &&
          totalDy.abs() > totalDx.abs()) {
        _handoffDragging = true;
        if (!_isDragging) {
          _controller.stop();
          _dragStartValue = _controller.value;
          setState(() => _isDragging = true);
        }
      }
    }
    if (_handoffDragging) {
      _controller.value =
          (_controller.value - dy / dragRange).clamp(0.0, 1.0);
      if (hasSingleScrollPos && _scrollController.offset != 0.0) {
        _scrollController.jumpTo(0.0);
      }
    }
  }

  void _onBodyPointerUpOrCancel() {
    if (!_handoffDragging) {
      _handoffVelocityTracker = null;
      return;
    }
    _handoffDragging = false;
    final vy = _handoffVelocityTracker?.getVelocity().pixelsPerSecond.dy ?? 0.0;
    _handoffVelocityTracker = null;
    _handleDragEnd(
      DragEndDetails(
        velocity: Velocity(pixelsPerSecond: Offset(0, vy)),
        primaryVelocity: vy,
      ),
    );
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
    final dragRange = (effectiveMaxHeight - 82.0).clamp(120.0, 420.0);

    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: widget.maxWidth ?? double.infinity,
        ),
        child: MeasureSize(
          onChange: (size) => widget.onHeightChanged?.call(size.height),
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final t = _isDragging ? _controller.value : _curved.value;
              final isExpandedVisual = t >= 0.5;
              final collapsedOpacity = (1.0 - t * 2.5).clamp(0.0, 1.0);

              final expandedScrollView = ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: effectiveMaxHeight - 52,
                ),
                child: Listener(
                  onPointerDown: _onBodyPointerDown,
                  onPointerMove: (e) => _onBodyPointerMove(e, dragRange),
                  onPointerUp: (_) => _onBodyPointerUpOrCancel(),
                  onPointerCancel: (_) => _onBodyPointerUpOrCancel(),
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    physics: const ClampingScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                      widget.horizontalPadding,
                      0,
                      widget.horizontalPadding,
                      12,
                    ),
                    child: widget.expandedChild,
                  ),
                ),
              );

              return Container(
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xF7111827)
                      : const Color(0xFAFFFFFF),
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Full-card opaque drag & tap header surface
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleExpanded,
                      onVerticalDragStart: _handleDragStart,
                      onVerticalDragUpdate: (d) =>
                          _handleDragUpdate(d, dragRange),
                      onVerticalDragEnd: _handleDragEnd,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          widget.horizontalPadding,
                          8,
                          widget.horizontalPadding,
                          isExpandedVisual ? 6 : 10,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Centered crisp drag pill (44x4.5dp)
                            Center(
                              child: Container(
                                width: 44,
                                height: 4.5,
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.38)
                                      : Colors.black.withValues(alpha: 0.38),
                                  borderRadius: BorderRadius.circular(2.5),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            if (isExpandedVisual)
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 18,
                                    color: AppTheme.accentCyan,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Drag down to collapse',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: c.textMuted,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              )
                            else
                              Opacity(
                                opacity: collapsedOpacity,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Semantics(
                                            liveRegion:
                                                widget.compactTitleLiveRegion,
                                            label: widget
                                                .compactTitleSemanticsLabel,
                                            child: Text(
                                              widget.compactTitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: c.textPrimary,
                                                fontWeight: FontWeight.w800,
                                                fontSize: 14.5,
                                              ),
                                            ),
                                          ),
                                          if (widget.compactSubtitle != null &&
                                              widget.compactSubtitle!
                                                  .isNotEmpty) ...[
                                            const SizedBox(height: 2),
                                            Text(
                                              widget.compactSubtitle!,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: c.textMuted,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Transform.rotate(
                                      angle: t * math.pi,
                                      child: const Icon(
                                        Icons.keyboard_arrow_up_rounded,
                                        size: 20,
                                        color: AppTheme.accentCyan,
                                      ),
                                    ),
                                    if (widget.compactAction != null) ...[
                                      const SizedBox(width: 8),
                                      widget.compactAction!,
                                    ],
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    // Continuously animated scrollable expanded body
                    if (t > 0.0)
                      ClipRect(
                        child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: t.clamp(0.0, 1.0),
                          child: t >= 0.99
                              ? expandedScrollView
                              : Opacity(
                                  opacity: t.clamp(0.0, 1.0),
                                  child: expandedScrollView,
                                ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
