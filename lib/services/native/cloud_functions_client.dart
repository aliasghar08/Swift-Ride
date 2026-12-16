import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Typed exception thrown when a Firebase Cloud Function returns an error
/// response or fails at the transport layer.
class AppFunctionException implements Exception {
  final String code;
  final String message;
  final dynamic details;
  final int? httpStatus;

  const AppFunctionException({
    required this.code,
    required this.message,
    this.details,
    this.httpStatus,
  });

  @override
  String toString() => 'AppFunctionException($code): $message';
}

/// Raw HTTP response representation used internally and by unit tests.
class CloudFunctionsHttpResponse {
  final int statusCode;
  final String body;

  const CloudFunctionsHttpResponse({
    required this.statusCode,
    required this.body,
  });
}

typedef CloudFunctionsTransport = Future<CloudFunctionsHttpResponse> Function(
  Uri uri,
  Map<String, String> headers,
  String body,
  Duration timeout,
);

/// Pure-Dart HTTP/2-capable client for Firebase Callable Cloud Functions (v2).
///
/// Replaces the `cloud_functions` Flutter plugin to eliminate MethodChannel
/// serialization overhead and reduce native binary size.
class CloudFunctionsClient {
  CloudFunctionsClient._internal({
    CloudFunctionsTransport? transport,
    Future<String?> Function()? idTokenProvider,
    Future<String?> Function()? appCheckTokenProvider,
  })  : _transport = transport,
        _idTokenProvider = idTokenProvider,
        _appCheckTokenProvider = appCheckTokenProvider;

  static final CloudFunctionsClient instance = CloudFunctionsClient._internal();

  /// Creates an isolated instance for unit tests with injectable transport and tokens.
  @visibleForTesting
  factory CloudFunctionsClient.forTesting({
    CloudFunctionsTransport? transport,
    Future<String?> Function()? idTokenProvider,
    Future<String?> Function()? appCheckTokenProvider,
  }) {
    return CloudFunctionsClient._internal(
      transport: transport,
      idTokenProvider: idTokenProvider,
      appCheckTokenProvider: appCheckTokenProvider,
    );
  }

  static const String projectId = 'swift-ride-5ab75';
  static const String defaultRegion = 'us-central1';
  static const String asiaSouth1Region = 'asia-south1';
  static const Set<String> asiaSouth1Callables = {
    'requestRide',
    'submitOffer',
    'acceptOffer',
    'acceptPoolOffer',
    'updateRideStatus',
    'toggleOnline',
  };

  final CloudFunctionsTransport? _transport;
  final Future<String?> Function()? _idTokenProvider;
  final Future<String?> Function()? _appCheckTokenProvider;

  HttpClient? _sharedClient;

  HttpClient get _httpClient =>
      _sharedClient ??= (HttpClient()..idleTimeout = const Duration(seconds: 15));

  /// Invokes a Firebase Callable Cloud Function and returns its `result` payload.
  /// When targeting `asia-south1`, automatically falls back to `us-central1`
  /// on `not-found` / `unimplemented` (HTTP 404).
  Future<T> call<T>(
    String functionName, [
    Map<String, dynamic>? payload,
    Duration timeout = const Duration(seconds: 20),
    String region = defaultRegion,
  ]) async {
    try {
      return await _invokeRegion<T>(
        functionName,
        payload,
        timeout,
        region,
      );
    } on AppFunctionException catch (e) {
      final canFallback = region != defaultRegion &&
          (e.code == 'not-found' ||
              e.code == 'unimplemented' ||
              e.httpStatus == 404);
      if (canFallback) {
        return _invokeRegion<T>(functionName, payload, timeout, defaultRegion);
      }
      rethrow;
    }
  }

  Future<T> _invokeRegion<T>(
    String functionName,
    Map<String, dynamic>? payload,
    Duration timeout,
    String region,
  ) async {
    final uri = Uri.parse(
      'https://$region-$projectId.cloudfunctions.net/$functionName',
    );

    final headers = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
    };

    final idToken = await _resolveIdToken();
    if (idToken != null && idToken.isNotEmpty) {
      headers['Authorization'] = 'Bearer $idToken';
    }

