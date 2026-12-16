import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/utils/async_queues.dart';
import '../domain/models/ride_model.dart';
import '../domain/models/ride_status.dart';
import 'native/native_storage_service.dart';

enum MilestoneReplayOutcome {
  synced,
  alreadySynced,
  retryableFailure,
  permanentConflict,
}

class PinVerificationResult {
  final bool isValid;
  final bool isLockedOut;
  final String? errorMessage;

  const PinVerificationResult({
    required this.isValid,
    this.isLockedOut = false,
    this.errorMessage,
  });
}

class QueuedTripMilestone {
  final String operationId;
  final String rideId;
  final String driverId;
  final String action;
  final String? enteredPin;
  final int? stopIndex;
  final bool skipped;
  final double? lat;
  final double? lng;
  final int clientTimestampMs;
  final int retryCount;
  final String status; // 'queued' | 'syncing' | 'conflict'

  QueuedTripMilestone({
    String? operationId,
    required this.rideId,
    required this.driverId,
    required this.action,
    this.enteredPin,
    this.stopIndex,
    this.skipped = false,
    this.lat,
    this.lng,
    int? clientTimestampMs,
    this.retryCount = 0,
    this.status = 'queued',
  })  : operationId = operationId ?? '${rideId}_${action}_${stopIndex ?? -1}',
        clientTimestampMs =
            clientTimestampMs ?? DateTime.now().millisecondsSinceEpoch;

  QueuedTripMilestone copyWith({
    int? retryCount,
    String? status,
  }) {
    return QueuedTripMilestone(
      operationId: operationId,
      rideId: rideId,
      driverId: driverId,
      action: action,
      enteredPin: enteredPin,
      stopIndex: stopIndex,
      skipped: skipped,
      lat: lat,
      lng: lng,
      clientTimestampMs: clientTimestampMs,
      retryCount: retryCount ?? this.retryCount,
      status: status ?? this.status,
    );
  }

  Map<String, dynamic> toMap() => {
        'operationId': operationId,
        'rideId': rideId,
        'driverId': driverId,
        'action': action,
        if (enteredPin != null) 'enteredPin': enteredPin,
        if (stopIndex != null) 'stopIndex': stopIndex,
        if (skipped) 'skipped': skipped,
        if (lat != null) 'lat': lat,
        if (lng != null) 'lng': lng,
        'clientTimestampMs': clientTimestampMs,
        'retryCount': retryCount,
        'status': status,
      };

