import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import 'legal_terms_modal.dart';

/// Compact, expandable Privacy & Trust summary card displayed inside the
/// Profile bottom sheet alongside the Cloud AI toggle and Delete Account tile.
class PrivacyTrustCard extends StatefulWidget {
  const PrivacyTrustCard({
    super.key,
    this.onPrivacyPolicyTap,
    this.onTermsOfServiceTap,
  });

  final VoidCallback? onPrivacyPolicyTap;
  final VoidCallback? onTermsOfServiceTap;

  @override
  State<PrivacyTrustCard> createState() => _PrivacyTrustCardState();
}

class _PrivacyTrustCardState extends State<PrivacyTrustCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);
    final borderColor =
        isDark ? Colors.white.withValues(alpha: 0.12) : c.border.withValues(alpha: 0.7);
    final surfaceColor =
        isDark ? const Color(0xFF141B2D) : const Color(0xFFF8FAFC);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: const Key('privacy_trust_card_toggle'),
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(7),
                        decoration: BoxDecoration(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.verified_user_rounded,
                          color: AppTheme.emeraldGreen,
                          size: 18,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Privacy & Data Protection',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                            color: c.textPrimary,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
                          ),
                        ),
                        child: const Text(
                          'TLS 1.3 Encrypted',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.emeraldGreen,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Trip pricing runs with local offline fallback & TLS-encrypted server quotes. Cloud AI is strictly optional and off by default.',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _expanded ? 'Hide' : 'View Guarantees',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.accentCyan,
                            ),
                          ),
                          Icon(
                            _expanded
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            size: 18,
                            color: AppTheme.accentCyan,
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 200),
            crossFadeState:
                _expanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(),
            secondChild: Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Divider(height: 1, color: borderColor),
                  const SizedBox(height: 10),
                  _TrustRow(
                    icon: Icons.memory_rounded,
                    title: 'Private Hybrid Pricing',
                    body:
                        'Fare & fuel estimates compute locally offline and use TLS-encrypted server quotes when online—no personal contacts or phone numbers leave your device.',
                    c: c,
                  ),
                  const SizedBox(height: 8),
                  _TrustRow(
                    icon: Icons.auto_awesome_outlined,
                    title: 'Opt-In Cloud AI',
                    body:
                        'Google Gemini AI only activates when you opt in and tap an AI tool. Phone, OTP & contacts are never shared.',
                    c: c,
                  ),
                  const SizedBox(height: 8),
                  _TrustRow(
                    icon: Icons.my_location_rounded,
                    title: 'Strict GPS Boundaries',
                    body:
                        'Riders share GPS only while booking or tracking a trip; Captains share background GPS only while toggled Online.',
                    c: c,
                  ),
                  const SizedBox(height: 8),
                  _TrustRow(
                    icon: Icons.delete_forever_outlined,
                    title: 'Full Data Ownership',
                    body:
                        'Revoke Cloud AI anytime above, or permanently erase your account & records within 30 days via Delete Account.',
                    c: c,
                  ),
                  const SizedBox(height: 10),
                  Divider(height: 1, color: borderColor),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        ),
                        onPressed: widget.onPrivacyPolicyTap ??
                            () => LegalTermsModal.showPrivacy(context),
                        icon: const Icon(Icons.privacy_tip_outlined, size: 14),
                        label: const Text(
                          'Privacy Policy',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        ),
                        onPressed: widget.onTermsOfServiceTap ??
                            () => LegalTermsModal.showTerms(context),
                        icon: const Icon(Icons.description_outlined, size: 14),
                        label: const Text(
                          'Terms of Service',
                          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TrustRow extends StatelessWidget {
  const _TrustRow({
    required this.icon,
    required this.title,
    required this.body,
    required this.c,
  });

  final IconData icon;
  final String title;
  final String body;
  final AppColors c;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: AppTheme.primaryBlue),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(
              style: TextStyle(fontSize: 11.5, height: 1.35, color: c.textSecondary),
              children: [
                TextSpan(
                  text: '$title: ',
                  style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary),
                ),
                TextSpan(text: body),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
