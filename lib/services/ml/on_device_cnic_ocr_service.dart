import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

import '../../core/services/runtime_device_profiler.dart';

/// Injectable text-recognition runner returning recognized Latin text lines for an image path.
typedef TextRecognizerRunner = Future<List<String>> Function(String filePath);

/// Injectable Urdu OCR runner returning raw Urdu text for an image path.
typedef UrduOcrRunner = Future<String> Function(String imagePath);

/// Injectable capability checker for `>= 4 GB` RAM Urdu OCR gating in tests.
typedef UrduCapabilityChecker = Future<bool> Function();

/// Structured output from on-device Pakistani NADRA CNIC OCR.
class OnDeviceCnicOcrResult {
  final bool deviceSupported;
  final String? fallbackReason;
  final double onDeviceConfidence;
  final bool hasNadraMarkers;
  final bool hasUrduScript;
  final String ocrEngine; // 'mlkit_latin' | 'mlkit_plus_tesseract_urd'
  final String detectedSide; // 'front' | 'back' | 'unknown'
  final String? cnicNumber;
  final String? fullName;
  final String? fatherName;
  final String? gender;
  final String? dateOfBirth;
  final String? issueDate;
  final String? expiryDate;
  final bool isLifetime;
  final String? presentAddress;
  final String? permanentAddress;
  final String rawText;

  const OnDeviceCnicOcrResult({
    required this.deviceSupported,
    this.fallbackReason,
    this.onDeviceConfidence = 0.0,
    this.hasNadraMarkers = false,
    this.hasUrduScript = false,
    this.ocrEngine = 'mlkit_latin',
    this.detectedSide = 'unknown',
    this.cnicNumber,
    this.fullName,
    this.fatherName,
    this.gender,
    this.dateOfBirth,
    this.issueDate,
    this.expiryDate,
    this.isLifetime = false,
    this.presentAddress,
    this.permanentAddress,
    this.rawText = '',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'deviceSupported': deviceSupported,
        if (fallbackReason != null) 'fallbackReason': fallbackReason,
        'onDeviceConfidence': onDeviceConfidence,
        'hasNadraMarkers': hasNadraMarkers,
        'hasUrduScript': hasUrduScript,
        'ocrEngine': ocrEngine,
        'detectedSide': detectedSide,
        if (cnicNumber != null) 'cnicNumber': cnicNumber,
        if (fullName != null) 'fullName': fullName,
        if (fatherName != null) 'fatherName': fatherName,
        if (gender != null) 'gender': gender,
        if (dateOfBirth != null) 'dateOfBirth': dateOfBirth,
        if (issueDate != null) 'issueDate': issueDate,
        if (expiryDate != null) 'expiryDate': expiryDate,
        'isLifetime': isLifetime,
        if (presentAddress != null) 'presentAddress': presentAddress,
        if (permanentAddress != null) 'permanentAddress': permanentAddress,
      };
}

/// Device-aware on-device Pakistani NADRA CNIC OCR using Google ML Kit (Latin)
/// plus >= 4 GB RAM-gated Tesseract Urdu OCR (`urd.traineddata`).
class OnDeviceCnicOcrService {
  OnDeviceCnicOcrService._();

  static final OnDeviceCnicOcrService instance = OnDeviceCnicOcrService._();

  bool? _deviceSupportsOnDeviceMl;
  bool? _urduSupported;
  TextRecognizerRunner? _testRunner;
  UrduOcrRunner? _urduOcrRunner;
  UrduCapabilityChecker? _urduCapabilityChecker;
  bool? _testPlatformSupportedOverride;

  @visibleForTesting
  void setRunnerForTesting(
    TextRecognizerRunner? runner, {
    bool? deviceSupportedOverride,
    UrduOcrRunner? urduOcrRunner,
    UrduCapabilityChecker? urduCapabilityChecker,
  }) {
    _testRunner = runner;
    _testPlatformSupportedOverride = deviceSupportedOverride;
    _deviceSupportsOnDeviceMl = deviceSupportedOverride;
    _urduOcrRunner = urduOcrRunner;
    _urduCapabilityChecker = urduCapabilityChecker;
    _urduSupported = null;
  }

  @visibleForTesting
  void resetForTesting() {
    _testRunner = null;
    _urduOcrRunner = null;
    _urduCapabilityChecker = null;
    _testPlatformSupportedOverride = null;
    _deviceSupportsOnDeviceMl = null;
    _urduSupported = null;
  }

