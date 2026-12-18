import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/services/app_diagnostic_log_service.dart';
import 'package:swiftride/services/native/cloud_functions_client.dart';

void main() {
  group('CloudFunctionsClient asia-south1 routing & us-central1 fallback', () {
    test('routes dispatch callables to asia-south1 and falls back to us-central1 on 404', () async {
      final calledUris = <String>[];
      final client = CloudFunctionsClient.forTesting(
        idTokenProvider: () async => 'test-token',
        appCheckTokenProvider: () async => null,
        transport: (uri, headers, body, timeout) async {
          calledUris.add(uri.toString());
          if (uri.host.startsWith('asia-south1-')) {
            return const CloudFunctionsHttpResponse(
              statusCode: 404,
              body: '{"error":{"status":"NOT_FOUND","message":"Not migrated yet"}}',
            );
          }
          return CloudFunctionsHttpResponse(
            statusCode: 200,
            body: jsonEncode({'result': {'ok': true}}),
          );
        },
      );

      final res = await client.call<Map<String, dynamic>>(
        'submitOffer',
        {'rideId': 'r1'},
        const Duration(seconds: 10),
        CloudFunctionsClient.asiaSouth1Region,
      );
      expect(res['ok'], isTrue);
      expect(calledUris, [
        'https://asia-south1-swift-ride-5ab75.cloudfunctions.net/submitOffer',
        'https://us-central1-swift-ride-5ab75.cloudfunctions.net/submitOffer',
      ]);
    });

    test('uses cached token (forceRefresh=false) first and only force-refreshes on 401 retry', () async {
      final forceRefreshCalls = <bool>[];
      var attempt = 0;
      final client = CloudFunctionsClient.forTesting(
        refreshingIdTokenProvider: ({bool forceRefresh = false}) async {
          forceRefreshCalls.add(forceRefresh);
          return forceRefresh ? 'fresh-token' : 'cached-token';
        },
        appCheckTokenProvider: () async => null,
        transport: (uri, headers, body, timeout) async {
          attempt++;
          if (attempt == 1) {
            expect(headers['Authorization'], 'Bearer cached-token');
            return const CloudFunctionsHttpResponse(
              statusCode: 401,
              body: '{"error":{"status":"UNAUTHENTICATED","message":"Expired"}}',
            );
          }
          expect(headers['Authorization'], 'Bearer fresh-token');
          return CloudFunctionsHttpResponse(
            statusCode: 200,
            body: jsonEncode({'result': {'ok': true}}),
          );
        },
      );

      final res = await client.call<Map<String, dynamic>>('submitOffer', {'rideId': 'r1'});
      expect(res['ok'], isTrue);
      expect(forceRefreshCalls, [false, true]);
    });

    test('uses 30s default timeout for dispatch callables and attaches phase timings on timeout', () async {
      Duration? observedTimeout;
      final client = CloudFunctionsClient.forTesting(
        idTokenProvider: () async => 'test-token',
        appCheckTokenProvider: () async => null,
        transport: (uri, headers, body, timeout) async {
          observedTimeout = timeout;
          throw TimeoutException('simulated timeout');
        },
      );

      await expectLater(
        () => client.call<Map<String, dynamic>>('submitOffer', {'rideId': 'r1'}),
        throwsA(
          isA<AppFunctionException>()
              .having((e) => e.code, 'code', 'deadline-exceeded')
              .having((e) => e.details?.toString(), 'details', contains('tokenMs='))
              .having((e) => e.details?.toString(), 'details', contains('httpMs=')),
        ),
      );
      expect(observedTimeout, const Duration(seconds: 30));
    });

    test('slow-call warning includes tokenMs, appCheckMs, httpMs, totalMs, and region', () async {
      AppDiagnosticLogService.instance.clear();
      final client = CloudFunctionsClient.forTesting(
        idTokenProvider: () async => 'test-token',
        appCheckTokenProvider: () async => null,
        transport: (uri, headers, body, timeout) async {
          await Future<void>.delayed(const Duration(milliseconds: 5050));
          return CloudFunctionsHttpResponse(
            statusCode: 200,
            body: jsonEncode({'result': {'ok': true}}),
          );
        },
      );

      final res = await client.call<Map<String, dynamic>>('requestRide', {'rideId': 'r_slow'});
      expect(res['ok'], isTrue);
      final slowLog = AppDiagnosticLogService.instance.entries
          .where((e) => e.code == 'slow-call')
          .toList();
      expect(slowLog, isNotEmpty);
      expect(slowLog.last.details, contains('tokenMs='));
      expect(slowLog.last.details, contains('appCheckMs='));
      expect(slowLog.last.details, contains('httpMs='));
      expect(slowLog.last.details, contains('totalMs='));
      expect(slowLog.last.details, contains('region=us-central1'));
    });
  });
}
