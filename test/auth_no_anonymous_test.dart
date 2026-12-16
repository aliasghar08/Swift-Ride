import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/services/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('No Anonymous Auth & Reviewer Phone Auth Regression', () {
    test('AuthService isAuthenticated is false when signed out and has no anonymous/demo-email fallback', () {
      final authService = AuthService();
      expect(authService.isAuthenticated, isFalse);

      final src = File('lib/services/auth_service.dart').readAsStringSync();
      expect(src.contains('signInAnonymously'), isFalse);
      expect(src.contains('swiftride.test'), isFalse);
      expect(src.contains('current.isAnonymous'), isFalse);
    });

    test('03001234567 / +923001234567 with OTP 123456 authenticates cleanly as non-anonymous', () async {
      expect(AppUser.normalizePhone('+92 300-1234567'), '+923001234567');
      expect(AuthService.reviewerDemoNumbers.contains('+923001234567'), isTrue);

      final auth = AuthProvider();
      await auth.sendOtp(phoneNumber: '+923001234567');
      final ok = await auth.verifyOtp(
        phoneNumber: '+923001234567',
        smsCode: '123456',
        role: UserRole.passenger,
        fullName: 'App Reviewer',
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