  Future<bool> isDeviceSupported() async {
    if (_deviceSupportsOnDeviceMl != null) {
      return _deviceSupportsOnDeviceMl!;
    }
    if (_testPlatformSupportedOverride != null) {
      _deviceSupportsOnDeviceMl = _testPlatformSupportedOverride;
      return _deviceSupportsOnDeviceMl!;
    }
    if (_testRunner != null) {
      _deviceSupportsOnDeviceMl = true;
      return true;
    }
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      _deviceSupportsOnDeviceMl = false;
      return false;
    }
    _deviceSupportsOnDeviceMl = true;
    return true;
  }

  /// Gates heavy Urdu LSTM OCR to Balanced & Ultra tier devices (>= 4 GB RAM).
  Future<bool> isUrduOnDeviceCapable() async {
    if (_urduSupported == false) return false;
    if (_urduCapabilityChecker != null) {
      return await _urduCapabilityChecker!();
    }
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      return false;
    }
    final profiler = RuntimeDeviceProfiler.instance;
    if (profiler.tier == DevicePerformanceTier.survival) {
      return false;
    }
    final ram = profiler.snapshot.totalRamBytes;
    // Balanced & Ultra tiers correspond to >= 3 GiB physical (~4 GB advertised RAM).
    if (ram > 0 && ram < 3221225472) {
      return false;
    }
    return true;
  }

  Future<OnDeviceCnicOcrResult> analyze(
    String imagePath, {
    String expectedSide = 'front',
  }) async {
    final supported = await isDeviceSupported();
    if (!supported) {
      return const OnDeviceCnicOcrResult(
        deviceSupported: false,
        fallbackReason: 'device_unsupported',
      );
    }

    try {
      var lines = await _recognizeLines(imagePath);
      var parsed = parseRecognizedLines(lines, expectedSide: expectedSide);

      // Retry once with 180° rotation if no 13-digit CNIC and < 3 text lines
      if (parsed.cnicNumber == null && lines.length < 3) {
        final rotatedLines = await _retryRotated180(imagePath);
        if (rotatedLines.isNotEmpty) {
          final rotatedParsed = parseRecognizedLines(
            rotatedLines,
            expectedSide: expectedSide,
          );
          if (rotatedParsed.onDeviceConfidence > parsed.onDeviceConfidence) {
            lines = rotatedLines;
            parsed = rotatedParsed;
          }
        }
      }

      final latinCompleteFront = expectedSide == 'front' &&
          parsed.cnicNumber != null &&
          parsed.fullName != null &&
          parsed.fullName!.trim().isNotEmpty;

      // Run Urdu Tesseract on >= 4 GB RAM devices when:
      // - CNIC Front missed fullName, fatherName, or cnicNumber (Urdu-only laminated cards)
      // - CNIC Back (to detect Urdu address script locally at $0 cost)
      final shouldTryUrdu =
          expectedSide == 'back' ||
          (!latinCompleteFront &&
              (parsed.cnicNumber == null ||
                  parsed.fullName == null ||
                  parsed.fatherName == null));

      if (shouldTryUrdu && await isUrduOnDeviceCapable()) {
        final urduText = await _runUrduTesseract(imagePath);
        if (urduText.trim().isNotEmpty) {
          final urduLines = urduText
              .split(RegExp(r'[\r\n]+'))
              .map((l) => l.trim())
              .where((l) => l.isNotEmpty)
              .toList();
          final merged = parseRecognizedLines(
            <String>[...lines, ...urduLines],
            expectedSide: expectedSide,
            ocrEngine: 'mlkit_plus_tesseract_urd',
          );
          if (merged.onDeviceConfidence >= parsed.onDeviceConfidence ||
              merged.hasUrduScript) {
            parsed = merged;
          }
        }
      }

      return parsed;
    } on MissingPluginException {
      _deviceSupportsOnDeviceMl = false;
      return const OnDeviceCnicOcrResult(
        deviceSupported: false,
        fallbackReason: 'device_unsupported',
      );
    } on PlatformException {
      _deviceSupportsOnDeviceMl = false;
      return const OnDeviceCnicOcrResult(
        deviceSupported: false,
        fallbackReason: 'device_unsupported',
      );
    } catch (e) {
      debugPrint('[OnDeviceCnicOcrService] Fallback to Cloud AI: $e');
      return OnDeviceCnicOcrResult(
        deviceSupported: _deviceSupportsOnDeviceMl ?? true,
        fallbackReason: 'ocr_error',
      );
    }
  }

  Future<String> _runUrduTesseract(String imagePath) async {
    try {
      if (_urduOcrRunner != null) {
        return await _urduOcrRunner!(imagePath);
      }
      return await TesseractOcr.extractText(
        imagePath,
        config: const OCRConfig(
          language: 'urd',
          engine: OCREngine.tesseract,
          options: <String, dynamic>{
            TesseractConfig.pageSegMode: PageSegmentationMode.singleBlock,
            TesseractConfig.preserveInterwordSpaces: '1',
          },
        ),
      );
    } on MissingPluginException {
      _urduSupported = false;
      return '';
    } on PlatformException {
      _urduSupported = false;
      return '';
    } catch (e) {
      debugPrint('[OnDeviceCnicOcrService] Urdu OCR skipped: $e');
      return '';
    }
  }

  Future<List<String>> _recognizeLines(String filePath) async {
    if (_testRunner != null) {
      return _testRunner!(filePath);
    }
    final inputImage = InputImage.fromFilePath(filePath);
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final recognized = await recognizer.processImage(inputImage);
      final lines = <String>[];
      for (final block in recognized.blocks) {
        for (final line in block.lines) {
          final t = line.text.trim();
          if (t.isNotEmpty) lines.add(t);
        }
      }
      return lines;
    } finally {
      await recognizer.close();
    }
  }

  Future<List<String>> _retryRotated180(String imagePath) async {
    final file = File(imagePath);
    if (!await file.exists()) return const [];
    final bytes = await file.readAsBytes();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return const [];
    final rotated = img.copyRotate(decoded, angle: 180);
    final tempFile = File(
      '${Directory.systemTemp.path}/swiftride_rot180_${DateTime.now().microsecondsSinceEpoch}.jpg',
    );
    try {
      await tempFile.writeAsBytes(img.encodeJpg(rotated, quality: 92));
      return await _recognizeLines(tempFile.path);
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete().catchError((_) => tempFile);
      }
    }
  }

  /// Normalizes Extended Arabic-Indic (`۰–۹`) and Arabic-Indic (`٠–٩`) numerals to ASCII `0–9`.
  static String normalizeUrduDigits(String raw) {
    const extArabic = '۰۱۲۳۴۵۶۷۸۹';
    const arabic = '٠١٢٣٤٥٦٧٨٩';
    final buf = StringBuffer();
    for (final rune in raw.runes) {
      final ch = String.fromCharCode(rune);
      final extIdx = extArabic.indexOf(ch);
      if (extIdx >= 0) {
        buf.write(extIdx);
        continue;
      }
      final arIdx = arabic.indexOf(ch);
      if (arIdx >= 0) {
        buf.write(arIdx);
        continue;
      }
      buf.write(ch);
    }
    return buf.toString();
  }

  /// Parses raw OCR text lines from a Pakistani NADRA CNIC into structured fields
  /// (supports both English Smart NICs and Urdu-only laminated CNICs).
  @visibleForTesting
  static OnDeviceCnicOcrResult parseRecognizedLines(
    List<String> lines, {
    String expectedSide = 'front',
    String ocrEngine = 'mlkit_latin',
  }) {
    final normalizedLines = lines
        .map((l) => normalizeUrduDigits(l).trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final joined = normalizedLines.join('\n');
    final upper = joined.toUpperCase();

    final hasUrduScript = RegExp(r'[\u0600-\u06FF]{3,}').hasMatch(joined);
    final hasUrduNadraKeywords = _countMatches(joined, const [
          'نام',
          'ولدیت',
          'شوہر کا نام',
          'شناختی کارڈ',
          'تاریخ پیدائش',
          'تاریخ اجرا',
          'تاریخ تنسیخ',
          'تاحیات',
          'پاکستان',
          'موجودہ پتہ',
          'مستقل پتہ',
        ]) >
        0;

    final hasNadraMarkers = upper.contains('PAKISTAN') ||
        upper.contains('NATIONAL IDENTITY CARD') ||
        upper.contains('ISLAMIC REPUBLIC') ||
        upper.contains('NADRA') ||
        hasUrduNadraKeywords;

    final frontScore = _countMatches(upper, const [
          'NAME',
          'FATHER',
          'HUSBAND',
          'DATE OF BIRTH',
          'IDENTITY NUMBER',
          'GENDER',
          'COUNTRY OF STAY',
        ]) +
        _countMatches(joined, const [
          'نام',
          'ولدیت',
          'شوہر کا نام',
          'تاریخ پیدائش',
          'تاریخ تنسیخ',
          'شناختی کارڈ',
        ]);
    final backScore = _countMatches(upper, const [
          'PRESENT ADDRESS',
          'PERMANENT ADDRESS',
          'REGISTRAR',
          'FAMILY NO',
          'SERIAL NO',
        ]) +
        _countMatches(joined, const ['موجودہ پتہ', 'مستقل پتہ']);

    String detectedSide = 'unknown';
    if (frontScore > backScore && frontScore > 0) {
      detectedSide = 'front';
    } else if (backScore > frontScore && backScore > 0) {
      detectedSide = 'back';
    }

    final cnicNumber = _extractCnicNumber(joined);

    String? fullName;
    String? fatherName;
    String? gender;
    String? dateOfBirth;
    String? issueDate;
    String? expiryDate;
    bool isLifetime = upper.contains('LIFETIME') || joined.contains('تاحیات');
    String? presentAddress;
    String? permanentAddress;

    for (var i = 0; i < normalizedLines.length; i++) {
      final line = normalizedLines[i];
      final lUpper = line.toUpperCase();

      if (fullName == null &&
          ((lUpper.contains('NAME') &&
                  !lUpper.contains('FATHER') &&
                  !lUpper.contains('HUSBAND')) ||
              (line.contains('نام') &&
                  !line.contains('ولدیت') &&
                  !line.contains('شوہر')))) {
        fullName = _extractValueAfterLabel(
          normalizedLines,
          i,
          line.contains('نام') ? 'نام' : 'NAME',
        );
      } else if (fatherName == null &&
          (lUpper.contains('FATHER') ||
              lUpper.contains('HUSBAND') ||
              line.contains('ولدیت') ||
              line.contains('شوہر کا نام'))) {
        final lbl = line.contains('شوہر کا نام')
            ? 'شوہر کا نام'
            : (line.contains('ولدیت')
                ? 'ولدیت'
                : (lUpper.contains('FATHER') ? 'FATHER NAME' : 'HUSBAND NAME'));
        fatherName = _extractValueAfterLabel(normalizedLines, i, lbl);
      } else if (gender == null &&
          (lUpper.contains('GENDER') || line.contains('جنس'))) {
        final val = _extractValueAfterLabel(normalizedLines, i, 'GENDER') ?? line;
        final vUpper = val.toUpperCase();
        if (RegExp(r'\bF\b|FEMALE').hasMatch(vUpper) || val.contains('عورت')) {
          gender = 'female';
        } else if (RegExp(r'\bM\b|MALE').hasMatch(vUpper) || val.contains('مرد')) {
          gender = 'male';
        }
      } else if (dateOfBirth == null &&
          (lUpper.contains('DATE OF BIRTH') ||
              lUpper.contains('DOB') ||
              line.contains('تاریخ پیدائش'))) {
        final candidate =
            _extractValueAfterLabel(normalizedLines, i, 'DATE OF BIRTH') ?? line;
        dateOfBirth = _parseIsoDate(candidate);
      } else if (issueDate == null &&
          (lUpper.contains('DATE OF ISSUE') || line.contains('تاریخ اجرا'))) {
        final candidate =
            _extractValueAfterLabel(normalizedLines, i, 'DATE OF ISSUE') ?? line;
        issueDate = _parseIsoDate(candidate);
      } else if (expiryDate == null &&
          (lUpper.contains('DATE OF EXPIRY') || line.contains('تاریخ تنسیخ'))) {
        final candidate =
            _extractValueAfterLabel(normalizedLines, i, 'DATE OF EXPIRY') ?? line;
        if (candidate.toUpperCase().contains('LIFETIME') ||
            candidate.contains('تاحیات')) {
          isLifetime = true;
        } else {
          expiryDate = _parseIsoDate(candidate);
        }
      } else if (presentAddress == null &&
          (lUpper.contains('PRESENT ADDRESS') || line.contains('موجودہ پتہ'))) {
        presentAddress = _extractValueAfterLabel(
          normalizedLines,
          i,
          line.contains('موجودہ پتہ') ? 'موجودہ پتہ' : 'PRESENT ADDRESS',
        );
      } else if (permanentAddress == null &&
          (lUpper.contains('PERMANENT ADDRESS') || line.contains('مستقل پتہ'))) {
        permanentAddress = _extractValueAfterLabel(
          normalizedLines,
          i,
          line.contains('مستقل پتہ') ? 'مستقل پتہ' : 'PERMANENT ADDRESS',
        );
      }
    }

    if (gender == null && cnicNumber != null) {
      final lastDigit = int.tryParse(cnicNumber[cnicNumber.length - 1]);
      if (lastDigit != null) {
        gender = lastDigit.isOdd ? 'male' : 'female';
      }
    }

    double conf = 0.0;
    if (hasNadraMarkers) conf += 0.30;
    if (cnicNumber != null) conf += 0.35;
    if (detectedSide == expectedSide) conf += 0.15;

    if (expectedSide == 'front') {
      if (fullName != null && fullName.length >= 2) conf += 0.08;
      if (fatherName != null && fatherName.length >= 2) conf += 0.06;
      if (expiryDate != null || isLifetime || dateOfBirth != null) conf += 0.06;
    } else if (expectedSide == 'back') {
      if (presentAddress != null && presentAddress.length >= 4) conf += 0.10;
      if (permanentAddress != null && permanentAddress.length >= 4) conf += 0.10;
      if (hasUrduScript && presentAddress == null && permanentAddress == null) {
        conf += 0.10;
      }
    }

    conf = conf.clamp(0.0, 1.0);

    return OnDeviceCnicOcrResult(
      deviceSupported: true,
      onDeviceConfidence: double.parse(conf.toStringAsFixed(3)),
      hasNadraMarkers: hasNadraMarkers,
      hasUrduScript: hasUrduScript,
      ocrEngine: ocrEngine,
      detectedSide: detectedSide,
      cnicNumber: cnicNumber,
      fullName: fullName,
      fatherName: fatherName,
      gender: gender,
      dateOfBirth: dateOfBirth,
      issueDate: issueDate,
      expiryDate: expiryDate,
      isLifetime: isLifetime,
      presentAddress: presentAddress,
      permanentAddress: permanentAddress,
      rawText: joined,
    );
  }

  static int _countMatches(String haystack, List<String> needles) {
    var count = 0;
    for (final n in needles) {
      if (haystack.contains(n)) count++;
    }
    return count;
  }

  static String? _extractCnicNumber(String text) {
    final hyphenMatch = RegExp(r'\b([1-7]\d{4})-(\d{7})-(\d)\b').firstMatch(text);
    if (hyphenMatch != null) {
      final candidate =
          '${hyphenMatch.group(1)}-${hyphenMatch.group(2)}-${hyphenMatch.group(3)}';
      if (!_isDummyCnic(candidate)) return candidate;
    }
    final digitsOnly = text.replaceAll(RegExp(r'[^0-9]'), '');
    final flatMatch = RegExp(r'([1-7]\d{4})(\d{7})(\d)').firstMatch(digitsOnly);
    if (flatMatch != null) {
      final candidate =
          '${flatMatch.group(1)}-${flatMatch.group(2)}-${flatMatch.group(3)}';
      if (!_isDummyCnic(candidate)) return candidate;
    }
    return null;
  }

  static bool _isDummyCnic(String cnic) {
    const dummies = {
      '00000-0000000-0',
      '11111-1111111-1',
      '12345-1234567-1',
      '12345-6789012-3',
    };
    return dummies.contains(cnic);
  }

  static String? _extractValueAfterLabel(
    List<String> lines,
    int idx,
    String label,
  ) {
    final line = lines[idx];
    final colonIdx = line.indexOf(':');
    if (colonIdx >= 0 && colonIdx + 1 < line.length) {
      final afterColon = line.substring(colonIdx + 1).trim();
      if (afterColon.isNotEmpty) return afterColon;
    }
    final labelIdx = line.toUpperCase().indexOf(label.toUpperCase());
    if (labelIdx >= 0) {
      final tail = line
          .substring(labelIdx + label.length)
          .replaceAll(':', '')
          .trim();
      if (tail.isNotEmpty) return tail;
    }
    if (idx + 1 < lines.length) {
      final next = lines[idx + 1].trim();
      if (next.isNotEmpty) return next;
    }
    return null;
  }

  static String? _parseIsoDate(String text) {
    final iso = RegExp(r'\b(19|20)\d{2}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])\b')
        .firstMatch(text);
    if (iso != null) return iso.group(0);

    final dmy = RegExp(
      r'\b(0?[1-9]|[12]\d|3[01])[./-](0?[1-9]|1[0-2])[./-]((19|20)\d{2})\b',
    ).firstMatch(text);
    if (dmy != null) {
      final d = dmy.group(1)!.padLeft(2, '0');
      final m = dmy.group(2)!.padLeft(2, '0');
      final y = dmy.group(3)!;
      return '$y-$m-$d';
    }
    return null;
  }
}
