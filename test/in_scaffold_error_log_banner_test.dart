import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/utils/error_log_redactor.dart';
import 'package:swiftride/presentation/common/in_scaffold_error_log_banner.dart';
import 'package:swiftride/providers/ride_provider.dart';

void main() {
  group('Error log redaction & ring buffer', () {
    test('redacts JWTs, Bearer tokens, CNICs, phone numbers, query tokens, and emails', () {
      const raw =
          'Auth Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.abc_123 '
          'CNIC 35202-1234567-1 phone +923001234567 alt 03001234567 '
          'url https://x.test?token=my_secret_tok&key=AIza123 '
          'mail captain@swiftride.pk';

      final entry = RideErrorLogEntry(
        action: 'submitOffer',
        code: 'failed-precondition',
        httpStatus: 400,
        message: raw,
        rideId: 'ride_1',
      );

      expect(entry.message, isNot(contains('eyJhbGciOi')));
      expect(entry.message, isNot(contains('35202-1234567-1')));
      expect(entry.message, isNot(contains('+923001234567')));
      expect(entry.message, isNot(contains('03001234567')));
      expect(entry.message, isNot(contains('my_secret_tok')));
      expect(entry.message, isNot(contains('AIza123')));
      expect(entry.message, isNot(contains('captain@swiftride.pk')));
      expect(entry.message, contains('Bearer [REDACTED]'));
      expect(entry.message, contains('[CNIC_REDACTED]'));
      expect(entry.message, contains('[PHONE_REDACTED]'));
      expect(entry.message, contains('token=[REDACTED]'));
      expect(entry.message, contains('[EMAIL_REDACTED]'));
    });

    test('RideProvider keeps bounded ring buffer of max 15 entries and clears cleanly', () {
      final prov = RideProvider();
      for (int i = 0; i < 20; i++) {
        prov.addErrorLog(
          action: 'submitOffer',
          code: 'failed-precondition',
          httpStatus: 400,
          message: 'Error $i',
          rideId: 'ride_$i',
        );
      }
      expect(prov.errorLogs.length, RideProvider.maxErrorLogs);
      expect(prov.errorLogs.first.message, 'Error 19');
      expect(prov.errorLogs.last.message, 'Error 5');

      prov.clearErrorLogs();
      expect(prov.errorLogs, isEmpty);
    });
  });

  group('InScaffoldErrorLogBanner widget', () {
    for (final size in const [Size(360, 800), Size(320, 568)]) {
      testWidgets(
        'renders, expands, copies redacted logs, and dismisses cleanly on ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          String? copiedText;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null);
          });

          final prov = RideProvider()
            ..addErrorLog(
              action: 'submitCounterOffer',
              code: 'unavailable',
              message: 'Older error from +923001234567',
              rideId: 'ride_old',
            )
            ..addErrorLog(
              action: 'acceptRideAtomically',
              code: 'failed-precondition',
              httpStatus: 400,
              message: 'Please select an active vehicle in My Garage.',
              rideId: 'ride_new',
              details: 'stack line 1',
            );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Stack(
                  children: [
                    Positioned(
                      top: 72,
                      left: 12,
                      right: 12,
                      child: AnimatedBuilder(
                        animation: prov,
                        builder: (context, _) => InScaffoldErrorLogBanner(
                          entries: prov.errorLogs,
                          onClear: prov.clearErrorLogs,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );

          expect(
            find.textContaining('[acceptRideAtomically] failed-precondition (HTTP 400): Please select an active vehicle in My Garage.'),
            findsOneWidget,
          );
          expect(find.text('Logs (2)'), findsOneWidget);

          // Expand logs
          await tester.tap(find.text('Logs (2)'));
          await tester.pumpAndSettle();
          expect(find.textContaining('[PHONE_REDACTED]'), findsOneWidget);
          expect(find.textContaining('+923001234567'), findsNothing);

          // Copy logs
          await tester.tap(find.text('Copy'));
          await tester.pump(const Duration(milliseconds: 50));
          expect(copiedText, isNotNull);
          expect(copiedText, contains('[acceptRideAtomically] failed-precondition (HTTP 400)'));
          expect(copiedText, contains('[PHONE_REDACTED]'));
          expect(copiedText, isNot(contains('+923001234567')));

          // Wait out the 2s "Copied" reset timer so no pending timers remain
          await tester.pump(const Duration(seconds: 2));

          // Dismiss banner
          await tester.tap(find.text('Dismiss'));
          await tester.pumpAndSettle();
          expect(prov.errorLogs, isEmpty);
          expect(find.text('Logs (2)'), findsNothing);
        },
      );
    }
  });
}
