import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/presentation/common/privacy_trust_card.dart';

void main() {
  testWidgets(
      'PrivacyTrustCard renders collapsed by default and expands to show 4 guarantees & Privacy Policy',
      (tester) async {
    var privacyTapped = false;
    var termsTapped = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PrivacyTrustCard(
              onPrivacyPolicyTap: () => privacyTapped = true,
              onTermsOfServiceTap: () => termsTapped = true,
            ),
          ),
        ),
      ),
    );

    expect(find.text('Privacy & Data Protection'), findsOneWidget);
    expect(find.text('TLS 1.3 Encrypted'), findsOneWidget);
    expect(find.text('View Guarantees'), findsOneWidget);

    await tester.tap(find.byKey(const Key('privacy_trust_card_toggle')));
    await tester.pumpAndSettle();

    expect(find.textContaining('Private Hybrid Pricing:'), findsOneWidget);
    expect(find.textContaining('Opt-In Cloud AI:'), findsOneWidget);
    expect(find.textContaining('Strict GPS Boundaries:'), findsOneWidget);
    expect(find.textContaining('Full Data Ownership:'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(find.text('Terms of Service'), findsOneWidget);

    await tester.tap(find.text('Privacy Policy'));
    await tester.pump();
    expect(privacyTapped, isTrue);

    await tester.tap(find.text('Terms of Service'));
    await tester.pump();
    expect(termsTapped, isTrue);
  });
}
