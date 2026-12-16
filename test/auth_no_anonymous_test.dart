import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/presentation/auth/phone_auth_screen.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/services/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('No Anonymous Auth & Clean Phone Auth Regression', () {
    test('AuthService isAuthenticated is false when signed out and has no anonymous/demo-email/reviewer-demo fallback', () {
      final authService = AuthService();
      expect(authService.isAuthenticated, isFalse);

      final src = File('lib/services/auth_service.dart').readAsStringSync();
      expect(src.contains('signInAnonymously'), isFalse);
      expect(src.contains('swiftride.test'), isFalse);
      expect(src.contains('current.isAnonymous'), isFalse);
      expect(src.contains('reviewerDemoNumbers'), isFalse);
      expect(src.contains('isReviewerDemoNumber'), isFalse);
      expect(src.contains('reviewer_demo_'), isFalse);
      expect(src.contains('signInDemoUser'), isFalse);
      expect(src.contains('SIMULATOR_TEST_VERIFICATION_ID'), isFalse);
    });

    testWidgets('PhoneAuthScreen renders zero occurrences of 03001234567, 3001234567, or 123456', (tester) async {
      final auth = AuthProvider();
      await tester.pumpWidget(
        CustomChangeNotifierProvider<AuthProvider>(
          notifier: auth,
          child: const MaterialApp(home: PhoneAuthScreen()),
        ),
      );
      await tester.pump();
      expect(find.textContaining('03001234567'), findsNothing);
      expect(find.textContaining('3001234567'), findsNothing);
      expect(find.textContaining('123456'), findsNothing);
      expect(find.textContaining('Reviewer'), findsNothing);
    });

    test('AppUser.normalizePhone and mock AuthProvider OTP flow work cleanly', () async {
      expect(AppUser.normalizePhone('+92 300-1234567'), '+923001234567');

      final auth = AuthProvider();
      await auth.sendOtp(phoneNumber: '+923001234567');
      final ok = await auth.verifyOtp(
        phoneNumber: '+923001234567',
        smsCode: '123456',
        role: UserRole.passenger,
        fullName: 'Test Passenger',
      );
      expect(ok, isTrue);
      expect(auth.currentUser.phone, '+923001234567');
    });

    test('firestore.rules and database.rules.json block anonymous tokens', () {
      final fsRules = File('firestore.rules').readAsStringSync();
      expect(
        fsRules.contains("request.auth.token.firebase.sign_in_provider != 'anonymous'"),
        isTrue,
      );

      final rtdbRules = File('database.rules.json').readAsStringSync();
      expect(
        rtdbRules.contains("auth.token.firebase.sign_in_provider != 'anonymous'"),
        isTrue,
      );
    });
  });
}
