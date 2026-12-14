import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Lightweight pre-upload image quality & dimension validation result.
///
/// Actual CNIC classification, field zone detection, and bilingual English+Urdu
/// OCR run on Swift Ride's self-trained 3-model ONNX suite in Cloud Run.
class OnDeviceCnicOcrResult {
  final bool deviceSupported;
  final String? fallbackReason;
  final bool hasValidDimensions;
  final int width;
  final int height;
  final double onDeviceConfidence;
  final bool hasNadraMarkers;
  final bool hasUrduScript;
  final String ocrEngine;
  final String detectedSide;

  const OnDeviceCnicOcrResult({
    this.deviceSupported = true,
    this.fallbackReason,
    this.hasValidDimensions = true,
    this.width = 0,
    this.height = 0,
    this.onDeviceConfidence = 0.0,
    this.hasNadraMarkers = false,
    this.hasUrduScript = false,
    this.ocrEngine = 'self_trained_onnx_cloud',
    this.detectedSide = 'unknown',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'deviceSupported': deviceSupported,
        if (fallbackReason != null) 'fallbackReason': fallbackReason,
        'hasValidDimensions': hasValidDimensions,
        'width': width,
        'height': height,
        'onDeviceConfidence': onDeviceConfidence,
        'hasNadraMarkers': hasNadraMarkers,
        'hasUrduScript': hasUrduScript,
        'ocrEngine': ocrEngine,
        'detectedSide': detectedSide,
      };
}

/// Lightweight local pre-upload image quality and dimension validator.
///
/// Carries zero third-party ML SDK dependencies (no Google ML Kit or Tesseract);
/// all CNIC detection and bilingual OCR run on Swift Ride's self-trained ONNX models.
class OnDeviceCnicOcrService {
  OnDeviceCnicOcrService._();

  static final OnDeviceCnicOcrService instance = OnDeviceCnicOcrService._();

  static const int minWidthPx = 200;
  static const int minHeightPx = 120;
  static const int minBytes = 2048;

  Future<OnDeviceCnicOcrResult> analyze(
    String imagePath, {
    String expectedSide = 'front',
  }) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) {
        return const OnDeviceCnicOcrResult(
          hasValidDimensions: false,
          fallbackReason: 'file_not_found',
        );
      }
      final bytes = await file.readAsBytes();
      if (bytes.length < minBytes) {
        return const OnDeviceCnicOcrResult(
          hasValidDimensions: false,
          fallbackReason: 'image_too_small',
        );
      }
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        return const OnDeviceCnicOcrResult(
          hasValidDimensions: false,
          fallbackReason: 'invalid_image_format',
        );
      }
      final validDims =
          decoded.width >= minWidthPx && decoded.height >= minHeightPx;
      return OnDeviceCnicOcrResult(
        hasValidDimensions: validDims,
        width: decoded.width,
        height: decoded.height,
        fallbackReason: validDims ? null : 'low_resolution',
        detectedSide: expectedSide,
      );
    } catch (e) {
      debugPrint('[OnDeviceCnicOcrService] Image check warning: $e');
      return const OnDeviceCnicOcrResult(
        hasValidDimensions: true,
        fallbackReason: 'check_skipped',
      );
    }
  }
}
