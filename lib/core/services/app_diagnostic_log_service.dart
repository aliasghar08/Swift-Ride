import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../config/app_config.dart';
import '../utils/error_log_redactor.dart';

/// Severity level for release-safe in-app diagnostic entries.
enum AppLogLevel { error, warning, info }

/// Domain tag for categorizing runtime diagnostic entries.
enum DiagnosticTag {
  auth('AUTH'),
  http('HTTP'),
  appcheck('APPCHECK'),
  ride('RIDE'),
  offer('OFFER'),
  decline('DECLINE'),
  garage('GARAGE'),
  gps('GPS'),
  sync('SYNC'),
  history('HISTORY'),
  ads('ADS'),
  ui('UI');

  final String label;
  const DiagnosticTag(this.label);
}

/// Immutable, PII-redacted runtime diagnostic entry.
class AppDiagnosticEntry {
  final String id;
  final DateTime timestamp;
  final AppLogLevel level;
  final DiagnosticTag tag;
  final String code;
  final int? httpStatus;
  final String shortMessage;
  final String? details;
  final String? rideId;
  final String? screen;

  AppDiagnosticEntry({
    required this.id,
    DateTime? timestamp,
    required this.level,
    required this.tag,
    required String code,
    this.httpStatus,
    required String shortMessage,
    String? details,
    String? rideId,
    String? screen,
  })  : timestamp = timestamp ?? DateTime.now(),
        code = redactSensitiveLogText(code),
        shortMessage = redactSensitiveLogText(shortMessage),
        details = details != null ? redactSensitiveLogText(details) : null,
        rideId = rideId != null ? redactSensitiveLogText(rideId) : null,
        screen = screen != null ? redactSensitiveLogText(screen) : null;

  String get headerLine {
    final httpPart = httpStatus != null ? ' (HTTP $httpStatus)' : '';
    return '[${tag.label}] $code$httpPart: $shortMessage';
  }

  String formatFull() {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    final ss = timestamp.second.toString().padLeft(2, '0');
    final buf = StringBuffer('$hh:$mm:$ss ${level.name.toUpperCase()} $headerLine');
    if (screen != null && screen!.isNotEmpty) {
      buf.write('\n  screen: $screen');
    }
    if (rideId != null && rideId!.isNotEmpty) {
      buf.write('\n  rideId: $rideId');
    }
    if (details != null && details!.trim().isNotEmpty) {
      buf.write('\n  details: ${details!.trim()}');
    }
    return buf.toString();
  }
}

/// Central, release-safe (works when `!kDebugMode`) diagnostic log ring buffer
/// gated by remote Firestore `system_config/diagnostics` with local fallback
/// to [kShowInAppErrorLogs].
class AppDiagnosticLogService extends ChangeNotifier {
  static final AppDiagnosticLogService instance = AppDiagnosticLogService._internal();
  AppDiagnosticLogService._internal();

  static const int maxEntries = 40;
  static const Duration _dedupeWindow = Duration(seconds: 3);

  final List<AppDiagnosticEntry> _entries = <AppDiagnosticEntry>[];
  final StreamController<AppDiagnosticEntry> _streamController =
      StreamController<AppDiagnosticEntry>.broadcast();

  bool? _remoteInAppLogsEnabled;
  Set<String> _testerUids = <String>{};
  bool _overlayHidden = false;
  int _seq = 0;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _configSub;
  final Map<String, DateTime> _recentKeys = <String, DateTime>{};

  List<AppDiagnosticEntry> get entries => List.unmodifiable(_entries);
  Stream<AppDiagnosticEntry> get stream => _streamController.stream;
  bool get isOverlayHidden => _overlayHidden;

  int get errorCount => _entries.where((e) => e.level == AppLogLevel.error).length;
  int get warningCount => _entries.where((e) => e.level == AppLogLevel.warning).length;
  AppDiagnosticEntry? get latestEntry => _entries.isNotEmpty ? _entries.first : null;
  AppDiagnosticEntry? get latestErrorOrWarning {
    for (final e in _entries) {
      if (e.level == AppLogLevel.error || e.level == AppLogLevel.warning) {
        return e;
      }
    }
    return null;
  }

  /// Visibility gate: remote `system_config/diagnostics.inAppLogsEnabled`
  /// (falling back to [kShowInAppErrorLogs]), or `true` for admins/testerUids.
  bool isEnabledFor({String? uid, bool isAdmin = false}) {
    if (isAdmin) return true;
    if (uid != null && uid.isNotEmpty && _testerUids.contains(uid)) return true;
    return _remoteInAppLogsEnabled ?? kShowInAppErrorLogs;
  }

  void hideOverlay() {
    if (_overlayHidden) return;
    _overlayHidden = true;
    notifyListeners();
  }

