import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/config/app_config.dart';
import 'package:swiftride/core/services/app_diagnostic_log_service.dart';
import 'package:swiftride/core/utils/error_log_redactor.dart';
import 'package:swiftride/presentation/common/app_diagnostic_ui.dart';
import 'package:swiftride/presentation/common/app_log_sheet.dart';
import 'package:swiftride/presentation/common/inline_diagnostic_strip.dart';

void main() {
  setUp(() {
    AppDiagnosticLogService.instance.resetForTesting();
  });

  test('redactSensitiveLogText strips API keys, emails, phones, CNICs, JWTs, and long tokens', () {
    const longFcmToken =
        'd1234567890abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789';
    const raw =
        'key=AIzaSyDummyKeyValueForTesting1234567890 '
        'Bearer abc.def.ghi '
        'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.signature123 '
        'cnic=33202-1234567-1 '
        'phone=+923009876543 '
        'email=captain@example.com '
        'url=https://example.com?token=secret999 '
        'fcm=$longFcmToken';

    final redacted = redactSensitiveLogText(raw);
    expect(redacted, isNot(contains('AIzaSyDummyKeyValueForTesting1234567890')));
    expect(redacted, isNot(contains('33202-1234567-1')));
    expect(redacted, isNot(contains('+923009876543')));
    expect(redacted, isNot(contains('captain@example.com')));
    expect(redacted, isNot(contains('secret999')));
    expect(redacted, isNot(contains(longFcmToken)));
    expect(redacted, contains('[CNIC_REDACTED]'));
    expect(redacted, contains('[PHONE_REDACTED]'));
    expect(redacted, contains('[EMAIL_REDACTED]'));
  });

  test('AppDiagnosticLogService enforces max-40 ring buffer, dedupe, and remote/testerUids gate', () {
    final svc = AppDiagnosticLogService.instance;
    expect(svc.isEnabledFor(), equals(kShowInAppErrorLogs));

    svc.applyRemoteConfigSnapshot({
      'inAppLogsEnabled': false,
      'testerUids': ['tester_uid_1'],
    });
    expect(svc.isEnabledFor(uid: 'regular_uid'), isFalse);
    expect(svc.isEnabledFor(uid: 'tester_uid_1'), isTrue);
    expect(svc.isEnabledFor(uid: 'regular_uid', isAdmin: true), isTrue);

    svc.applyRemoteConfigSnapshot(null);
    expect(svc.isEnabledFor(), equals(kShowInAppErrorLogs));

    for (var i = 0; i < 45; i++) {
      svc.logError(
        tag: DiagnosticTag.http,
        code: 'err-$i',
        shortMessage: 'Error message $i',
      );
    }
    expect(svc.entries.length, AppDiagnosticLogService.maxEntries);
    expect(svc.entries.first.code, 'err-44');

    // Duplicate within 3s is throttled
    svc.logError(
      tag: DiagnosticTag.http,
      code: 'err-44',
      shortMessage: 'Error message 44',
    );
    expect(svc.entries.length, AppDiagnosticLogService.maxEntries);
  });

  for (final size in const [Size(320, 568), Size(360, 800)]) {
    testWidgets(
      'AppFeedback.showError with keyboard open on ${size.width.toInt()}x${size.height.toInt()} throws zero SnackBar/overflow errors',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        tester.view.viewInsets = const FakeViewPadding(bottom: 280);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetViewInsets();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Column(
                  children: [
                    ElevatedButton(
                      onPressed: () => AppFeedback.showError(
                        ctx,
                        tag: DiagnosticTag.auth,
                        code: 'sms-code-39',
                        message: 'SMS verification failed (Error code:39).',
                      ),
                      child: const Text('Trigger Error'),
                    ),
                    const InlineDiagnosticStrip(
                      level: AppLogLevel.warning,
                      code: 'permission-denied',
                      message: 'declineCounterOffer updated locally only.',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Trigger Error'));
        await tester.pump();
        expect(find.textContaining('declineCounterOffer updated locally only.'), findsOneWidget);
        expect(AppDiagnosticLogService.instance.errorCount, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('AppLogSheet filters All | Errors | Warnings | Info and clears cleanly', (tester) async {
    final svc = AppDiagnosticLogService.instance;
    svc.logError(tag: DiagnosticTag.http, code: '400', shortMessage: 'Bad request');
    svc.logWarning(tag: DiagnosticTag.gps, code: 'approx', shortMessage: 'Approximate GPS');
    svc.logInfo(tag: DiagnosticTag.sync, code: 'ok', shortMessage: 'Synced state');

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AppLogSheet()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Bad request'), findsOneWidget);
    expect(find.textContaining('Approximate GPS'), findsOneWidget);
    expect(find.textContaining('Synced state'), findsOneWidget);

    await tester.tap(find.text('Errors'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Bad request'), findsOneWidget);
    expect(find.textContaining('Approximate GPS'), findsNothing);

    await tester.tap(find.text('Warnings'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Approximate GPS'), findsOneWidget);
    expect(find.textContaining('Bad request'), findsNothing);

    await tester.tap(find.text('Info'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Synced state'), findsOneWidget);
    expect(find.textContaining('Approximate GPS'), findsNothing);

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(svc.entries, isEmpty);
  });
}
