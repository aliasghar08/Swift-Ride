import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import '../../core/network/network_connectivity_service.dart';
import '../../core/services/app_diagnostic_log_service.dart';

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
    Future<String?> Function({bool forceRefresh})? refreshingIdTokenProvider,
    Future<String?> Function()? appCheckTokenProvider,
  })  : _transport = transport,
        _idTokenProvider = idTokenProvider,
        _refreshingIdTokenProvider = refreshingIdTokenProvider,
        _appCheckTokenProvider = appCheckTokenProvider;

  static final CloudFunctionsClient instance = CloudFunctionsClient._internal();

  /// Creates an isolated instance for unit tests with injectable transport and tokens.
  @visibleForTesting
  factory CloudFunctionsClient.forTesting({
    CloudFunctionsTransport? transport,
    Future<String?> Function()? idTokenProvider,
    Future<String?> Function({bool forceRefresh})? refreshingIdTokenProvider,
    Future<String?> Function()? appCheckTokenProvider,
  }) {
    return CloudFunctionsClient._internal(
      transport: transport,
      idTokenProvider: idTokenProvider,
      refreshingIdTokenProvider: refreshingIdTokenProvider,
      appCheckTokenProvider: appCheckTokenProvider,
    );
  }

  static const String projectId = 'swift-ride-5ab75';
  static const String defaultRegion = 'us-central1';
  static const String asiaSouth1Region = 'asia-south1';
  static const Set<String> authenticatedDispatchCallables = {
    'requestRide',
    'submitOffer',
    'acceptOffer',
    'acceptPoolOffer',
    'updateRideStatus',
    'toggleOnline',
  };
  static const Set<String> appCheckEnforcedCallables = {
    'conversationalAssistant',
    'safetyCheckIn',
    'getCaptainCoPilotAdvice',
    'routeOptimizer',
    'generateEarningsInsight',
    'predictVehicleMaintenance',
  };

  final CloudFunctionsTransport? _transport;
  final Future<String?> Function()? _idTokenProvider;
  final Future<String?> Function({bool forceRefresh})? _refreshingIdTokenProvider;
  final Future<String?> Function()? _appCheckTokenProvider;

  HttpClient? _sharedClient;

  HttpClient get _httpClient => _sharedClient ??= (HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 15));

  void _resetHttpClient() {
    final existing = _sharedClient;
    _sharedClient = null;
    try {
      existing?.close(force: true);
    } catch (_) {}
  }

  /// Invokes a Firebase Callable Cloud Function and returns its `result` payload.
  /// When targeting `asia-south1`, automatically falls back to `us-central1`
  /// on `not-found` / `unimplemented` (HTTP 404).
  Future<T> call<T>(
    String functionName, [
    Map<String, dynamic>? payload,
    Duration? timeout,
    String region = defaultRegion,
  ]) async {
    final effectiveTimeout = timeout ??
        (authenticatedDispatchCallables.contains(functionName)
            ? const Duration(seconds: 30)
            : const Duration(seconds: 25));
    try {
      return await _invokeRegion<T>(
        functionName,
        payload,
        effectiveTimeout,
        region,
      );
    } on AppFunctionException catch (e) {
      final canFallback = region != defaultRegion &&
          (e.code == 'not-found' ||
              e.code == 'unimplemented' ||
              e.httpStatus == 404);
      if (canFallback) {
        return _invokeRegion<T>(functionName, payload, effectiveTimeout, defaultRegion);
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

    final totalStopwatch = Stopwatch()..start();
    if (authenticatedDispatchCallables.contains(functionName)) {
      final definitelyOffline =
          await NetworkConnectivityService.instance.isDefinitelyOffline();
      if (definitelyOffline) {
        throw AppFunctionException(
          code: 'unavailable',
          message:
              'You appear to be offline. Please check your internet connection and try again.',
          details: 'phase=connectivity_preflight',
        );
      }
    }

    final authStopwatch = Stopwatch()..start();
    final idToken = await _resolveIdToken(
      forceRefresh: false,
      requireAuthenticated: authenticatedDispatchCallables.contains(functionName),
      functionName: functionName,
    );
    authStopwatch.stop();
    if (idToken != null && idToken.isNotEmpty) {
      headers['Authorization'] = 'Bearer $idToken';
    }

    final appCheckStopwatch = Stopwatch()..start();
    final appCheckToken = await _resolveAppCheckToken(functionName: functionName);
    appCheckStopwatch.stop();
    if (appCheckToken != null && appCheckToken.isNotEmpty) {
      headers['X-Firebase-AppCheck'] = appCheckToken;
    }

    final encodedBody = jsonEncode({'data': payload ?? <String, dynamic>{}});

    final stopwatch = Stopwatch()..start();
    CloudFunctionsHttpResponse response;
    try {
      response =
          await _sendPost(uri, headers, encodedBody, timeout, functionName);
    } on AppFunctionException catch (e) {
      if (e.code == 'deadline-exceeded' || e.code == 'unavailable') {
        throw AppFunctionException(
          code: e.code,
          message: e.message,
          httpStatus: e.httpStatus,
          details:
              'region=$region tokenMs=${authStopwatch.elapsedMilliseconds} '
              'appCheckMs=${appCheckStopwatch.elapsedMilliseconds} '
              'httpMs=${stopwatch.elapsedMilliseconds} '
              'totalMs=${totalStopwatch.elapsedMilliseconds}',
        );
      }
      rethrow;
    }

    Map<String, dynamic>? decoded = _tryDecodeJsonMap(response.body);

    // On HTTP 401 from Firebase onCall JSON (ONCALL_UNAUTHENTICATED), force-refresh once and retry.
    // Do NOT retry Cloud Run IAM HTML/text rejections (CLOUD_RUN_IAM_403 / CLOUD_RUN_IAM_401).
    bool didRetryWithFreshToken = false;
    if (response.statusCode == 401 && _isOnCallUnauthenticated(decoded)) {
      debugPrint('[AUTH_DIAG] ONCALL_UNAUTHENTICATED fn=$functionName region=$region status=401 retrying=true');
      AppDiagnosticLogService.instance.logWarning(
        tag: DiagnosticTag.auth,
        code: 'http-401-retry',
        httpStatus: 401,
        shortMessage: '$functionName returned 401; refreshing token and retrying.',
      );
      final refreshedToken = await _resolveIdToken(
        forceRefresh: true,
        requireAuthenticated: authenticatedDispatchCallables.contains(functionName),
        functionName: functionName,
      );
      if (refreshedToken != null && refreshedToken.isNotEmpty) {
        didRetryWithFreshToken = true;
        final retryHeaders = Map<String, String>.from(headers)
          ..['Authorization'] = 'Bearer $refreshedToken';
        response = await _sendPost(
          uri,
          retryHeaders,
          encodedBody,
          timeout,
          functionName,
        );
        decoded = _tryDecodeJsonMap(response.body);
      }
    }

    if (decoded != null && decoded['error'] is Map) {
      final err = Map<String, dynamic>.from(decoded['error'] as Map);
      final rawStatus = err['status']?.toString() ?? _httpStatusToCode(response.statusCode);
      final normalizedCode = _normalizeErrorCode(rawStatus);
      final message = err['message']?.toString() ?? 'Cloud Function $functionName failed.';
      final lowerMsg = message.toLowerCase();
      final isAppCheckReject = lowerMsg.contains('app check') ||
          lowerMsg.contains('appcheck') ||
          (appCheckEnforcedCallables.contains(functionName) &&
              didRetryWithFreshToken &&
              idToken != null &&
              idToken.isNotEmpty &&
              (response.statusCode == 401 || normalizedCode == 'unauthenticated'));
      if (isAppCheckReject) {
        debugPrint(
          '[AUTH_DIAG] APP_CHECK_REJECT fn=$functionName region=$region '
          'hadAppCheck=${headers.containsKey('X-Firebase-AppCheck')} status=${response.statusCode}',
        );
        AppDiagnosticLogService.instance.logError(
          tag: DiagnosticTag.appcheck,
          code: 'app-check-failed',
          httpStatus: response.statusCode,
          shortMessage: 'App Check rejected $functionName (${stopwatch.elapsedMilliseconds}ms).',
        );
        throw AppFunctionException(
          code: 'app-check-failed',
          message: 'Device verification (App Check) failed for $functionName. Please retry or update Google Play Services.',
          details: err['details'],
          httpStatus: response.statusCode,
        );
      }
      if (response.statusCode == 401 || normalizedCode == 'unauthenticated') {
        debugPrint('[AUTH_DIAG] ONCALL_UNAUTHENTICATED fn=$functionName region=$region status=${response.statusCode} code=$normalizedCode');
      } else if (response.statusCode == 404 || normalizedCode == 'not-found') {
        debugPrint('[AUTH_DIAG] REGION_404 fn=$functionName region=$region status=${response.statusCode}');
      }
      AppDiagnosticLogService.instance.logError(
        tag: DiagnosticTag.http,
        code: normalizedCode,
        httpStatus: response.statusCode,
        shortMessage: '$functionName: $message',
        details: 'region=$region latencyMs=${stopwatch.elapsedMilliseconds}',
      );
      throw AppFunctionException(
        code: normalizedCode,
        message: message,
        details: err['details'],
        httpStatus: response.statusCode,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final trimmed = response.body.trim();
      final lower = trimmed.toLowerCase();
      final isHtmlOrText = trimmed.isNotEmpty && decoded == null;
      if (response.statusCode == 403 && isHtmlOrText) {
        debugPrint('[AUTH_DIAG] CLOUD_RUN_IAM_403 fn=$functionName region=$region html=${lower.contains('<html') || lower.contains('<!doctype')}');
        AppDiagnosticLogService.instance.logError(
          tag: DiagnosticTag.http,
          code: 'cloud-run-iam-403',
          httpStatus: 403,
          shortMessage: 'Cloud Run IAM rejected $functionName (HTTP 403).',
          details: 'region=$region latencyMs=${stopwatch.elapsedMilliseconds}',
        );
        throw AppFunctionException(
          code: 'permission-denied',
          message: 'Cloud Run IAM rejected $functionName (HTTP 403).',
          httpStatus: response.statusCode,
        );
      }
      if (response.statusCode == 401 && isHtmlOrText) {
        debugPrint('[AUTH_DIAG] CLOUD_RUN_IAM_401 fn=$functionName region=$region');
        AppDiagnosticLogService.instance.logError(
          tag: DiagnosticTag.http,
          code: 'cloud-run-iam-401',
          httpStatus: 401,
          shortMessage: 'Cloud Run gateway rejected token for $functionName (HTTP 401).',
          details: 'region=$region latencyMs=${stopwatch.elapsedMilliseconds}',
        );
        throw AppFunctionException(
          code: 'unauthenticated',
          message: 'Cloud Run gateway rejected token for $functionName (HTTP 401).',
          httpStatus: response.statusCode,
        );
      }
      if (response.statusCode == 404) {
        debugPrint('[AUTH_DIAG] REGION_404 fn=$functionName region=$region status=404');
      }
      final errCode = _httpStatusToCode(response.statusCode);
      AppDiagnosticLogService.instance.logError(
        tag: DiagnosticTag.http,
        code: errCode,
        httpStatus: response.statusCode,
        shortMessage: 'HTTP ${response.statusCode} calling $functionName',
        details: 'region=$region latencyMs=${stopwatch.elapsedMilliseconds}',
      );
      throw AppFunctionException(
        code: errCode,
        message: 'HTTP ${response.statusCode} calling $functionName',
        httpStatus: response.statusCode,
      );
    }

    if (stopwatch.elapsedMilliseconds > 5000) {
      AppDiagnosticLogService.instance.logWarning(
        tag: DiagnosticTag.http,
        code: 'slow-call',
        shortMessage:
            '$functionName took ${stopwatch.elapsedMilliseconds}ms (total ${totalStopwatch.elapsedMilliseconds}ms).',
        details:
            'region=$region tokenMs=${authStopwatch.elapsedMilliseconds} '
            'appCheckMs=${appCheckStopwatch.elapsedMilliseconds} '
            'httpMs=${stopwatch.elapsedMilliseconds} '
            'totalMs=${totalStopwatch.elapsedMilliseconds}',
      );
    }

    final result = decoded != null && decoded.containsKey('result')
        ? decoded['result']
        : decoded;
    return result as T;
  }

  Future<CloudFunctionsHttpResponse> _sendPost(
    Uri uri,
    Map<String, String> headers,
    String encodedBody,
    Duration timeout,
    String functionName,
  ) async {
    try {
      if (_transport != null) {
        return await _transport(uri, headers, encodedBody, timeout);
      }
      return await _postJson(uri, headers, encodedBody, timeout);
    } on TimeoutException {
      if (_transport == null) _resetHttpClient();
      throw AppFunctionException(
        code: 'deadline-exceeded',
        message: 'Cloud Function $functionName timed out after ${timeout.inSeconds}s.',
      );
    } on SocketException catch (e) {
      if (_transport == null) _resetHttpClient();
      throw AppFunctionException(
        code: 'unavailable',
        message: 'Network error calling $functionName: ${e.message}',
      );
    }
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

  Future<String?> _resolveIdToken({
    bool forceRefresh = true,
    bool requireAuthenticated = false,
    String functionName = '',
  }) async {
    if (_refreshingIdTokenProvider != null) {
      try {
        return await _refreshingIdTokenProvider(forceRefresh: forceRefresh);
      } catch (_) {
        return null;
      }
    }
    if (_idTokenProvider != null) {
      try {
        return await _idTokenProvider();
      } catch (_) {
        return null;
      }
    }
    try {
      if (Firebase.apps.isEmpty) return null;
      User? user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        try {
          user = await FirebaseAuth.instance
              .authStateChanges()
              .firstWhere((u) => u != null)
              .timeout(const Duration(seconds: 4));
        } catch (_) {}
      }
      if (user == null) {
        debugPrint('[AUTH_DIAG] LOCAL_NULL_USER fn=$functionName requireAuth=$requireAuthenticated');
        if (requireAuthenticated) {
          throw const AppFunctionException(
            code: 'unauthenticated',
            message: 'Please sign in again to submit an offer.',
            httpStatus: null,
          );
        }
        return null;
      }
      try {
        return await user.getIdToken(forceRefresh);
      } catch (e) {
        String? cached;
        try {
          cached = await user.getIdToken(false);
        } catch (_) {}
        final remainingSec = cached != null ? _remainingJwtSeconds(cached) : null;
        debugPrint(
          '[AUTH_DIAG] TOKEN_REFRESH_FAIL fn=$functionName uid=${user.uid} '
          'isAnonymous=${user.isAnonymous} cachedLen=${cached?.length ?? 0} '
          'expRemainingSec=${remainingSec ?? 'unknown'} err=${e.runtimeType}',
        );
        if (cached != null &&
            cached.isNotEmpty &&
            remainingSec != null &&
            remainingSec >= 30) {
          return cached;
        }
        if (requireAuthenticated) {
          throw const AppFunctionException(
            code: 'unauthenticated',
            message: 'Session token expired. Please sign in again.',
            httpStatus: null,
          );
        }
        return null;
      }
    } on AppFunctionException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _resolveAppCheckToken({String functionName = ''}) async {
    if (_appCheckTokenProvider != null) {
      try {
        return await _appCheckTokenProvider();
      } catch (e) {
        debugPrint('[AUTH_DIAG] APP_CHECK_FAIL fn=$functionName provider=custom err=${e.runtimeType}');
        return null;
      }
    }
    try {
      final token = await FirebaseAppCheck.instance
          .getToken()
          .timeout(const Duration(seconds: 2));
      if (token == null || token.isEmpty) {
        debugPrint('[AUTH_DIAG] APP_CHECK_FAIL fn=$functionName token=null');
      }
      return token;
    } catch (e) {
      debugPrint('[AUTH_DIAG] APP_CHECK_FAIL fn=$functionName err=${e.runtimeType}');
      return null;
    }
  }

  static Map<String, dynamic>? _tryDecodeJsonMap(String body) {
    if (body.trim().isEmpty) return null;
    try {
      final raw = jsonDecode(body);
      if (raw is Map<String, dynamic>) return raw;
      if (raw is Map) return Map<String, dynamic>.from(raw);
    } catch (_) {}
    return null;
  }

  static bool _isOnCallUnauthenticated(Map<String, dynamic>? decoded) {
    if (decoded == null) return false;
    final err = decoded['error'];
    if (err is! Map) return false;
    final status = err['status']?.toString().toUpperCase() ?? '';
    return status == 'UNAUTHENTICATED' || status.isEmpty;
  }

  static int? _remainingJwtSeconds(String jwt) {
    try {
      final parts = jwt.split('.');
      if (parts.length != 3) return null;
      final normalized = base64Url.normalize(parts[1]);
      final payloadJson = utf8.decode(base64Url.decode(normalized));
      final payload = jsonDecode(payloadJson);
      if (payload is! Map) return null;
      final exp = payload['exp'];
      if (exp is! num) return null;
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return exp.toInt() - nowSec;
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