  void reopenOverlay() {
    if (!_overlayHidden) return;
    _overlayHidden = false;
    notifyListeners();
  }

  /// Starts listening to `system_config/diagnostics` only when a real
  /// (non-anonymous) Firebase user is signed in so pre-auth cold-start on
  /// `PhoneAuthScreen` never triggers a `PERMISSION_DENIED` warning.
  Future<void> syncRemoteConfig() async {
    try {
      if (Firebase.apps.isEmpty) return;
      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.isAnonymous) {
        _configSub?.cancel();
        _configSub = null;
        return;
      }
      _configSub?.cancel();
      _configSub = FirebaseFirestore.instance
          .collection('system_config')
          .doc('diagnostics')
          .snapshots()
          .listen(
        (snap) {
          applyRemoteConfigSnapshot(snap.data());
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  @visibleForTesting
  void applyRemoteConfigSnapshot(Map<String, dynamic>? data) {
    if (data == null) {
      _remoteInAppLogsEnabled = null;
      _testerUids = <String>{};
      notifyListeners();
      return;
    }
    final rawEnabled = data['inAppLogsEnabled'];
    _remoteInAppLogsEnabled = rawEnabled is bool ? rawEnabled : null;
    final rawTesters = data['testerUids'];
    if (rawTesters is List) {
      _testerUids = rawTesters.map((e) => e.toString()).where((s) => s.isNotEmpty).toSet();
    } else {
      _testerUids = <String>{};
    }
    notifyListeners();
  }

  List<AppDiagnosticEntry> entriesForLevel(AppLogLevel? level) {
    if (level == null) return entries;
    return _entries.where((e) => e.level == level).toList(growable: false);
  }

  List<AppDiagnosticEntry> entriesForTag(DiagnosticTag tag) {
    return _entries.where((e) => e.tag == tag).toList(growable: false);
  }

  void logError({
    required DiagnosticTag tag,
    required String code,
    required String shortMessage,
    int? httpStatus,
    String? details,
    String? rideId,
    String? screen,
  }) {
    _record(
      level: AppLogLevel.error,
      tag: tag,
      code: code,
      shortMessage: shortMessage,
      httpStatus: httpStatus,
      details: details,
      rideId: rideId,
      screen: screen,
    );
  }

  void logWarning({
    required DiagnosticTag tag,
    required String code,
    required String shortMessage,
    int? httpStatus,
    String? details,
    String? rideId,
    String? screen,
  }) {
    _record(
      level: AppLogLevel.warning,
      tag: tag,
      code: code,
      shortMessage: shortMessage,
      httpStatus: httpStatus,
      details: details,
      rideId: rideId,
      screen: screen,
    );
  }

  void logInfo({
    required DiagnosticTag tag,
    required String code,
    required String shortMessage,
    int? httpStatus,
    String? details,
    String? rideId,
    String? screen,
  }) {
    _record(
      level: AppLogLevel.info,
      tag: tag,
      code: code,
      shortMessage: shortMessage,
      httpStatus: httpStatus,
      details: details,
      rideId: rideId,
      screen: screen,
    );
  }

  void _record({
    required AppLogLevel level,
    required DiagnosticTag tag,
    required String code,
    required String shortMessage,
    int? httpStatus,
    String? details,
    String? rideId,
    String? screen,
  }) {
    final now = DateTime.now();
    final dedupeKey = '${level.name}|${tag.label}|$code|$shortMessage';
    final last = _recentKeys[dedupeKey];
    if (last != null && now.difference(last) < _dedupeWindow) {
      return;
    }
    _recentKeys[dedupeKey] = now;
    if (_recentKeys.length > 80) {
      _recentKeys.removeWhere((_, ts) => now.difference(ts) > _dedupeWindow);
    }

    final entry = AppDiagnosticEntry(
      id: 'diag_${++_seq}',
      timestamp: now,
      level: level,
      tag: tag,
      code: code,
      httpStatus: httpStatus,
      shortMessage: shortMessage,
      details: details,
      rideId: rideId,
      screen: screen,
    );

    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    if (level == AppLogLevel.error || level == AppLogLevel.warning) {
      _overlayHidden = false;
    }
    if (!_streamController.isClosed) {
      _streamController.add(entry);
    }
    notifyListeners();
  }

  String exportFormattedText() => _entries.map((e) => e.formatFull()).join('\n\n');

  void clear() {
    _entries.clear();
    _recentKeys.clear();
    notifyListeners();
  }

  @visibleForTesting
  void resetForTesting() {
    _entries.clear();
    _recentKeys.clear();
    _remoteInAppLogsEnabled = null;
    _testerUids = <String>{};
    _overlayHidden = false;
    _seq = 0;
    notifyListeners();
  }
}
