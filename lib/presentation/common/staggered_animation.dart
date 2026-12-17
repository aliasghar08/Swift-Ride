import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/services/runtime_device_profiler.dart';

/// Reusable staggered entrance animation widget that gracefully cascades
/// UI elements into view with combined fade, subtle upward slide, and scale transitions.
class StaggeredEntryWidget extends StatefulWidget {
  final Widget child;
  final int index;
  final Duration duration;
  final int staggerDelayMs;
  final double slideOffset;

  const StaggeredEntryWidget({
    super.key,
    required this.child,
    this.index = 0,
    this.duration = const Duration(milliseconds: 400),
    this.staggerDelayMs = 60,
    this.slideOffset = 24.0,
  });

  @override
  State<StaggeredEntryWidget> createState() => _StaggeredEntryWidgetState();
}

class _StaggeredEntryWidgetState extends State<StaggeredEntryWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fadeAnimation;
  late final Animation<Offset> _slideAnimation;
  late final Animation<double> _scaleAnimation;
  Timer? _staggerTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);

    final curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(curved);
    _slideAnimation = Tween<Offset>(
      begin: Offset(0, widget.slideOffset / 100),
      end: Offset.zero,
    ).animate(curved);
    _scaleAnimation = Tween<double>(begin: 0.95, end: 1.0).animate(curved);

    // Trigger immediately if index == 0, otherwise schedule with cancelable timer
    final delayMs = widget.index * widget.staggerDelayMs;
    if (delayMs <= 0) {
      _controller.forward();
    } else {
      _staggerTimer = Timer(Duration(milliseconds: delayMs), () {
        if (mounted) {
          _controller.forward();
        }
      });
    }
  }

  @override
  void dispose() {
    _staggerTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fadeAnimation,
      child: SlideTransition(
        position: _slideAnimation,
        child: ScaleTransition(
          scale: _scaleAnimation,
          child: widget.child,
        ),
      ),
    );
  }
}

/// An ambient pulsing glow widget for active elements (e.g. SOS beacons, live drivers, 2% commission badge).
class PulsingGlowWidget extends StatefulWidget {
  final Widget child;
  final Color glowColor;
  final double minSpread;
  final double maxSpread;
  final Duration duration;

  const PulsingGlowWidget({
    super.key,
    required this.child,
    required this.glowColor,
    this.minSpread = 2.0,
    this.maxSpread = 8.0,
    this.duration = const Duration(milliseconds: 1800),
  });

  @override
  State<PulsingGlowWidget> createState() => _PulsingGlowWidgetState();
}

