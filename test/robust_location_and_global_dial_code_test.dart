import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/constants/app_constants.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/utils/global_region_registry.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/presentation/auth/phone_auth_screen.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/location_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LocationProvider Fallback & Recovery', () {
    test('defaults to Pakistan (31.2785, 72.3317) until a real fix arrives and supports onAppResumed', () {
      final loc = LocationProvider(autoStart: false);
      expect(loc.latitude, AppConstants.defaultLat);
      expect(loc.longitude, AppConstants.defaultLng);
      expect(loc.isUsingFallbackLocation, isTrue);
      expect(loc.activeRegion.isoCode, 'PK');

      // Calling onAppResumed while on fallback is safe and non-blocking
      loc.onAppResumed();

      // Receiving a real fix outside Pakistan updates coordinates and activeRegion
      loc.updatePosition(25.2048, 55.2708); // Dubai
      expect(loc.isUsingFallbackLocation, isFalse);
      expect(loc.activeRegion.isoCode, 'AE');
      expect(loc.activeRegion.currencyCode, 'AED');

      loc.dispose();
    });
  });

  group('5-Tier Automatic Dial-Code Resolution', () {
    test('resolves +92, +1, +971, +966, +44, +91 from GPS, SIM, timezone, and locale with +92 fallback', () {
      // 1. Live GPS priority
      expect(
        PhoneAuthScreen.resolveInitialRegion(
          latitude: 25.2048,
          longitude: 55.2708,
          hasRealLocation: true,
          timeZoneId: 'Asia/Karachi',
        ).dialCode,
        '+971',
      );
      expect(
        PhoneAuthScreen.resolveInitialRegion(
          latitude: 51.5074,
          longitude: -0.1278,
          hasRealLocation: true,
        ).dialCode,
        '+44',
      );
      expect(
        PhoneAuthScreen.resolveInitialRegion(
          latitude: 40.7128,
          longitude: -74.0060,
          hasRealLocation: true,
        ).dialCode,
        '+1',
      );

      // 2. SIM ISO when GPS not available
      expect(
        PhoneAuthScreen.resolveInitialRegion(
          hasRealLocation: false,
          simCountryIso: 'SA',
          timeZoneId: 'America/New_York',
        ).dialCode,
        '+966',
      );

      // 3. IANA Timezone ID when GPS & SIM unavailable
      expect(
        PhoneAuthScreen.resolveInitialRegion(timeZoneId: 'Asia/Karachi').dialCode,
        '+92',
      );
      expect(
        PhoneAuthScreen.resolveInitialRegion(timeZoneId: 'Asia/Dubai').dialCode,
        '+971',
      );
      expect(
        PhoneAuthScreen.resolveInitialRegion(timeZoneId: 'Europe/London').dialCode,
        '+44',
      );
      expect(
        PhoneAuthScreen.resolveInitialRegion(timeZoneId: 'Asia/Kolkata').dialCode,
        '+91',
      );

      // 4. Locale fallback
      expect(
        PhoneAuthScreen.resolveInitialRegion(localeCountryIso: 'US').dialCode,
        '+1',
      );

      // 5. Ultimate fallback -> Pakistan (+92)
      expect(PhoneAuthScreen.resolveInitialRegion().dialCode, '+92');
    });

    testWidgets('PhoneAuthScreen displays dial-code picker and allows manual country override', (tester) async {
      final auth = AuthProvider();
      final loc = LocationProvider(autoStart: false);

      await tester.pumpWidget(
        CustomChangeNotifierProvider<AuthProvider>(
          notifier: auth,
          child: CustomChangeNotifierProvider<LocationProvider>(
            notifier: loc,
            child: const MaterialApp(home: PhoneAuthScreen()),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('country_dial_code_picker')), findsOneWidget);
      expect(find.text('+92'), findsOneWidget);

      await tester.tap(find.byKey(const Key('country_dial_code_picker')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Search country or dial code...'),
        'United Arab Emirates',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(ListTile, 'United Arab Emirates'));
      await tester.pumpAndSettle();

      expect(find.text('+971'), findsOneWidget);
      loc.dispose();
    });
  });

  group('Global E.164 & Currency Registry', () {
    test('AppUser.normalizePhone and normalizePhoneForRegion support global E.164 and trunk-0 stripping', () {
      expect(AppUser.normalizePhone('+923087502250'), '+923087502250');
      expect(AppUser.normalizePhone('+14155552671'), '+14155552671');
      expect(AppUser.normalizePhone('+447911123456'), '+447911123456');

      final pk = GlobalRegionRegistry.resolveFromIso('PK')!;
      expect(AppUser.normalizePhoneForRegion('03087502250', region: pk), '+923087502250');

      final ae = GlobalRegionRegistry.resolveFromIso('AE')!;
      expect(AppUser.normalizePhoneForRegion('0501234567', region: ae), '+971501234567');

      final us = GlobalRegionRegistry.resolveFromIso('US')!;
      expect(AppUser.normalizePhoneForRegion('4155552671', region: us), '+14155552671');
    });

    test('GlobalRegionRegistry converts PKR fares cleanly to USD, AED, GBP with PK fallback', () {
      expect(GlobalRegionRegistry.fallbackRegion.isoCode, 'PK');
      expect(GlobalRegionRegistry.fallbackRegion.currencyCode, 'PKR');

      final usd = GlobalRegionRegistry.resolveFromIso('US')!;
      expect(usd.convertFromPkr(1000.0), greaterThan(0.0));
      expect(GlobalRegionRegistry.formatCurrency(10.0, usd), r'$ 10');

      final aed = GlobalRegionRegistry.resolveFromIso('AE')!;
      expect(aed.convertFromPkr(1000.0), greaterThan(0.0));
      expect(GlobalRegionRegistry.formatCurrency(15.0, aed), 'AED 15');

      final gbp = GlobalRegionRegistry.resolveFromIso('GB')!;
      expect(GlobalRegionRegistry.formatCurrency(12.0, gbp), '£ 12');
    });
  });
}
