import 'dart:ui';
import 'package:flutter/material.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../core/theme/app_theme.dart';

/// A premium, hardware-accelerated frosted glass container using [BackdropFilter]
/// with gradient highlights, layered shadows, and subtle border refraction.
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
  });

  @override
  Widget build(BuildContext context) {
    final themeIsDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedIsDark = isDark ?? themeIsDark;
    final profiler = RuntimeDeviceProfiler.instance;

    return ListenableBuilder(
      listenable: profiler,
      builder: (context, _) {
        // Bypass BackdropFilter when RuntimeDeviceProfiler disables blur (survival tier
        // or Android Mali GPU protection).
        final isLowTier = profiler.tier == DevicePerformanceTier.survival ||
            !profiler.enableBackdropBlur;
        final useBlur = blur > 0 && profiler.enableBackdropBlur;
        final effectiveBlur = blur.clamp(0.0, profiler.blurSigma);
        final effectiveBg = backgroundColor ??
            (useBlur
                ? (resolvedIsDark
                    ? AppTheme.glassDarkBackground
                    : AppTheme.glassLightBackground)
                : (resolvedIsDark
                    ? const Color(0xF0141B2D)
                    : const Color(0xF5FFFFFF)));
        final effectiveBorder = borderColor ??
            (resolvedIsDark
                ? AppTheme.glassDarkBorder
                : AppTheme.glassLightBorder);
        // Strip blurred BoxShadow on survival/Mali-protected devices to avoid
        // expensive offscreen saveLayer() passes.
        final effectiveShadows = isLowTier
            ? null
            : (shadows ??
                (resolvedIsDark ? AppTheme.darkElevation : AppTheme.premiumElevation));

        final innerContent = Container(
          padding: padding,
          decoration: BoxDecoration(
            color: effectiveBg,
            borderRadius: BorderRadius.circular(borderRadius),
            border: Border.all(
              color: effectiveBorder,
              width: isLowTier ? 1.0 : 1.2,
            ),
            gradient: isLowTier
                ? null
                : (gradient ??
                    LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: resolvedIsDark
                          ? [
                              Colors.white.withValues(alpha: 0.05),
                              Colors.white.withValues(alpha: 0.01),
                            ]
                          : [
                              Colors.white.withValues(alpha: 0.65),
                              Colors.white.withValues(alpha: 0.25),
                            ],
                    )),
          ),
          child: child,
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
