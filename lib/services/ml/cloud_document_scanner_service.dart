import 'dart:convert';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../../core/constants/app_constants.dart';
import '../../presentation/common/ai_consent_dialog.dart';

/// Result returned from `verifyDriverDocument` (`action: 'extract'`).
class CloudDocumentExtractionResult {
  final String docType;
  final Map<String, dynamic> extractedFields;
  final Map<String, double> fieldConfidence;
  final double confidence;
  final bool isPhysicalCard;
  final bool isExpired;
  final String? qualityWarning;

  const CloudDocumentExtractionResult({
    required this.docType,
    required this.extractedFields,
    required this.fieldConfidence,
    required this.confidence,
    required this.isPhysicalCard,
    required this.isExpired,
    this.qualityWarning,
  });

  factory CloudDocumentExtractionResult.fromMap(Map<String, dynamic> map) {
    final rawFields = map['extractedFields'];
    final fields = rawFields is Map
        ? rawFields.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};

    final rawConf = map['fieldConfidence'];
    final confMap = <String, double>{};
    if (rawConf is Map) {
      rawConf.forEach((k, v) {
        if (v is num) confMap[k.toString()] = v.toDouble();
      });
    }

    return CloudDocumentExtractionResult(
      docType: (map['docType'] ?? '').toString(),
      extractedFields: fields,
      fieldConfidence: confMap,
      confidence: (map['confidence'] as num?)?.toDouble() ?? 0.0,
      isPhysicalCard: map['isPhysicalCard'] != false,
      isExpired: map['isExpired'] == true,
      qualityWarning: map['qualityWarning'] as String?,
    );
  }
}

/// Thin-client scanner service that compresses document photos locally (max 1600px,
/// JPEG 85%), gates behind [AiConsentDialog.ensureConsent], and calls the
/// `verifyDriverDocument` Cloud Function (`action: 'extract'`) for structured OCR.
class CloudDocumentScannerService {
  CloudDocumentScannerService({this.functions});

  final FirebaseFunctions? functions;

  FirebaseFunctions get _resolvedFunctions =>
      functions ?? FirebaseFunctions.instanceFor(region: 'us-central1');

  /// Reads and base64-encodes a compressed image file (captured at max 1600px, JPEG 85%).
  static Future<String> compressImageToBase64(File file) async {
    final bytes = await file.readAsBytes();
    return base64Encode(bytes);
  }

  /// Requests Apple Guideline 5.1.2(i) AI consent and invokes Cloud Functions
  /// `verifyDriverDocument` with `action: 'extract'`.
  /// Returns `null` if the user declines consent.
  Future<CloudDocumentExtractionResult?> scanAndExtract(
    BuildContext context, {
    required String docType,
    required File imageFile,
  }) async {
    final consented = await AiConsentDialog.ensureConsent(context);
    if (!consented) return null;

    final imageBase64 = await compressImageToBase64(imageFile);
    final callable = _resolvedFunctions.httpsCallable(
      'verifyDriverDocument',
      options: HttpsCallableOptions(timeout: const Duration(seconds: 60)),
    );

    final response = await callable.call<dynamic>({
      'action': 'extract',
      'docType': docType,
      'imageBase64': imageBase64,
      'mimeType': 'image/jpeg',
    });

    final payload = Map<String, dynamic>.from(response.data as Map);
    return CloudDocumentExtractionResult.fromMap(payload);
  }

  /// Submits a document for authoritative server verification (`action: 'verify'`).
  Future<Map<String, dynamic>> verifyDocument({
    required String docType,
    required String imageBase64,
    String? storagePath,
    String? downloadUrl,
    Map<String, dynamic>? submittedFields,
  }) async {
    final callable = _resolvedFunctions.httpsCallable(
      'verifyDriverDocument',
      options: HttpsCallableOptions(timeout: const Duration(seconds: 60)),
    );

    final response = await callable.call<dynamic>({
      'action': 'verify',
      'docType': docType,
      'imageBase64': imageBase64,
      'mimeType': 'image/jpeg',
      'storagePath': ?storagePath,
      'downloadUrl': ?downloadUrl,
      'submittedFields': ?submittedFields,
    });

    return Map<String, dynamic>.from(response.data as Map);
  }

  /// Helper to check whether CNIC verification is currently enforced.
  static bool get isVerificationMandatory => AppConstants.kRequireDriverVerification;
}
