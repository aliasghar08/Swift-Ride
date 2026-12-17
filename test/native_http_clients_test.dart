import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/services/native/cloud_functions_client.dart';
import 'package:swiftride/services/native/firebase_storage_http_client.dart';

void main() {
  group('CloudFunctionsClient Unit Tests', () {
    test('attaches Bearer + AppCheck headers, wraps payload in {"data": ...}, and unwraps {"result": ...}', () async {
      late Uri capturedUri;
      late Map<String, String> capturedHeaders;
      late Map<String, dynamic> capturedBody;

      final client = CloudFunctionsClient.forTesting(
        idTokenProvider: () async => 'test_id_token_123',
        appCheckTokenProvider: () async => 'test_appcheck_456',
        transport: (uri, headers, body, timeout) async {
          capturedUri = uri;
          capturedHeaders = headers;
          capturedBody = Map<String, dynamic>.from(jsonDecode(body) as Map);
          return CloudFunctionsHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'result': {'success': true, 'rideId': 'ride_abc'},
            }),
          );
        },
      );

      final result = await client.call<Map<String, dynamic>>(
        'requestRide',
        {'offeredFare': 350},
      );

      expect(
        capturedUri.toString(),
        'https://us-central1-swift-ride-5ab75.cloudfunctions.net/requestRide',
      );
      expect(capturedHeaders['Authorization'], 'Bearer test_id_token_123');
      expect(capturedHeaders['X-Firebase-AppCheck'], 'test_appcheck_456');
      expect(capturedBody['data'], {'offeredFare': 350});
      expect(result['rideId'], 'ride_abc');
    });

    test('supports custom region (e.g. asia-south1) and maps error JSON to AppFunctionException', () async {
      late Uri capturedUri;
      final client = CloudFunctionsClient.forTesting(
        idTokenProvider: () async => null,
        appCheckTokenProvider: () async => null,
        transport: (uri, headers, body, timeout) async {
          capturedUri = uri;
          return CloudFunctionsHttpResponse(
            statusCode: 412,
            body: jsonEncode({
              'error': {
                'status': 'FAILED_PRECONDITION',
                'message': 'CNIC verification required before going online.',
                'details': {'code': 'CNIC_REQUIRED'},
              },
            }),
          );
        },
      );

      await expectLater(
        () => client.call<Map<String, dynamic>>(
          'resolveSocialSession',
          {'provider': 'google'},
          const Duration(seconds: 10),
          'asia-south1',
        ),
        throwsA(
          isA<AppFunctionException>()
              .having((e) => e.code, 'code', 'failed-precondition')
              .having((e) => e.message, 'message', 'CNIC verification required before going online.')
              .having((e) => e.httpStatus, 'httpStatus', 412),
        ),
      );
      expect(
        capturedUri.toString(),
        'https://asia-south1-swift-ride-5ab75.cloudfunctions.net/resolveSocialSession',
      );
    });

    test('retries once with refreshed Bearer token on HTTP 401', () async {
      var callCount = 0;
      final seenAuthHeaders = <String?>[];
      final client = CloudFunctionsClient.forTesting(
        refreshingIdTokenProvider: ({bool forceRefresh = false}) async {
          return callCount == 0 ? 'stale_token' : 'fresh_token';
        },
        appCheckTokenProvider: () async => 'appcheck_tok',
        transport: (uri, headers, body, timeout) async {
          callCount++;
          seenAuthHeaders.add(headers['Authorization']);
          if (callCount == 1) {
            return const CloudFunctionsHttpResponse(
              statusCode: 401,
              body: '{"error":{"status":"UNAUTHENTICATED","message":"Unauthorized"}}',
            );
          }
          return CloudFunctionsHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'result': {'success': true, 'status': 'ACCEPTED'},
            }),
          );
        },
      );

      final res = await client.call<Map<String, dynamic>>(
        'submitOffer',
        {'rideId': 'ride_1', 'offeredFare': 250},
      );

      expect(callCount, 2);
      expect(seenAuthHeaders, ['Bearer stale_token', 'Bearer fresh_token']);
      expect(res['status'], 'ACCEPTED');
    });

    test('does not retry Cloud Run IAM 403 HTML rejection and surfaces permission-denied', () async {
      int calls = 0;
      final client = CloudFunctionsClient.forTesting(
        idTokenProvider: () async => 'valid_jwt',
        transport: (uri, headers, body, timeout) async {
          calls++;
          return const CloudFunctionsHttpResponse(
            statusCode: 403,
            body: '<html><head><title>403 Forbidden</title></head><body>Your client does not have permission</body></html>',
          );
        },
      );

      await expectLater(
        () => client.call<Map<String, dynamic>>('submitOffer', {'rideId': 'r1'}),
        throwsA(
          isA<AppFunctionException>()
              .having((e) => e.code, 'code', 'permission-denied')
              .having((e) => e.httpStatus, 'httpStatus', 403),
        ),
      );
      expect(calls, 1);
    });

    test('does not retry Cloud Run gateway 401 non-JSON rejection', () async {
      int calls = 0;
      final client = CloudFunctionsClient.forTesting(
        idTokenProvider: () async => 'valid_jwt',
        transport: (uri, headers, body, timeout) async {
          calls++;
          return const CloudFunctionsHttpResponse(
            statusCode: 401,
            body: 'The access token could not be verified.',
          );
        },
      );

      await expectLater(
        () => client.call<Map<String, dynamic>>('updateDriverLocation', {}),
        throwsA(
          isA<AppFunctionException>()
              .having((e) => e.code, 'code', 'unauthenticated')
              .having((e) => e.httpStatus, 'httpStatus', 401),
        ),
      );
      expect(calls, 1);
    });

    test('maps persistent 401 on App-Check-enforced callable to app-check-failed', () async {
      int calls = 0;
      final client = CloudFunctionsClient.forTesting(
        refreshingIdTokenProvider: ({bool forceRefresh = true}) async => 'valid_jwt',
        appCheckTokenProvider: () async => 'bad_app_check',
        transport: (uri, headers, body, timeout) async {
          calls++;
          return CloudFunctionsHttpResponse(
            statusCode: 401,
            body: jsonEncode({
              'error': {'status': 'UNAUTHENTICATED', 'message': 'Unauthenticated'},
            }),
          );
        },
      );

      await expectLater(
        () => client.call<Map<String, dynamic>>('routeOptimizer', {}),
        throwsA(
          isA<AppFunctionException>()
              .having((e) => e.code, 'code', 'app-check-failed')
              .having((e) => e.httpStatus, 'httpStatus', 401),
        ),
      );
      expect(calls, 2);
    });

    test('keeps unauthenticated on persistent 401 for non-AppCheck callables', () async {
      int calls = 0;
      final client = CloudFunctionsClient.forTesting(
        refreshingIdTokenProvider: ({bool forceRefresh = true}) async => 'revoked_jwt',
        transport: (uri, headers, body, timeout) async {
          calls++;
          return CloudFunctionsHttpResponse(
            statusCode: 401,
            body: jsonEncode({
              'error': {'status': 'UNAUTHENTICATED', 'message': 'Unauthenticated'},
            }),
          );
        },
      );

      await expectLater(
        () => client.call<Map<String, dynamic>>('submitOffer', {}),
        throwsA(
          isA<AppFunctionException>()
              .having((e) => e.code, 'code', 'unauthenticated')
              .having((e) => e.httpStatus, 'httpStatus', 401),
        ),
      );
      expect(calls, 2);
    });
  });

  group('FirebaseStorageHttpClient Unit Tests', () {
    test('uploads bytes with Firebase idToken and parses downloadTokens into public download URL', () async {
      late String capturedMethod;
      late Uri capturedUri;
      late Map<String, String> capturedHeaders;
      double lastProgress = 0;

      final client = FirebaseStorageHttpClient.forTesting(
        idTokenProvider: () async => 'firebase_jwt_token',
        transport: (method, uri, headers, bytes) async {
          capturedMethod = method;
          capturedUri = uri;
          capturedHeaders = headers;
          return StorageHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'name': 'drivers/drv_1/documents/CNIC_FRONT.jpg',
              'downloadTokens': 'tok-111,tok-222',
            }),
          );
        },
      );

      final url = await client.uploadBytes(
        storagePath: 'drivers/drv_1/documents/CNIC_FRONT.jpg',
        bytes: Uint8List.fromList([1, 2, 3, 4]),
        contentType: 'image/jpeg',
        onProgress: (p) => lastProgress = p,
      );

      expect(capturedMethod, 'POST');
      expect(
        capturedUri.toString(),
        'https://firebasestorage.googleapis.com/v0/b/swift-ride-5ab75.firebasestorage.app/o?uploadType=media&name=drivers%2Fdrv_1%2Fdocuments%2FCNIC_FRONT.jpg',
      );
      expect(capturedHeaders['Authorization'], 'Firebase firebase_jwt_token');
      expect(capturedHeaders['Content-Type'], 'image/jpeg');
      expect(lastProgress, 1.0);
      expect(
        url,
        'https://firebasestorage.googleapis.com/v0/b/swift-ride-5ab75.firebasestorage.app/o/drivers%2Fdrv_1%2Fdocuments%2FCNIC_FRONT.jpg?alt=media&token=tok-111',
      );
    });

    test('uses dynamic storageBucket when provided and formats .firebasestorage.app URLs', () async {
      late Uri capturedUri;
      final client = FirebaseStorageHttpClient.forTesting(
        bucketProvider: () => 'custom-project.firebasestorage.app',
        idTokenProvider: () async => 'tok',
        transport: (method, uri, headers, bytes) async {
          capturedUri = uri;
          return StorageHttpResponse(
            statusCode: 200,
            body: jsonEncode({'downloadTokens': 'tok-abc'}),
          );
        },
      );

      final url = await client.uploadBytes(
        storagePath: 'users/u_2/avatar.jpg',
        bytes: Uint8List.fromList([7, 8, 9]),
      );

      expect(
        capturedUri.toString(),
        'https://firebasestorage.googleapis.com/v0/b/custom-project.firebasestorage.app/o?uploadType=media&name=users%2Fu_2%2Favatar.jpg',
      );
      expect(
        url,
        'https://firebasestorage.googleapis.com/v0/b/custom-project.firebasestorage.app/o/users%2Fu_2%2Favatar.jpg?alt=media&token=tok-abc',
      );
    });

    test('deleteFile issues DELETE request with Firebase idToken', () async {
      late String capturedMethod;
      late Uri capturedUri;

      final client = FirebaseStorageHttpClient.forTesting(
        idTokenProvider: () async => 'firebase_jwt_token',
        transport: (method, uri, headers, bytes) async {
          capturedMethod = method;
          capturedUri = uri;
          return const StorageHttpResponse(statusCode: 204, body: '');
        },
      );

      await client.deleteFile('users/u_1/avatar.jpg');
      expect(capturedMethod, 'DELETE');
      expect(
        capturedUri.toString(),
        'https://firebasestorage.googleapis.com/v0/b/swift-ride-5ab75.firebasestorage.app/o/users%2Fu_1%2Favatar.jpg',
      );
    });
  });
}
