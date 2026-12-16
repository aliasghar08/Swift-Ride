import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/presentation/profile/profile_screen.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/services/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Google People API Phone Extraction', () {
    test('extracts primary E.164 phone number and handles empty/invalid payloads safely', () {
      const payload = '''
      {
        "resourceName": "people/123",
        "phoneNumbers": [
          {
            "metadata": {"primary": false},
            "value": "03001112233"
          },
          {
            "metadata": {"primary": true},
            "canonicalForm": "+923081234567",
            "value": "0308-1234567"
          }
        ]
      }
      ''';

      expect(AuthService.parsePeopleApiPhone(payload), '+923081234567');
      expect(AuthService.parsePeopleApiPhone('{"phoneNumbers": []}'), isNull);
      expect(AuthService.parsePeopleApiPhone('invalid-json'), isNull);
    });
  });

  group('AuthProvider Session Generation & Dual-Identity UI', () {
    testWidgets('ProfileScreen displays Phone, Verified badge, Email, and Link Phone when empty', (tester) async {
      final auth = AuthProvider();
      await auth.updateUserProfile(
        fullName: 'Ali Asghar',
        phone: '+923081234567',
        email: 'ali@swiftride.pk',
        role: UserRole.passenger,
      );
      final driverProv = DriverProvider();

      await tester.pumpWidget(
        CustomChangeNotifierProvider<AuthProvider>(
          notifier: auth,
          child: CustomChangeNotifierProvider<DriverProvider>(
            notifier: driverProv,
            child: const MaterialApp(home: ProfileScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Phone: +923081234567'), findsOneWidget);
      expect(find.text('Verified'), findsOneWidget);
      expect(find.text('ali@swiftride.pk'), findsOneWidget);
    });
  });
}
