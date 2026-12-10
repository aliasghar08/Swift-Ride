import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

typedef StorageUploadTransport = Future<StorageHttpResponse> Function(
  String method,
  Uri uri,
  Map<String, String> headers,
  Uint8List? bytes,
);

class StorageHttpResponse {
  final int statusCode;
  final String body;

  const StorageHttpResponse({
    required this.statusCode,
    required this.body,
  });
}

/// Pure-Dart REST client for Firebase Cloud Storage.
///
/// Replaces the `firebase_storage` Flutter plugin with direct `dart:io`
/// `HttpClient` streaming uploads and `Authorization: Firebase <idToken>`
/// so `storage.rules` enforcement and download token URLs stay identical.
class FirebaseStorageHttpClient {
  FirebaseStorageHttpClient._internal({
    StorageUploadTransport? transport,
    Future<String?> Function()? idTokenProvider,
    String? Function()? bucketProvider,
  })  : _transport = transport,
        _idTokenProvider = idTokenProvider,
        _bucketProvider = bucketProvider;

  static final FirebaseStorageHttpClient instance =
      FirebaseStorageHttpClient._internal();

  @visibleForTesting
  factory FirebaseStorageHttpClient.forTesting({
    StorageUploadTransport? transport,
    Future<String?> Function()? idTokenProvider,
    String? Function()? bucketProvider,
  }) {
    return FirebaseStorageHttpClient._internal(
      transport: transport,
      idTokenProvider: idTokenProvider,
      bucketProvider: bucketProvider,
    );
  }

  static const String defaultBucket = 'swift-ride-5ab75.firebasestorage.app';

  final StorageUploadTransport? _transport;
  final Future<String?> Function()? _idTokenProvider;
  final String? Function()? _bucketProvider;
  HttpClient? _sharedClient;

  /// Resolves the active Firebase Storage bucket from `Firebase.app().options`
  /// with fallback to [defaultBucket] (`swift-ride-5ab75.firebasestorage.app`).
  String get resolvedBucket {
    if (_bucketProvider != null) {
      final custom = _bucketProvider();
      if (custom != null && custom.isNotEmpty) return custom;
    }
    try {
      if (Firebase.apps.isNotEmpty) {
        final configured = Firebase.app().options.storageBucket;
        if (configured != null && configured.isNotEmpty) {
          return configured;
        }
      }
    } catch (_) {}
    return defaultBucket;
  }

  HttpClient get _httpClient =>
      _sharedClient ??= (HttpClient()..idleTimeout = const Duration(seconds: 15));

  /// Uploads a local [file] to [storagePath] and returns its public download URL.
  Future<String> uploadFile({
    required String storagePath,
    required File file,
    String contentType = 'image/jpeg',
    void Function(double progress)? onProgress,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final encodedName = Uri.encodeComponent(storagePath);
    final bucket = resolvedBucket;
    final uri = Uri.parse(
      'https://firebasestorage.googleapis.com/v0/b/$bucket/o?uploadType=media&name=$encodedName',
    );
    final headers = await _buildAuthHeaders(contentType: contentType);

    final StorageHttpResponse response;
    if (_transport != null) {
      final bytes = await file.readAsBytes();
      onProgress?.call(0.5);
      response = await _transport('POST', uri, headers, bytes);
      onProgress?.call(1.0);
    } else {
      final totalBytes = await file.length();
      final request = await _httpClient.postUrl(uri).timeout(timeout);
      headers.forEach((k, v) => request.headers.set(k, v));
      request.contentLength = totalBytes;

      var uploaded = 0;
      await for (final chunk in file.openRead()) {
        request.add(chunk);
        uploaded += chunk.length;
        if (totalBytes > 0 && onProgress != null) {
          onProgress((uploaded / totalBytes).clamp(0.0, 1.0));
        }
      }
      final httpResponse = await request.close().timeout(timeout);
      final body = await httpResponse.transform(utf8.decoder).join().timeout(timeout);
      response = StorageHttpResponse(
        statusCode: httpResponse.statusCode,
        body: body,
      );
    }

    return _parseDownloadUrl(storagePath, response);
  }

  /// Uploads raw [bytes] to [storagePath] and returns its public download URL.
  Future<String> uploadBytes({
    required String storagePath,
    required Uint8List bytes,
    String contentType = 'image/jpeg',
    void Function(double progress)? onProgress,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final encodedName = Uri.encodeComponent(storagePath);
    final bucket = resolvedBucket;
    final uri = Uri.parse(
      'https://firebasestorage.googleapis.com/v0/b/$bucket/o?uploadType=media&name=$encodedName',
    );
    final headers = await _buildAuthHeaders(contentType: contentType);

    final StorageHttpResponse response;
    if (_transport != null) {
      onProgress?.call(0.5);
      response = await _transport('POST', uri, headers, bytes);
      onProgress?.call(1.0);
    } else {
      final request = await _httpClient.postUrl(uri).timeout(timeout);
      headers.forEach((k, v) => request.headers.set(k, v));
      request.contentLength = bytes.length;
      request.add(bytes);
      onProgress?.call(0.8);

      final httpResponse = await request.close().timeout(timeout);
      final body = await httpResponse.transform(utf8.decoder).join().timeout(timeout);
      onProgress?.call(1.0);
      response = StorageHttpResponse(
        statusCode: httpResponse.statusCode,
        body: body,
      );
    }

    return _parseDownloadUrl(storagePath, response);
  }

  /// Deletes the object at [storagePath] from Firebase Storage.
  Future<void> deleteFile(
    String storagePath, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final encodedName = Uri.encodeComponent(storagePath);
    final bucket = resolvedBucket;
    final uri = Uri.parse(
      'https://firebasestorage.googleapis.com/v0/b/$bucket/o/$encodedName',
    );
    final headers = await _buildAuthHeaders();

    if (_transport != null) {
      final response = await _transport('DELETE', uri, headers, null);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Firebase Storage delete failed (${response.statusCode}): ${response.body}',
          uri: uri,
        );
      }
      return;
    }

    final request = await _httpClient.deleteUrl(uri).timeout(timeout);
    headers.forEach((k, v) => request.headers.set(k, v));
    final response = await request.close().timeout(timeout);
    final body = await response.transform(utf8.decoder).join().timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        'Firebase Storage delete failed (${response.statusCode}): $body',
        uri: uri,
      );
    }
  }

  String _parseDownloadUrl(String storagePath, StorageHttpResponse response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        'Firebase Storage upload failed (${response.statusCode}): ${response.body}',
      );
    }

    String? firstToken;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final rawTokens = decoded['downloadTokens']?.toString() ?? '';
        final parts = rawTokens
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (parts.isNotEmpty) {
          firstToken = parts.first;
        }
      }
    } catch (_) {}

    final encodedPath = Uri.encodeComponent(storagePath);
    final bucket = resolvedBucket;
    if (firstToken != null) {
      return 'https://firebasestorage.googleapis.com/v0/b/$bucket/o/$encodedPath?alt=media&token=$firstToken';
    }
    return 'https://firebasestorage.googleapis.com/v0/b/$bucket/o/$encodedPath?alt=media';
  }

  Future<Map<String, String>> _buildAuthHeaders({String? contentType}) async {
    final headers = <String, String>{};
    if (contentType != null) {
      headers['Content-Type'] = contentType;
    }
    final idToken = await _resolveIdToken();
    if (idToken != null && idToken.isNotEmpty) {
      headers['Authorization'] = 'Firebase $idToken';
    }
    return headers;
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
}
