import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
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
  });
}
