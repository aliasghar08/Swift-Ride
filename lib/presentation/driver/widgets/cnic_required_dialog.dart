import 'package:flutter/material.dart';
import '../../../core/provider/custom_provider.dart';
import '../../../providers/driver_provider.dart';

/// Blocking modal shown when a driver whose `cnicStatus != 'verified'`
/// attempts to go online or accept rides.
class CnicRequiredDialog extends StatelessWidget {
  const CnicRequiredDialog({
    super.key,
    required this.cnicStatus,
    this.cnicFrontVerified = false,
    this.cnicBackVerified = false,
    this.rejectionReason,
    required this.onVerifyNow,
    this.onAutoVerifiedProceed,
  });

  final String cnicStatus;
  final bool cnicFrontVerified;
  final bool cnicBackVerified;
  final String? rejectionReason;
  final VoidCallback onVerifyNow;
  final VoidCallback? onAutoVerifiedProceed;

  static bool _isDriverCnicVerified(BuildContext context) {
    try {
      return CustomChangeNotifierProvider.of<DriverProvider>(
        context,
      ).isCnicVerified;
    } catch (_) {
      return false;
    }
  }

  static Future<void> show(
    BuildContext context, {
    required String cnicStatus,
    bool cnicFrontVerified = false,
    bool cnicBackVerified = false,
    String? rejectionReason,
    required VoidCallback onVerifyNow,
    VoidCallback? onAutoVerifiedProceed,
  }) {
    if (cnicStatus.toLowerCase() == 'verified' ||
        (cnicFrontVerified && cnicBackVerified) ||
        _isDriverCnicVerified(context)) {
      return Future<void>.value();
    }
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => CnicRequiredDialog(
        cnicStatus: cnicStatus,
        cnicFrontVerified: cnicFrontVerified,
        cnicBackVerified: cnicBackVerified,
        rejectionReason: rejectionReason,
        onVerifyNow: onVerifyNow,
        onAutoVerifiedProceed: onAutoVerifiedProceed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final liveVerified = _isDriverCnicVerified(context);
    if (cnicStatus.toLowerCase() == 'verified' ||
        (cnicFrontVerified && cnicBackVerified) ||
        liveVerified) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        final nav = Navigator.of(context, rootNavigator: true);
        if (nav.canPop()) {
          nav.pop(true);
        }
        onAutoVerifiedProceed?.call();
      });
      return const SizedBox.shrink();
    }
    final isRejected = cnicStatus == 'rejected';
    final isPending = cnicStatus == 'pending';

    return AlertDialog(
      backgroundColor: const Color(0xFF0F172A),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: isRejected
              ? Colors.redAccent.withValues(alpha: 0.6)
              : Colors.amber.withValues(alpha: 0.6),
        ),
      ),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: (isRejected ? Colors.redAccent : Colors.amber).withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Icon(
              isRejected
                  ? Icons.gpp_bad_rounded
                  : isPending
                      ? Icons.hourglass_top_rounded
                      : Icons.verified_user_outlined,
              color: isRejected ? Colors.redAccent : Colors.amber,
              size: 26,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              isRejected
                  ? 'CNIC Verification Rejected'
                  : isPending
                      ? 'CNIC Verification Pending'
                      : 'One-Time CNIC Verification',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isRejected && (rejectionReason?.isNotEmpty ?? false)
                  ? rejectionReason!
                  : cnicFrontVerified && !cnicBackVerified
                      ? 'Your CNIC Front is verified (1/2). Please upload and verify your CNIC Back to go online and accept rides.'
                      : !cnicFrontVerified && cnicBackVerified
                          ? 'Your CNIC Back is verified (1/2). Please upload and verify your CNIC Front to go online and accept rides.'
                          : 'For passenger and captain safety across Pakistan, verify your NADRA CNIC once—you will never be asked again before going online.',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.82),
                fontSize: 13.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 16),
            const _StepRow(
              step: '1',
              title: 'Upload Clear Front & Back',
              subtitle: 'Original physical NADRA card, no glare or blur',
            ),
            const SizedBox(height: 10),
            const _StepRow(
              step: '2',
              title: 'Instant AI Extraction',
              subtitle: '13-digit CNIC & details fetched in seconds',
            ),
            const SizedBox(height: 10),
            const _StepRow(
              step: '3',
              title: 'Verified Once & Unlocked',
              subtitle: 'Go online anytime without repeating this step',
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Later', style: TextStyle(color: Colors.white60)),
        ),
        ElevatedButton.icon(
          onPressed: () {
            Navigator.of(context).pop();
            onVerifyNow();
          },
          icon: const Icon(Icons.badge_outlined, size: 18),
          label: Text(isRejected ? 'Re-Verify CNIC' : 'Verify CNIC Now'),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF10B981),
            foregroundColor: Colors.black,
            textStyle: const TextStyle(fontWeight: FontWeight.w700),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.step,
    required this.title,
    required this.subtitle,
  });

  final String step;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: const Color(0xFF10B981).withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF10B981).withValues(alpha: 0.5)),
          ),
          child: Text(
            step,
            style: const TextStyle(
              color: Color(0xFF10B981),
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                subtitle,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.6),
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
