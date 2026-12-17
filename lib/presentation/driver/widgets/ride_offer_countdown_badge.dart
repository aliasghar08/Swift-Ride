import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../../../domain/models/ride_model.dart';

/// Isolated 1-second TTL countdown badge for incoming ride cards.
///
/// Keeping the [Timer] inside this leaf widget ensures per-second ticks never
/// rebuild the outer ride list or swallow Accept/Decline button taps.
class RideOfferCountdownBadge extends StatefulWidget {
  final RideModel ride;
  final int clockOffsetMs;
  final bool isPaused;
  final VoidCallback onExpired;

  const RideOfferCountdownBadge({
    super.key,
    required this.ride,
    this.clockOffsetMs = 0,
    this.isPaused = false,
    required this.onExpired,
  });

  @override
  State<RideOfferCountdownBadge> createState() => _RideOfferCountdownBadgeState();
}

class _RideOfferCountdownBadgeState extends State<RideOfferCountdownBadge> {
  Timer? _ticker;
  int _remainingMs = 0;
  bool _notifiedExpired = false;

  @override
  void initState() {
    super.initState();
    _syncRemaining();
    _startTicker();
  }

  @override
  void didUpdateWidget(covariant RideOfferCountdownBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ride.id != widget.ride.id ||
        oldWidget.ride.expiresAt != widget.ride.expiresAt ||
        oldWidget.clockOffsetMs != widget.clockOffsetMs) {
      _notifiedExpired = false;
      _syncRemaining();
    } else if (oldWidget.isPaused != widget.isPaused) {
      if (widget.isPaused) {
        _ticker?.cancel();
      } else {
        _syncRemaining();
        _startTicker();
      }
    }
  }

  void _syncRemaining() {
    if (widget.isPaused) return;
    final rem = widget.ride.remainingMs(clockOffsetMs: widget.clockOffsetMs);
    _remainingMs = rem;
    if (rem <= 0 && !_notifiedExpired) {
      _notifiedExpired = true;
      _ticker?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.onExpired();
        }
      });
    }
  }

  void _startTicker() {
    _ticker?.cancel();
    if (widget.isPaused || _remainingMs <= 0) return;
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || widget.isPaused) return;
      final rem = widget.ride.remainingMs(clockOffsetMs: widget.clockOffsetMs);
      setState(() {
        _remainingMs = rem;
      });
      if (rem <= 0 && !_notifiedExpired) {
        _notifiedExpired = true;
        _ticker?.cancel();
        widget.onExpired();
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final totalMs =
        (widget.ride.ttlSeconds > 0 ? widget.ride.ttlSeconds : RideModel.defaultTtlSeconds) *
            1000;
    final secs = (_remainingMs / 1000).ceil().clamp(0, 999);
    final progress = totalMs > 0 ? (_remainingMs / totalMs).clamp(0.0, 1.0) : 0.0;
    final isUrgent = secs <= 10;
    final color = isUrgent ? AppTheme.sunsetCoral : AppTheme.accentCyan;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.45)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  value: progress,
                  strokeWidth: 2,
                  color: color,
                  backgroundColor: color.withValues(alpha: 0.2),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                secs > 0 ? '${secs}s' : 'Expired',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
