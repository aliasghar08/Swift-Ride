import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../services/presence_service.dart';

/// Non-blocking banner shown during an active trip (`ACCEPTED`,
/// `DRIVER_ARRIVED`, `IN_PROGRESS`) if the counterparty stays offline/inactive
/// for [offlineThreshold] (default 2 minutes). Never auto-cancels the trip.
class CounterpartyPresenceBanner extends StatefulWidget {
  final String counterpartyUid;
  final String counterpartyLabel; // e.g. 'Passenger' or 'Captain'
  final Stream<DevicePresenceSnapshot>? presenceStream;
  final Duration offlineThreshold;
  final VoidCallback? onCallPressed;
  final VoidCallback? onCancelPressed;

  const CounterpartyPresenceBanner({
    super.key,
    required this.counterpartyUid,
    required this.counterpartyLabel,
    this.presenceStream,
    this.offlineThreshold = const Duration(minutes: 2),
    this.onCallPressed,
    this.onCancelPressed,
  });

  @override
  State<CounterpartyPresenceBanner> createState() =>
      _CounterpartyPresenceBannerState();
}

class _CounterpartyPresenceBannerState
    extends State<CounterpartyPresenceBanner> {
  StreamSubscription<DevicePresenceSnapshot>? _sub;
  Timer? _checkTimer;
  DevicePresenceSnapshot? _latest;
  bool _dismissed = false;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant CounterpartyPresenceBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.counterpartyUid != widget.counterpartyUid ||
        oldWidget.presenceStream != widget.presenceStream) {
      _dismissed = false;
      _latest = null;
      _subscribe();
    }
  }

  void _subscribe() {
    _sub?.cancel();
    _checkTimer?.cancel();
    final stream = widget.presenceStream ??
        PresenceService.instance.watchUserPresence(widget.counterpartyUid);
    _sub = stream.listen((snap) {
      if (!mounted) return;
      setState(() {
        _latest = snap;
        if (snap.state != DevicePresenceState.offline) {
          _dismissed = false;
        }
      });
    });
    _checkTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && _latest?.state == DevicePresenceState.offline) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _checkTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snap = _latest;
    if (_dismissed ||
        snap == null ||
        !snap.isOfflineFor(widget.offlineThreshold)) {
      return const SizedBox.shrink();
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.amberWarning.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: AppTheme.amberWarning.withValues(alpha: 0.55),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.wifi_off_rounded,
            size: 18,
            color: AppTheme.amberWarning,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${widget.counterpartyLabel} appears offline or inactive — Call or Cancel?',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (widget.onCallPressed != null)
            TextButton(
              onPressed: widget.onCallPressed,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('Call'),
            ),
          if (widget.onCancelPressed != null)
            TextButton(
              onPressed: widget.onCancelPressed,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: AppTheme.sunsetCoral,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('Cancel'),
            ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 16),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: () => setState(() => _dismissed = true),
            tooltip: 'Dismiss',
          ),
        ],
      ),
    );
  }
}