class _PulsingGlowWidgetState extends State<PulsingGlowWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _glowAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    if (RuntimeDeviceProfiler.instance.enableContinuousAnimations) {
      _controller.repeat(reverse: true);
    }

    _glowAnimation = Tween<double>(
      begin: widget.minSpread,
      end: widget.maxSpread,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

    RuntimeDeviceProfiler.instance.addListener(_onProfilerChanged);
  }

  void _onProfilerChanged() {
    if (!mounted) return;
    if (RuntimeDeviceProfiler.instance.enableContinuousAnimations) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    RuntimeDeviceProfiler.instance.removeListener(_onProfilerChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!RuntimeDeviceProfiler.instance.enableContinuousAnimations) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(100),
          border: Border.all(
            color: widget.glowColor.withValues(alpha: 0.45),
            width: 1.0,
          ),
        ),
        child: widget.child,
      );
    }
    return AnimatedBuilder(
      animation: _glowAnimation,
      builder: (context, child) {
        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(100),
            boxShadow: [
              BoxShadow(
                color: widget.glowColor.withValues(alpha: 0.35),
                blurRadius: _glowAnimation.value * 2,
                spreadRadius: _glowAnimation.value,
              ),
            ],
          ),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

/// Choreographed one-shot staggered card entrance (`Curves.easeOutQuart`, 320 ms).
///
/// Active across Ultra, Balanced, and Survival device tiers (honoring OS
/// `MediaQuery.maybeDisableAnimationsOf(context)`), and replays cleanly when
/// [replayKey] changes.
class StaggeredCardReveal extends StatefulWidget {
  final Widget child;
  final int index;
  final Duration delayStep;
  final int maxStaggerIndex;
  final Duration duration;
  final Offset slideOffset;
  final double beginScale;
  final Curve curve;
  final Key? replayKey;

  const StaggeredCardReveal({
    super.key,
    required this.child,
    this.index = 0,
    this.delayStep = const Duration(milliseconds: 50),
    this.maxStaggerIndex = 6,
    this.duration = const Duration(milliseconds: 320),
    this.slideOffset = const Offset(0, 18),
    this.beginScale = 0.975,
    this.curve = Curves.easeOutQuart,
    this.replayKey,
  });

  @override
  State<StaggeredCardReveal> createState() => _StaggeredCardRevealState();
}

class _StaggeredCardRevealState extends State<StaggeredCardReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late Animation<double> _curved;
  Timer? _staggerTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    _scheduleEntrance();
  }

  @override
  void didUpdateWidget(covariant StaggeredCardReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    if (oldWidget.curve != widget.curve) {
      _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    }
    if (oldWidget.replayKey != widget.replayKey && widget.replayKey != null) {
      _staggerTimer?.cancel();
      _controller.value = 0.0;
      _scheduleEntrance();
    }
  }

  void _scheduleEntrance() {
    final cappedIndex = widget.index.clamp(0, widget.maxStaggerIndex);
    final delayMs = cappedIndex * widget.delayStep.inMilliseconds;
    if (delayMs <= 0) {
      _controller.forward();
    } else {
      _staggerTimer = Timer(Duration(milliseconds: delayMs), () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _staggerTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) == true) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _curved,
      builder: (context, child) {
        final t = _curved.value;
        final dx = widget.slideOffset.dx * (1.0 - t);
        final dy = widget.slideOffset.dy * (1.0 - t);
        final scale = widget.beginScale + (1.0 - widget.beginScale) * t;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(dx, dy),
            child: Transform.scale(
              scale: scale,
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Vertical stack that automatically wraps each child in [StaggeredCardReveal].
class StaggeredColumn extends StatelessWidget {
  final List<Widget> children;
  final MainAxisSize mainAxisSize;
  final MainAxisAlignment mainAxisAlignment;
  final CrossAxisAlignment crossAxisAlignment;
  final Duration delayStep;
  final int maxStaggerIndex;
  final Key? replayKey;

  const StaggeredColumn({
    super.key,
    required this.children,
    this.mainAxisSize = MainAxisSize.min,
    this.mainAxisAlignment = MainAxisAlignment.start,
    this.crossAxisAlignment = CrossAxisAlignment.stretch,
    this.delayStep = const Duration(milliseconds: 50),
    this.maxStaggerIndex = 6,
    this.replayKey,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: mainAxisSize,
      mainAxisAlignment: mainAxisAlignment,
      crossAxisAlignment: crossAxisAlignment,
      children: [
        for (int i = 0; i < children.length; i++)
          StaggeredCardReveal(
            index: i,
            delayStep: delayStep,
            maxStaggerIndex: maxStaggerIndex,
            replayKey: replayKey,
            child: children[i],
          ),
      ],
    );
  }
}

/// Tactile press-down micro-scale (`1.0 -> 0.975`, `110 ms`) using a non-competing
/// [Listener] so parent scrollables and child tap handlers work seamlessly.
class TactilePressScale extends StatefulWidget {
  final Widget child;
  final double pressedScale;
  final Duration duration;
  final bool enableHaptics;

  const TactilePressScale({
    super.key,
    required this.child,
    this.pressedScale = 0.975,
    this.duration = const Duration(milliseconds: 110),
    this.enableHaptics = true,
  });

  @override
  State<TactilePressScale> createState() => _TactilePressScaleState();
}

class _TactilePressScaleState extends State<TactilePressScale> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) == true) {
      return widget.child;
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (!_pressed) {
          setState(() => _pressed = true);
          if (widget.enableHaptics) {
            HapticFeedback.selectionClick();
          }
        }
      },
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: widget.duration,
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}
