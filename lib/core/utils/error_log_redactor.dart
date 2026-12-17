/// Redacts PII and authentication secrets from diagnostic error logs before
/// storing them in memory or rendering them in the in-Scaffold error panel.
String redactSensitiveLogText(String input) {
  if (input.isEmpty) return input;
  var out = input;

  // Bearer tokens and JWTs
  out = out.replaceAll(
    RegExp(r'Bearer\s+[A-Za-z0-9\-_\.=]+', caseSensitive: false),
    'Bearer [REDACTED]',
  );
  out = out.replaceAll(
    RegExp(r'eyJ[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]+'),
    '[JWT_REDACTED]',
  );

  // Google API keys (AIza...)
  out = out.replaceAll(
    RegExp(r'AIza[0-9A-Za-z\-_]{20,}'),
    'AIza[REDACTED]',
  );

  // Query parameters carrying tokens/keys
  out = out.replaceAllMapped(
    RegExp(r'(token|key|apiKey|access_token|idToken|appCheck|auth)=([^\s&]+)', caseSensitive: false),
    (m) => '${m.group(1)}=[REDACTED]',
  );

  // Long base64 / FCM-like continuous tokens (>60 chars)
  out = out.replaceAll(
    RegExp(r'(?<![A-Za-z0-9\-_/])[A-Za-z0-9\-_]{61,}(?![A-Za-z0-9\-_/])'),
    '[TOKEN_REDACTED]',
  );

  // Pakistani CNICs (12345-1234567-1 or 13 consecutive digits)
  out = out.replaceAll(RegExp(r'\b\d{5}-\d{7}-\d\b'), '[CNIC_REDACTED]');

  // Phone numbers (+E.164 or PK 03XX-XXXXXXX)
  out = out.replaceAll(RegExp(r'\+\d{8,15}'), '[PHONE_REDACTED]');
  out = out.replaceAll(RegExp(r'\b03\d{2}[\s-]?\d{7}\b'), '[PHONE_REDACTED]');

  // Email addresses
  out = out.replaceAll(
    RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'),
    '[EMAIL_REDACTED]',
  );

  return out;
}

/// Immutable redacted diagnostic entry for ride offer/accept failures.
class RideErrorLogEntry {
  final DateTime timestamp;
  final String action;
  final String code;
  final int? httpStatus;
  final String message;
  final String? rideId;
  final String? details;

  RideErrorLogEntry({
    DateTime? timestamp,
    required String action,
    required String code,
    this.httpStatus,
    required String message,
    String? rideId,
    String? details,
  })  : timestamp = timestamp ?? DateTime.now(),
        action = redactSensitiveLogText(action),
        code = redactSensitiveLogText(code),
        message = redactSensitiveLogText(message),
        rideId = rideId != null ? redactSensitiveLogText(rideId) : null,
        details = details != null ? redactSensitiveLogText(details) : null;

  String get headerLine {
    final httpPart = httpStatus != null ? ' (HTTP $httpStatus)' : '';
    return '[$action] $code$httpPart: $message';
  }

  String formatFull() {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    final ss = timestamp.second.toString().padLeft(2, '0');
    final buf = StringBuffer('$hh:$mm:$ss $headerLine');
    if (rideId != null && rideId!.isNotEmpty) {
      buf.write('\n  rideId: $rideId');
    }
    if (details != null && details!.trim().isNotEmpty) {
      buf.write('\n  details: ${details!.trim()}');
    }
    return buf.toString();
  }
}
