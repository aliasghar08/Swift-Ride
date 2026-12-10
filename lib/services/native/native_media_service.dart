import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'native_storage_service.dart';

/// Native OOM-safe media picker bridging to Android `PickVisualMedia` / `TakePicture`
/// and iOS `PHPickerViewController` / `UIImagePickerController`.
///
/// Replaces `image_picker` with background-thread native downsampling so large
/// 12 MP+ camera photos never spike Dart heap RAM on 2–3 GB devices.
class NativeMediaService {
  NativeMediaService._internal();

  static final NativeMediaService instance = NativeMediaService._internal();

  static const MethodChannel _channel = MethodChannel(
    'com.dartnexuslab.swiftride/media',
  );

  /// Picks an image from `'camera'` or `'gallery'`, downsampled to [maxDimension]
  /// and compressed to [jpegQuality] (1–100) on a native background thread.
  /// Returns the local JPEG file path, or `null` if cancelled.
  Future<String?> pickImage({
    required String source,
    int maxDimension = 1600,
    int jpegQuality = 85,
  }) async {
    if (kIsWeb || NativeStorageService.isTestEnvironment) return null;
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return null;
      final path = await _channel.invokeMethod<String>('pickImage', {
        'source': source,
        'maxDimension': maxDimension,
        'jpegQuality': jpegQuality,
      });
      if (path == null || path.isEmpty) return null;
      return path;
    } on PlatformException catch (e) {
      debugPrint('[NativeMediaService] pickImage error (${e.code}): ${e.message}');
      return null;
    } catch (e) {
      debugPrint('[NativeMediaService] pickImage unexpected error: $e');
      return null;
    }
  }
}
