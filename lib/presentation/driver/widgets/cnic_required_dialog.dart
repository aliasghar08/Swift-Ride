import 'package:flutter/material.dart';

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
  });

  final String cnicStatus;
  final bool cnicFrontVerified;
  final bool cnicBackVerified;
  final String? rejectionReason;
  final VoidCallback onVerifyNow;

  static Future<void> show(
    BuildContext context, {
    required String cnicStatus,
    bool cnicFrontVerified = false,
    bool cnicBackVerified = false,
    String? rejectionReason,
    required VoidCallback onVerifyNow,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) => CnicRequiredDialog(
        cnicStatus: cnicStatus,
        cnicFrontVerified: cnicFrontVerified,
        cnicBackVerified: cnicBackVerified,
        rejectionReason: rejectionReason,
        onVerifyNow: onVerifyNow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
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
                      : 'CNIC Verification Required',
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
                          : 'For passenger and captain safety across Pakistan, every driver must verify their NADRA 13-digit CNIC before going online or bidding on rides.',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.82),
                fontSize: 13.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 16),
            const _StepRow(
              step: '1',
              title: 'Enter 13-Digit CNIC',
              subtitle: 'Auto-formatted NADRA ID & full name',
            ),
            const SizedBox(height: 10),
            const _StepRow(
              step: '2',
              title: 'Upload Clear Front & Back',
              subtitle: 'Original physical card, no glare or blur',
            ),
            const SizedBox(height: 10),
            const _StepRow(
              step: '3',
              title: 'Instant AI Verification',
              subtitle: 'Verified in seconds so you can go online',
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
