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
/// bottom sheet/card height and top header height, morphing between:
/// 1. Full Floating Pill (`availableMapGap >= 220`)
/// 2. Compact 38dp Circular Icon (`120 <= availableMapGap < 220`)
/// 3. Docked in Top Header (`availableMapGap < 120`, pinning, navigating, or keyboard open)
class AdaptiveAskAiButton extends StatelessWidget {
  /// Global reactive signal read by [ModeAppBar] to dock "Ask AI" beside the
  /// profile avatar whenever the active screen enters docked mode.
  static final ValueNotifier<bool> dockedInHeaderNotifier =
      ValueNotifier<bool>(false);

  final double screenHeight;
  final double topHeaderHeight;
  final double bottomCardHeight;
  final double bottomAdInset;
  final double keyboardInset;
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
    this.isPinningOnMap = false,
    this.isNavigating = false,
    required this.onPressed,
    this.rightMargin = 16.0,
    this.clearanceGap = 12.0,
  });

  static double computeAvailableMapGap({
    required double screenHeight,
    required double topHeaderHeight,
    required double bottomCardHeight,
    double bottomAdInset = 0.0,
    double keyboardInset = 0.0,
  }) {
    return (screenHeight -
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
  }) {
    if (isPinningOnMap ||
        isNavigating ||
        keyboardInset > 0 ||
        availableMapGap < 120.0) {
      return AskAiDisplayMode.dockedInHeader;
    }
    if (availableMapGap < 220.0) {
      return AskAiDisplayMode.compactIcon;
    }
    return AskAiDisplayMode.fullPill;
  }

  AskAiDisplayMode get effectiveMode => resolveDisplayMode(
        availableMapGap: computeAvailableMapGap(
          screenHeight: screenHeight,
          topHeaderHeight: topHeaderHeight,
          bottomCardHeight: bottomCardHeight,
          bottomAdInset: bottomAdInset,
          keyboardInset: keyboardInset,
        ),
        isPinningOnMap: isPinningOnMap,
        isNavigating: isNavigating,
        keyboardInset: keyboardInset,
      );

  @override
  Widget build(BuildContext context) {
    final mode = effectiveMode;
    final isDocked = mode == AskAiDisplayMode.dockedInHeader;
    if (dockedInHeaderNotifier.value != isDocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        dockedInHeaderNotifier.value = isDocked;
      });
    }
    final bottomOffset =
        (bottomCardHeight + clearanceGap).clamp(12.0, screenHeight * 0.75);

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      right: rightMargin,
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
            child: mode == AskAiDisplayMode.compactIcon
                ? _CompactSparkleButton(
                    key: const Key('adaptive_ask_ai_compact_icon'),
                    onPressed: onPressed,
                  )
                : _FullPillButton(
                    key: const Key('adaptive_ask_ai_full_pill'),
                    onPressed: onPressed,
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
