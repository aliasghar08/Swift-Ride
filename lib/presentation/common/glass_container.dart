import 'dart:ui';
import 'package:flutter/material.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';

export '../../core/theme/design_tokens.dart' show SwiftElevationLevel;

/// A premium, hardware-accelerated frosted glass container with 4-level elevation,
/// dual-layer shadows, and a top-edge specular light rim across all themes.
class GlassContainer extends StatelessWidget {
  final Widget child;
  final double? width;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final double blur;
  final Color? backgroundColor;
  final Color? borderColor;
  final List<BoxShadow>? shadows;
  final bool? isDark;
  final Gradient? gradient;
  final SwiftElevationLevel elevationLevel;
  final Color? glowColor;

  const GlassContainer({
    super.key,
    required this.child,
    this.width,
    this.height,
    this.padding,
    this.margin,
    this.borderRadius = 20,
    this.blur = 16.0,
    this.backgroundColor,
    this.borderColor,
    this.shadows,
    this.isDark,
    this.gradient,
    this.elevationLevel = SwiftElevationLevel.card,
    this.glowColor,
  });

  List<BoxShadow>? _buildElevationShadows({
    required bool resolvedIsDark,
    required bool isLowTier,
  }) {
    if (isLowTier || elevationLevel == SwiftElevationLevel.flat) {
      return null;
    }
    if (shadows != null) return shadows;

    final baseShadows = switch (elevationLevel) {
      SwiftElevationLevel.flat => const <BoxShadow>[],
      SwiftElevationLevel.card => [
          BoxShadow(
            color: Colors.black.withValues(alpha: resolvedIsDark ? 0.18 : 0.06),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: resolvedIsDark ? 0.14 : 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      SwiftElevationLevel.elevated => [
          BoxShadow(
            color: Colors.black.withValues(alpha: resolvedIsDark ? 0.26 : 0.08),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: resolvedIsDark ? 0.24 : 0.12),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      SwiftElevationLevel.modal => [
          BoxShadow(
            color: Colors.black.withValues(alpha: resolvedIsDark ? 0.34 : 0.16),
            blurRadius: 32,
            offset: const Offset(0, 14),
          ),
        ],
    };

    if (glowColor != null) {
      return [
        ...baseShadows,
        BoxShadow(
          color: glowColor!.withValues(alpha: 0.24),
          blurRadius: 18,
          spreadRadius: 1,
        ),
      ];
    }
    return baseShadows;
  }

  @override
  Widget build(BuildContext context) {
    final themeIsDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedIsDark = isDark ?? themeIsDark;
    final profiler = RuntimeDeviceProfiler.instance;

    return ListenableBuilder(
      listenable: profiler,
      builder: (context, _) {
        final isLowTier = profiler.tier == DevicePerformanceTier.survival ||
            !profiler.enableBackdropBlur;
        final useBlur = blur > 0 && profiler.enableBackdropBlur;
        final effectiveBlur = blur.clamp(0.0, profiler.blurSigma);

        final effectiveBg = backgroundColor ??
            switch (elevationLevel) {
              SwiftElevationLevel.modal => resolvedIsDark
                  ? const Color(0xF7111827)
                  : const Color(0xFAFFFFFF),
              _ => useBlur
                  ? (resolvedIsDark
                      ? AppTheme.glassDarkBackground
                      : AppTheme.glassLightBackground)
                  : (resolvedIsDark
                      ? const Color(0xF0141B2D)
                      : const Color(0xF5FFFFFF)),
            };

        final effectiveBorder = borderColor ??
            (glowColor != null
                ? glowColor!.withValues(alpha: 0.55)
                : (resolvedIsDark
                    ? Colors.white.withValues(
                        alpha: elevationLevel == SwiftElevationLevel.elevated
                            ? 0.14
                            : 0.09,
                      )
                    : Colors.black.withValues(alpha: 0.06)));

        final effectiveShadows = _buildElevationShadows(
          resolvedIsDark: resolvedIsDark,
          isLowTier: isLowTier,
        );

        final hasSpecularRim =
            elevationLevel == SwiftElevationLevel.elevated ||
                elevationLevel == SwiftElevationLevel.modal;

        final innerContent = CustomPaint(
          foregroundPainter: hasSpecularRim
              ? _SpecularTopRimPainter(
                  borderRadius: borderRadius,
                  topColor: glowColor != null
                      ? glowColor!.withValues(alpha: 0.45)
                      : Colors.white.withValues(
                          alpha: resolvedIsDark ? 0.24 : 0.75,
                        ),
                  bottomColor: Colors.white.withValues(alpha: 0.04),
                  strokeWidth:
                      elevationLevel == SwiftElevationLevel.modal ? 1.2 : 1.0,
                )
              : null,
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              color: effectiveBg,
              borderRadius: BorderRadius.circular(borderRadius),
              border: Border.all(
                color: effectiveBorder,
                width: elevationLevel == SwiftElevationLevel.modal ? 1.2 : 1.0,
              ),
              gradient: isLowTier
                  ? null
                  : (gradient ??
                      LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: resolvedIsDark
                            ? [
                                Colors.white.withValues(alpha: 0.06),
                                Colors.white.withValues(alpha: 0.01),
                              ]
                            : [
                                Colors.white.withValues(alpha: 0.70),
                                Colors.white.withValues(alpha: 0.25),
                              ],
                      )),
            ),
            child: child,
          ),
        );

        return Container(
          width: width,
          height: height,
          margin: margin,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(borderRadius),
            boxShadow: effectiveShadows,
          ),
          child: useBlur
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(borderRadius),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(
                      sigmaX: effectiveBlur,
                      sigmaY: effectiveBlur,
                    ),
                    child: innerContent,
                  ),
                )
              : innerContent,
        );
      },
    );
  }
}

class _SpecularTopRimPainter extends CustomPainter {
  final double borderRadius;
  final Color topColor;
  final Color bottomColor;
  final double strokeWidth;

  const _SpecularTopRimPainter({
    required this.borderRadius,
    required this.topColor,
    required this.bottomColor,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(strokeWidth / 2),
      Radius.circular(borderRadius),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [topColor, bottomColor],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _SpecularTopRimPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.topColor != topColor ||
        oldDelegate.bottomColor != bottomColor ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
