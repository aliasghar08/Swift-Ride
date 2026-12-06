import 'package:flutter/services.dart';

/// Pakistani NADRA 13-digit CNIC validator and auto-formatter (`XXXXX-XXXXXXX-X`).
class CnicValidator {
  const CnicValidator._();

  static final RegExp _cnicRegex = RegExp(r'^[0-9]{5}-[0-9]{7}-[0-9]$');

  static const Set<String> _dummyCnics = {
    '00000-0000000-0',
    '11111-1111111-1',
    '12345-1234567-1',
    '99999-9999999-9',
  };

  /// Formats raw digits (e.g. `3320212345671`) into `33202-1234567-1`.
  /// Returns the formatted string (truncated to 13 digits max).
  static String format(String? raw) {
    if (raw == null) return '';
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return '';

    final capped = digits.length > 13 ? digits.substring(0, 13) : digits;
    if (capped.length <= 5) {
      return capped;
    }
    if (capped.length <= 12) {
      return '${capped.substring(0, 5)}-${capped.substring(5)}';
    }
    return '${capped.substring(0, 5)}-${capped.substring(5, 12)}-${capped.substring(12)}';
  }

  /// Normalizes a 13-digit CNIC string into `XXXXX-XXXXXXX-X`, or returns `null`
  /// if it is not 13 digits or is a dummy/repeated sequence.
  static String? normalize(String? raw) {
    final formatted = format(raw);
    if (!_cnicRegex.hasMatch(formatted)) return null;
    if (_dummyCnics.contains(formatted)) return null;

    final digits = formatted.replaceAll('-', '');
    if (RegExp(r'^(\d)\1{12}$').hasMatch(digits)) return null;
    return formatted;
  }

  /// Validates a Pakistani CNIC input field. Returns `null` if valid.
  static String? validate(String? value) {
    final raw = (value ?? '').trim();
    if (raw.isEmpty) {
      return '13-digit Pakistani CNIC number is required.';
    }
    final formatted = format(raw);
    if (!_cnicRegex.hasMatch(formatted)) {
      return 'Enter a valid 13-digit CNIC (e.g. 33202-1234567-1).';
    }
    if (normalize(formatted) == null) {
      return 'Please enter your genuine NADRA CNIC number.';
    }
    return null;
  }
}

/// Live [TextInputFormatter] that auto-inserts hyphens in `XXXXX-XXXXXXX-X`.
class CnicTextInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final formatted = CnicValidator.format(newValue.text);
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}