  factory QueuedTripMilestone.fromMap(Map<String, dynamic> map) {
    return QueuedTripMilestone(
      operationId: map['operationId']?.toString(),
      rideId: map['rideId']?.toString() ?? '',
      driverId: map['driverId']?.toString() ?? '',
      action: map['action']?.toString() ?? '',
      enteredPin: map['enteredPin']?.toString(),
      stopIndex: (map['stopIndex'] as num?)?.toInt(),
      skipped: map['skipped'] == true,
      lat: (map['lat'] as num?)?.toDouble(),
      lng: (map['lng'] as num?)?.toDouble(),
      clientTimestampMs: (map['clientTimestampMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      retryCount: (map['retryCount'] as num?)?.toInt() ?? 0,
      status: map['status']?.toString() ?? 'queued',
    );
  }
}

/// Disk-backed FIFO Trip Milestone & Local PIN Vault.
/// Survives app restarts, swipe-kills, and 2G/3G dead zones by persisting
/// the active [RideModel] snapshot (including 4-digit boarding PIN) and
/// queued milestones in [NativeStorageService].
class OfflineTripMilestoneQueue {
  static final OfflineTripMilestoneQueue instance =
      OfflineTripMilestoneQueue._internal();

  factory OfflineTripMilestoneQueue({
    NativeStorageService? storage,
    DateTime Function()? now,
  }) {
    if (storage == null && now == null) return instance;
    return OfflineTripMilestoneQueue._internal(storage: storage, now: now);
  }

  OfflineTripMilestoneQueue._internal({
    NativeStorageService? storage,
    DateTime Function()? now,
  })  : _storage = storage ?? NativeStorageService(),
        _now = now ?? DateTime.now;

  static const int maxQueueCapacity = 64;
  static const int maxPinFailures = 5;
  static const Duration pinLockoutWindow = Duration(seconds: 60);

  final NativeStorageService _storage;
  final DateTime Function() _now;
  final SerialAsyncQueue _serialQueue = SerialAsyncQueue();
  final BoundedRingQueue<QueuedTripMilestone> _ring =
      BoundedRingQueue<QueuedTripMilestone>(capacity: maxQueueCapacity);

  final ValueNotifier<int> pendingCountNotifier = ValueNotifier<int>(0);
  final ValueNotifier<bool> isSyncingNotifier = ValueNotifier<bool>(false);

  String _activeUid = 'anonymous';
  bool _hydrated = false;
  Timer? _backoffTimer;
  int _backoffStep = 0;

  // Per-rideId failed PIN timestamps for 5-attempt / 60s brute-force guard
  final Map<String, List<DateTime>> _pinFailureTimestamps = {};

  static String queueStorageKey(String uid) => 'offline_milestone_queue_$uid';
  static String snapshotStorageKey(String uid) => 'active_ride_snapshot_$uid';

  int get pendingCount => pendingCountNotifier.value;
  bool get isSyncing => isSyncingNotifier.value;

  List<QueuedTripMilestone> get pendingMilestones =>
      List<QueuedTripMilestone>.unmodifiable(_ring.toList());

  Future<void> bindUser(String uid) async {
    final normalized = uid.trim().isEmpty ? 'anonymous' : uid.trim();
    if (_activeUid != normalized || !_hydrated) {
      _activeUid = normalized;
      await hydrate(uid: normalized);
    }
  }

  Future<void> hydrate({String? uid}) async {
    final targetUid = uid ?? _activeUid;
    _activeUid = targetUid;
    _ring.clear();
    final raw = await _storage.getString(queueStorageKey(targetUid));
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              _ring.enqueue(
                QueuedTripMilestone.fromMap(Map<String, dynamic>.from(item)),
              );
            }
          }
        }
      } catch (e) {
        debugPrint('[OfflineTripMilestoneQueue] hydrate decode error: $e');
      }
    }
    _hydrated = true;
    pendingCountNotifier.value = _ring.length;
  }

  Future<void> _persist() async {
    final encoded = jsonEncode(_ring.toList().map((m) => m.toMap()).toList());
    await _storage.setString(queueStorageKey(_activeUid), encoded);
    pendingCountNotifier.value = _ring.length;
  }

  /// Persists the active [RideModel] snapshot (including `pin`, `stops`,
  /// `agreedFare`, and `activeLegs`) locally so offline PIN validation and
  /// Passenger pickup PIN display remain available during signal drops.
  Future<void> cacheActiveRideSnapshot(String uid, RideModel ride) async {
    if (uid.trim().isEmpty) return;
    if (ride.status == RideStatus.completed ||
        ride.status == RideStatus.cancelled) {
      await clearCachedRideSnapshot(uid);
      return;
    }
    try {
      final map = ride.toMap()..['id'] = ride.id;
      await _storage.setString(snapshotStorageKey(uid), jsonEncode(map));
    } catch (e) {
      debugPrint('[OfflineTripMilestoneQueue] snapshot save error: $e');
    }
  }

  Future<RideModel?> getCachedRideSnapshot(String uid) async {
    if (uid.trim().isEmpty) return null;
    final raw = await _storage.getString(snapshotStorageKey(uid));
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        return RideModel.fromMap(map, docId: map['id']?.toString());
      }
    } catch (e) {
      debugPrint('[OfflineTripMilestoneQueue] snapshot read error: $e');
    }
    return null;
  }

  Future<void> clearCachedRideSnapshot(String uid) async {
    if (uid.trim().isEmpty) return;
    await _storage.setString(snapshotStorageKey(uid), '');
  }

  /// Validates a 4-digit boarding PIN locally in < 1 ms against [expectedPin]
  /// or the cached [RideModel] snapshot, enforcing a 5-attempt / 60-second
  /// brute-force lockout per [rideId].
  Future<PinVerificationResult> verifyPinLocally(
    String rideId,
    String enteredPin, {
    String? expectedPin,
    String? uid,
  }) async {
    final now = _now();
    final cutoff = now.subtract(pinLockoutWindow);
    final failures = _pinFailureTimestamps.putIfAbsent(rideId, () => <DateTime>[])
      ..removeWhere((ts) => ts.isBefore(cutoff));

    if (failures.length >= maxPinFailures) {
      return const PinVerificationResult(
        isValid: false,
        isLockedOut: true,
        errorMessage:
            'Too many incorrect PIN attempts. Wait 60s or check with Passenger.',
      );
    }

    var targetPin = expectedPin?.trim() ?? '';
    if (targetPin.isEmpty) {
      final snap = await getCachedRideSnapshot(uid ?? _activeUid);
      if (snap != null && snap.id == rideId) {
        targetPin = snap.pin.trim();
      }
    }

    final normalizedInput = enteredPin.trim();
    if (targetPin.isNotEmpty && normalizedInput == targetPin) {
      _pinFailureTimestamps.remove(rideId);
      return const PinVerificationResult(isValid: true);
    }

    failures.add(now);
    if (failures.length >= maxPinFailures) {
      return const PinVerificationResult(
        isValid: false,
        isLockedOut: true,
        errorMessage:
            'Too many incorrect PIN attempts. Wait 60s or check with Passenger.',
      );
    }
    return const PinVerificationResult(
      isValid: false,
      errorMessage: 'Incorrect 4-digit boarding PIN.',
    );
  }

  Future<void> enqueue(QueuedTripMilestone milestone) async {
    if (!_hydrated) {
      await hydrate(uid: _activeUid);
    }
    final existing = _ring.toList();
    if (existing.any((m) => m.operationId == milestone.operationId)) {
      return;
    }
    _ring.enqueue(milestone);
    await _persist();
  }

  /// Replays queued milestones in strict chronological FIFO order per `rideId`
  /// via [SerialAsyncQueue] with exponential backoff (`3s -> 6s -> 12s -> 30s`).
  Future<int> flushQueue({
    required Future<MilestoneReplayOutcome> Function(QueuedTripMilestone)
        executor,
  }) async {
    if (!_hydrated) {
      await hydrate(uid: _activeUid);
    }
    if (_ring.isEmpty || isSyncingNotifier.value) return 0;

    return _serialQueue.enqueue<int>('flush_$_activeUid', () async {
      isSyncingNotifier.value = true;
      var syncedCount = 0;
      try {
        while (_ring.isNotEmpty) {
          final currentList = _ring.toList();
          final head = currentList.first;
          final outcome = await executor(head);

          if (outcome == MilestoneReplayOutcome.synced ||
              outcome == MilestoneReplayOutcome.alreadySynced ||
              outcome == MilestoneReplayOutcome.permanentConflict) {
            currentList.removeAt(0);
            _ring.clear();
            for (final item in currentList) {
              _ring.enqueue(item);
            }
            await _persist();
            if (outcome != MilestoneReplayOutcome.permanentConflict) {
              syncedCount++;
            }
            _backoffStep = 0;
          } else {
            // Retryable network failure: update retryCount and schedule backoff
            currentList[0] = head.copyWith(
              retryCount: head.retryCount + 1,
              status: 'queued',
            );
            _ring.clear();
            for (final item in currentList) {
              _ring.enqueue(item);
            }
            await _persist();
            _scheduleBackoff(executor);
            break;
          }
        }
      } finally {
        isSyncingNotifier.value = false;
      }
      return syncedCount;
    });
  }

  void _scheduleBackoff(
    Future<MilestoneReplayOutcome> Function(QueuedTripMilestone) executor,
  ) {
    _backoffTimer?.cancel();
    final delaySec = math.min(30, 3 * (1 << _backoffStep.clamp(0, 4)));
    _backoffStep = math.min(4, _backoffStep + 1);
    _backoffTimer = Timer(Duration(seconds: delaySec), () {
      unawaited(flushQueue(executor: executor));
    });
  }

  Future<void> clearAll() async {
    _backoffTimer?.cancel();
    _ring.clear();
    await _persist();
  }
}
