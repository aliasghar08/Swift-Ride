import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../../core/theme/app_theme.dart';
import 'staggered_animation.dart';

/// Display mode automatically selected by [AdaptiveAskAiButton] based on live
/// screen geometry and active overlays.
enum AskAiDisplayMode {
  fullPill,
  compactIcon,
  dockedInHeader,
}

/// Lightweight layout-observer widget that reports its child's rendered [Size]
/// whenever it changes, without polling or hardcoded pixel offsets.
class MeasureSize extends SingleChildRenderObjectWidget {
  final ValueChanged<Size> onChange;

  const MeasureSize({
    super.key,
    required this.onChange,
    required Widget super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) {
    return MeasureSizeRenderObject(onChange);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant MeasureSizeRenderObject renderObject,
  ) {
    renderObject.onChange = onChange;
  }
}

class MeasureSizeRenderObject extends RenderProxyBox {
  ValueChanged<Size> onChange;
  Size? _oldSize;

  MeasureSizeRenderObject(this.onChange);

  @override
  void performLayout() {
    super.performLayout();
    final newSize = child?.size ?? Size.zero;
    if (_oldSize == newSize) return;
    _oldSize = newSize;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      onChange(newSize);
    });
  }
}

/// Self-adjusting "Ask AI" floating action button that automatically tracks
/// bottom sheet/card height, SafeArea insets, right-edge map FABs, and top
/// header height, morphing with hysteresis between:
/// 1. Full Floating Pill (`availableMapGap >= 232`, exit `< 212`)
/// 2. Compact 38dp Circular Icon (`124 <= availableMapGap < 232`)
/// 3. Docked in Top Header (`availableMapGap < 124`, exit `>= 140`, pinning, navigating, or keyboard open)
class AdaptiveAskAiButton extends StatefulWidget {
  /// Global reactive signal read by [ModeAppBar] to dock "Ask AI" beside the
  /// profile avatar whenever the active screen enters docked mode.
  static final ValueNotifier<bool> dockedInHeaderNotifier =
      ValueNotifier<bool>(false);

  final double screenHeight;
  final double topHeaderHeight;
  final double bottomCardHeight;
  final double bottomAdInset;
  final double keyboardInset;
  final double safeTop;
  final double safeBottom;
  final double rightStackReservedHeight;
  final bool isPinningOnMap;
  final bool isNavigating;
  final VoidCallback onPressed;
  final double rightMargin;
  final double clearanceGap;

  const AdaptiveAskAiButton({
    super.key,
    required this.screenHeight,
    required this.topHeaderHeight,
    required this.bottomCardHeight,
    this.bottomAdInset = 0.0,
    this.keyboardInset = 0.0,
    this.safeTop = 0.0,
    this.safeBottom = 0.0,
    this.rightStackReservedHeight = 0.0,
    this.isPinningOnMap = false,
    this.isNavigating = false,
    required this.onPressed,
    this.rightMargin = 16.0,
    this.clearanceGap = 10.0,
  });

  static double computeAvailableMapGap({
    required double screenHeight,
    required double topHeaderHeight,
    required double bottomCardHeight,
    double bottomAdInset = 0.0,
    double keyboardInset = 0.0,
    double safeTop = 0.0,
    double safeBottom = 0.0,
  }) {
    final usableViewportHeight =
        (screenHeight - safeTop - safeBottom).clamp(0.0, double.infinity);
    return (usableViewportHeight -
            topHeaderHeight -
            bottomCardHeight -
            bottomAdInset -
            keyboardInset)
        .clamp(0.0, double.infinity);
  }

  static AskAiDisplayMode resolveDisplayMode({
    required double availableMapGap,
    required bool isPinningOnMap,
    required bool isNavigating,
    required double keyboardInset,
    AskAiDisplayMode? previousMode,
  }) {
    if (isPinningOnMap || isNavigating || keyboardInset > 0) {
      return AskAiDisplayMode.dockedInHeader;
    }
    if (previousMode == AskAiDisplayMode.dockedInHeader) {
      if (availableMapGap < 140.0) {
        return AskAiDisplayMode.dockedInHeader;
      }
    } else if (availableMapGap < 124.0) {
      return AskAiDisplayMode.dockedInHeader;
    }

    if (previousMode == AskAiDisplayMode.fullPill) {
      return availableMapGap < 212.0
          ? AskAiDisplayMode.compactIcon
          : AskAiDisplayMode.fullPill;
    }
    return availableMapGap >= 232.0
        ? AskAiDisplayMode.fullPill
        : AskAiDisplayMode.compactIcon;
  }

