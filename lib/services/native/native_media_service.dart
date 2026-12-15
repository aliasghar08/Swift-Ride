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

  /// Resolves the app's durable files directory on Android/iOS, or `null` in tests.
  Future<String?> getDurableDir() async {
    if (kIsWeb || NativeStorageService.isTestEnvironment) return null;
    try {
      if (!Platform.isAndroid && !Platform.isIOS) return null;
      final dir = await _channel.invokeMethod<String>('getDurableDir');
      if (dir == null || dir.isEmpty) return null;
      return dir;
    } catch (_) {
      return null;
    }
  }

  /// Copies a picked image out of volatile `/cache/` into a durable
  /// `<appSupport>/kyc_pending/` directory so OS background sweeps cannot
  /// evict it before the user taps Verify Now.
  Future<File> persistPickedFile(
    String sourcePath, {
    String subdir = 'kyc_pending',
    Directory? durableRootOverride,
  }) async {
    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      throw StateError(
        'Selected photo is no longer available on device. Please select it again.',
      );
    }

    Directory targetRoot;
    if (durableRootOverride != null) {
      targetRoot = durableRootOverride;
    } else {
      final nativeDir = await getDurableDir();
      if (nativeDir != null && nativeDir.isNotEmpty) {
        targetRoot = Directory(nativeDir);
      } else if (sourceFile.parent.uri.pathSegments
              .where((s) => s.isNotEmpty)
              .lastOrNull ==
          'cache') {
        targetRoot = Directory('${sourceFile.parent.parent.path}/files');
      } else {
        targetRoot = sourceFile.parent;
      }
    }

    final durableDir = Directory('${targetRoot.path}/$subdir');
    if (!await durableDir.exists()) {
      await durableDir.create(recursive: true);
    }

    final fileName = sourceFile.uri.pathSegments.lastWhere(
      (s) => s.isNotEmpty,
      orElse: () => 'kyc_${DateTime.now().millisecondsSinceEpoch}.jpg',
    );
    final destPath = '${durableDir.path}/$fileName';
    if (sourceFile.path == destPath) {
      return sourceFile;
    }
    return sourceFile.copy(destPath);
  }

  /// Safely deletes a durable `kyc_pending` file if it exists.
  Future<void> deleteDurableFileIfExists(File? file) async {
    if (file == null) return;
    try {
      if (file.path.contains('kyc_pending') && await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}
