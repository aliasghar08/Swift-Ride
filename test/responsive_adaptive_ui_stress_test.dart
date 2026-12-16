import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/presentation/auth/phone_auth_screen.dart';
import 'package:swiftride/presentation/common/exact_change_dialog.dart';
import 'package:swiftride/presentation/common/mode_app_bar.dart';
import 'package:swiftride/presentation/profile/profile_screen.dart';
import 'package:swiftride/presentation/rider/ride_history_screen.dart';
import 'package:swiftride/presentation/widgets/ride_chat_sheet.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/providers/safety_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const viewports = <String, Size>{
    'ultra_compact_320x568': Size(320, 568),
    'standard_android_360x800': Size(360, 800),
    'tall_phone_412x915': Size(412, 915),
    'landscape_phone_812x375': Size(812, 375),
    'tablet_portrait_768x1024': Size(768, 1024),
    'large_tablet_1024x1366': Size(1024, 1366),
  };

  Future<void> pumpAcrossViewport(
    WidgetTester tester, {
    required Size size,
    required Widget child,
    double textScale = 1.0,
    EdgeInsets viewInsets = EdgeInsets.zero,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final errors = <FlutterErrorDetails>[];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      errors.add(details);
    };
    try {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
            viewInsets: viewInsets,
          ),
          child: MaterialApp(home: child),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    } finally {
      FlutterError.onError = prevOnError;
    }

    expect(
      errors,
      isEmpty,
      reason:
          'Unexpected FlutterError(s) on ${size.width}x${size.height} (scale=$textScale): '
          '${errors.map((e) => e.exceptionAsString()).join(' | ')}',
    );
  }

  group('Multi-Viewport & Accessibility Stress Suite', () {
    for (final entry in viewports.entries) {
      testWidgets('PhoneAuthScreen renders with zero overflow on ${entry.key} (1.3x scale)', (tester) async {
        final auth = AuthProvider();
        final loc = LocationProvider(autoStart: false);

        await pumpAcrossViewport(
          tester,
          size: entry.value,
          textScale: 1.3,
          viewInsets: entry.value.height > 400
              ? const EdgeInsets.only(bottom: 240)
              : EdgeInsets.zero,
          child: CustomChangeNotifierProvider<AuthProvider>(
            notifier: auth,
            child: CustomChangeNotifierProvider<LocationProvider>(
              notifier: loc,
              child: const PhoneAuthScreen(),
            ),
          ),
        );

        if (entry.value.width >= 600) {
          final colBox = tester.renderObject<RenderBox>(
            find.byType(Column).first,
          );
          expect(colBox.size.width, lessThanOrEqualTo(601.0));
        }

        final continueBtn = find.byKey(const Key('auth_continue_btn'));
        if (continueBtn.evaluate().isNotEmpty) {
          expect(tester.getSize(continueBtn).height, greaterThanOrEqualTo(44.0));
        }
        loc.dispose();
      });
    }

    testWidgets('ModeAppBar renders without overflow at 320dp width and 1.3x text scale', (tester) async {
      final auth = AuthProvider();
      final driver = DriverProvider();
      final ride = RideProvider();

      await pumpAcrossViewport(
        tester,
        size: const Size(320, 568),
        textScale: 1.3,
        child: CustomChangeNotifierProvider<AuthProvider>(
          notifier: auth,
          child: CustomChangeNotifierProvider<DriverProvider>(
            notifier: driver,
            child: CustomChangeNotifierProvider<RideProvider>(
              notifier: ride,
              child: const Scaffold(
                appBar: ModeAppBar(
                  title: 'SwiftRide',
                ),
                body: SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
    });

    testWidgets('ExactChangeDialog Cash & Raast QR tabs fit cleanly on 320x568 and constrain to <=600dp on 1024x1366', (tester) async {
      await pumpAcrossViewport(
        tester,
        size: const Size(320, 568),
        textScale: 1.3,
        child: const Scaffold(
          body: ExactChangeDialog(
            fare: 450,
            supportsPakistaniWallets: true,
            raastId: 'PK36SCBL0000001123456702',
            jazzCashNumber: '03011112222',
          ),
        ),
      );

      await tester.tap(find.text('Raast QR / Wallet'));
      await tester.pump();
      expect(find.text('PK36SCBL0000001123456702'), findsOneWidget);

      await pumpAcrossViewport(
        tester,
        size: const Size(1024, 1366),
        child: const Scaffold(
          body: ExactChangeDialog(
            fare: 450,
            supportsPakistaniWallets: true,
          ),
        ),
      );
      final dialogBox = tester.renderObject<RenderBox>(
        find.byType(SingleChildScrollView).first,
      );
      expect(dialogBox.size.width, lessThanOrEqualTo(601.0));
    });

    testWidgets('ProfileScreen constrains to <=600dp on tablet and renders cleanly on 320x568 & 812x375', (tester) async {
      final auth = AuthProvider();
      final driver = DriverProvider();
      final loc = LocationProvider(autoStart: false);

      for (final size in const [
        Size(320, 568),
        Size(812, 375),
        Size(768, 1024),
      ]) {
        await pumpAcrossViewport(
          tester,
          size: size,
          textScale: 1.3,
          child: CustomChangeNotifierProvider<AuthProvider>(
            notifier: auth,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driver,
              child: CustomChangeNotifierProvider<LocationProvider>(
                notifier: loc,
                child: const ProfileScreen(),
              ),
            ),
          ),
        );
        if (size.width >= 600) {
          final listBox = tester.renderObject<RenderBox>(find.byType(ListView));
          expect(listBox.size.width, lessThanOrEqualTo(601.0));
        }
      }
      loc.dispose();
    });

    testWidgets('RideChatSheet renders cleanly on 812x375 landscape with 280px soft keyboard', (tester) async {
      final loc = LocationProvider(autoStart: false);
      await pumpAcrossViewport(
        tester,
        size: const Size(812, 375),
        textScale: 1.3,
        viewInsets: const EdgeInsets.only(bottom: 280),
        child: CustomChangeNotifierProvider<LocationProvider>(
          notifier: loc,
          child: const Scaffold(
            body: RideChatSheet(
              rideId: 'ride_stress_chat',
              currentUserId: 'driver_1',
              currentUserRole: 'driver',
              otherUserName: 'Ali',
              otherUserId: 'rider_1',
            ),
          ),
        ),
      );
      loc.dispose();
    });

    testWidgets('RideHistoryScreen renders cleanly on 320x568 (1.5x scale) and 1024x1366', (tester) async {
      final auth = AuthProvider();
      final rideProv = RideProvider();
      final safety = SafetyProvider();

      for (final size in const [Size(320, 568), Size(1024, 1366)]) {
        await pumpAcrossViewport(
          tester,
          size: size,
          textScale: size.width == 320 ? 1.5 : 1.0,
          child: CustomChangeNotifierProvider<AuthProvider>(
            notifier: auth,
            child: CustomChangeNotifierProvider<RideProvider>(
              notifier: rideProv,
              child: CustomChangeNotifierProvider<SafetyProvider>(
                notifier: safety,
                child: const RideHistoryScreen(),
              ),
            ),
          ),
        );
      }
    });
  });
}