  AskAiDisplayMode get effectiveMode => resolveDisplayMode(
        availableMapGap: computeAvailableMapGap(
          screenHeight: screenHeight,
          topHeaderHeight: topHeaderHeight,
          bottomCardHeight: bottomCardHeight,
          bottomAdInset: bottomAdInset,
          keyboardInset: keyboardInset,
          safeTop: safeTop,
          safeBottom: safeBottom,
        ),
        isPinningOnMap: isPinningOnMap,
        isNavigating: isNavigating,
        keyboardInset: keyboardInset,
      );

  @override
  State<AdaptiveAskAiButton> createState() => _AdaptiveAskAiButtonState();
}

class _AdaptiveAskAiButtonState extends State<AdaptiveAskAiButton> {
  AskAiDisplayMode? _previousMode;
  int _switchSeq = 0;

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.paddingOf(context);
    final effectiveSafeTop =
        widget.safeTop > 0 ? widget.safeTop : mediaPadding.top;
    final effectiveSafeBottom =
        widget.safeBottom > 0 ? widget.safeBottom : mediaPadding.bottom;

    final availableGap = AdaptiveAskAiButton.computeAvailableMapGap(
      screenHeight: widget.screenHeight,
      topHeaderHeight: widget.topHeaderHeight,
      bottomCardHeight: widget.bottomCardHeight,
      bottomAdInset: widget.bottomAdInset,
      keyboardInset: widget.keyboardInset,
      safeTop: effectiveSafeTop,
      safeBottom: effectiveSafeBottom,
    );

    final mode = AdaptiveAskAiButton.resolveDisplayMode(
      availableMapGap: availableGap,
      isPinningOnMap: widget.isPinningOnMap,
      isNavigating: widget.isNavigating,
      keyboardInset: widget.keyboardInset,
      previousMode: _previousMode,
    );
    if (_previousMode != mode) {
      _switchSeq++;
      _previousMode = mode;
    }

    final isDocked = mode == AskAiDisplayMode.dockedInHeader;
    if (AdaptiveAskAiButton.dockedInHeaderNotifier.value != isDocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        AdaptiveAskAiButton.dockedInHeaderNotifier.value = isDocked;
      });
    }

    final fabClearance = widget.rightStackReservedHeight > 0
        ? widget.rightStackReservedHeight + 10.0
        : widget.clearanceGap;
    final bottomOffset = (widget.bottomCardHeight + fabClearance)
        .clamp(12.0, widget.screenHeight * 0.75);
    final horizontalRight = widget.rightMargin > mediaPadding.right + 12.0
        ? widget.rightMargin
        : mediaPadding.right + 12.0;

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      right: horizontalRight,
      bottom: bottomOffset,
      child: IgnorePointer(
        ignoring: isDocked,
        child: AnimatedScale(
          scale: isDocked ? 0.0 : 1.0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeOutCubic,
            child: KeyedSubtree(
              key: ValueKey('${mode.name}_$_switchSeq'),
              child: mode == AskAiDisplayMode.compactIcon
                  ? _CompactSparkleButton(
                      key: const Key('adaptive_ask_ai_compact_icon'),
                      onPressed: widget.onPressed,
                    )
                  : _FullPillButton(
                      key: const Key('adaptive_ask_ai_full_pill'),
                      onPressed: widget.onPressed,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FullPillButton extends StatelessWidget {
  final VoidCallback onPressed;
  const _FullPillButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return PulsingGlowWidget(
      glowColor: AppTheme.accentCyan,
      minSpread: 1.0,
      maxSpread: 4.5,
      child: Material(
        color: AppTheme.primaryNavy,
        borderRadius: BorderRadius.circular(28),
        elevation: 6,
        shadowColor: Colors.black.withValues(alpha: 0.35),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(28),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              border: Border.all(
                color: AppTheme.accentCyan.withValues(alpha: 0.45),
                width: 1.2,
              ),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.auto_awesome, size: 19, color: AppTheme.accentCyan),
                SizedBox(width: 8),
                Text(
                  'Ask AI',
                  style: TextStyle(
                    color: AppTheme.accentCyan,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactSparkleButton extends StatelessWidget {
  final VoidCallback onPressed;
  const _CompactSparkleButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Ask AI',
      child: Material(
        color: AppTheme.primaryNavy,
        shape: const CircleBorder(),
        elevation: 5,
        shadowColor: Colors.black.withValues(alpha: 0.35),
        child: InkWell(
          onTap: onPressed,
          customBorder: const CircleBorder(),
          child: Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: AppTheme.accentCyan.withValues(alpha: 0.55),
                width: 1.2,
              ),
            ),
            child: const Center(
              child: Icon(
                Icons.auto_awesome,
                size: 18,
                color: AppTheme.accentCyan,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