    final appCheckToken = await _resolveAppCheckToken();
    if (appCheckToken != null && appCheckToken.isNotEmpty) {
      headers['X-Firebase-AppCheck'] = appCheckToken;
    }

    final encodedBody = jsonEncode({'data': payload ?? <String, dynamic>{}});

    final CloudFunctionsHttpResponse response;
    try {
      if (_transport != null) {
        response = await _transport(uri, headers, encodedBody, timeout);
      } else {
        response = await _postJson(uri, headers, encodedBody, timeout);
      }
    } on TimeoutException {
      throw AppFunctionException(
        code: 'deadline-exceeded',
        message: 'Cloud Function $functionName timed out after ${timeout.inSeconds}s.',
      );
    } on SocketException catch (e) {
      throw AppFunctionException(
        code: 'unavailable',
        message: 'Network error calling $functionName: ${e.message}',
      );
    }

    Map<String, dynamic>? decoded;
    if (response.body.trim().isNotEmpty) {
      try {
        final raw = jsonDecode(response.body);
        if (raw is Map<String, dynamic>) {
          decoded = raw;
        } else if (raw is Map) {
          decoded = Map<String, dynamic>.from(raw);
        }
      } catch (_) {
        // Non-JSON error body handled below via HTTP status code.
      }
    }

    if (decoded != null && decoded['error'] is Map) {
      final err = Map<String, dynamic>.from(decoded['error'] as Map);
      final rawStatus = err['status']?.toString() ?? _httpStatusToCode(response.statusCode);
      final normalizedCode = _normalizeErrorCode(rawStatus);
      final message = err['message']?.toString() ?? 'Cloud Function $functionName failed.';
      throw AppFunctionException(
        code: normalizedCode,
        message: message,
        details: err['details'],
        httpStatus: response.statusCode,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppFunctionException(
        code: _httpStatusToCode(response.statusCode),
        message: 'HTTP ${response.statusCode} calling $functionName',
        httpStatus: response.statusCode,
      );
    }

    final result = decoded != null && decoded.containsKey('result')
        ? decoded['result']
        : decoded;
    return result as T;
  }

  Future<CloudFunctionsHttpResponse> _postJson(
    Uri uri,
    Map<String, String> headers,
    String body,
    Duration timeout,
  ) async {
    final request = await _httpClient.postUrl(uri).timeout(timeout);
    headers.forEach((key, value) {
      request.headers.set(key, value);
    });
    final bytes = utf8.encode(body);
    request.contentLength = bytes.length;
    request.add(bytes);

    final response = await request.close().timeout(timeout);
    final responseBody = await response.transform(utf8.decoder).join().timeout(timeout);
    return CloudFunctionsHttpResponse(
      statusCode: response.statusCode,
      body: responseBody,
    );
  }

  Future<String?> _resolveIdToken() async {
    if (_idTokenProvider != null) {
      try {
        return await _idTokenProvider();
      } catch (_) {
        return null;
      }
    }
    try {
      return await FirebaseAuth.instance.currentUser?.getIdToken();
    } catch (_) {
      return null;
    }
  }

  Future<String?> _resolveAppCheckToken() async {
    if (_appCheckTokenProvider != null) {
      try {
        return await _appCheckTokenProvider();
      } catch (_) {
        return null;
      }
    }
    try {
      return await FirebaseAppCheck.instance
          .getToken()
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      return null;
    }
  }

  static String _normalizeErrorCode(String raw) {
    final lower = raw.trim().toLowerCase().replaceAll('_', '-');
    return lower.isEmpty ? 'internal' : lower;
  }

  static String _httpStatusToCode(int statusCode) {
    switch (statusCode) {
      case 400:
        return 'invalid-argument';
      case 401:
        return 'unauthenticated';
      case 403:
        return 'permission-denied';
      case 404:
        return 'not-found';
      case 409:
        return 'already-exists';
      case 412:
        return 'failed-precondition';
      case 429:
        return 'resource-exhausted';
      case 504:
        return 'deadline-exceeded';
      case 503:
        return 'unavailable';
      default:
        return 'internal';
    }
  }
}
