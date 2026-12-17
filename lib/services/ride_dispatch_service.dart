import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import '../core/constants/app_constants.dart';
import '../domain/models/ride_status.dart';
import 'auth_service.dart';
import 'firestore/firestore_ride_service.dart';
import 'native/cloud_functions_client.dart';

/// Outcome of an atomic driver ride acceptance attempt.
enum RideAcceptOutcome {
  accepted,
  expired,
  alreadyCancelled,
  alreadyTaken,
  unauthenticated,
  error,
}

/// Handles atomic ride acceptance, TTL auto-discard, clock-skew calibration,
/// and dual-mode Cancel / Decline transitions across Cloud Functions, Firestore,
/// and in-memory unit-test fallback.
class RideDispatchService {
  RideDispatchService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    FirestoreRideService? rideService,
  })  : _injectedDb = firestore,
        _injectedAuth = auth,
        _rideService = rideService;

  final FirebaseFirestore? _injectedDb;
  final FirebaseAuth? _injectedAuth;
  final FirestoreRideService? _rideService;

  int _cachedClockOffsetMs = 0;
  DateTime? _lastCalibratedAt;

  int get clockOffsetMs => _cachedClockOffsetMs;

  FirebaseFirestore? get _db {
    if (_injectedDb != null) return _injectedDb;
    try {
      if (Firebase.apps.isNotEmpty) {
        return FirebaseFirestore.instance;
      }
    } catch (_) {}
    return null;
  }

  FirebaseAuth? get _auth {
    if (_injectedAuth != null) return _injectedAuth;
    try {
      if (Firebase.apps.isNotEmpty) {
        return FirebaseAuth.instance;
      }
    } catch (_) {}
    return null;
  }

  /// Resolves real Firebase UID. Only falls back to a deterministic demo driver ID
  /// in offline / unit-test mode (`_db == null`), never against live production
  /// `firestore.rules` where `isRealUser()` requires an authenticated user.
  String resolveDriverId({String? fallbackDemoId}) {
    final uid = _auth?.currentUser?.uid;
    if (uid != null && uid.isNotEmpty) return uid;
    if (_db != null) return '';
    if (fallbackDemoId != null && fallbackDemoId.isNotEmpty) {
      return fallbackDemoId;
    }
    return 'demo_driver_01';
  }

  /// Estimates `serverNowMs - localNowMs` using a lightweight Firestore serverTimestamp
  /// round-trip (falls back to 0 when offline or in unit tests).
  Future<int> calibrateServerClockOffset({bool force = false}) async {
    if (!force &&
        _lastCalibratedAt != null &&
        DateTime.now().difference(_lastCalibratedAt!) < const Duration(minutes: 5)) {
      return _cachedClockOffsetMs;
    }

    final db = _db;
    final uid = _auth?.currentUser?.uid;
    if (db == null || uid == null || uid.isEmpty) {
      return _cachedClockOffsetMs;
    }

    try {
      final probeRef = db
          .collection(AppConstants.driversCollection)
          .doc(uid)
          .collection('_clock_sync')
          .doc('probe');
      final beforeMs = DateTime.now().millisecondsSinceEpoch;
      await probeRef.set({'ts': FieldValue.serverTimestamp()}, SetOptions(merge: true));
      final snap = await probeRef.get(const GetOptions(source: Source.server));
      final afterMs = DateTime.now().millisecondsSinceEpoch;
      final serverTs = snap.data()?['ts'];
      if (serverTs is Timestamp) {
        final localMidMs = (beforeMs + afterMs) ~/ 2;
        _cachedClockOffsetMs = serverTs.millisecondsSinceEpoch - localMidMs;
        _lastCalibratedAt = DateTime.now();
      }
    } catch (e) {
      debugPrint('[RideDispatchService] Clock-skew calibration skipped: $e');
    }
    return _cachedClockOffsetMs;
  }

  static bool _isOpenStatus(String rawStatus) {
    final upper = rawStatus.trim().toUpperCase();
    return upper == 'REQUESTED' || upper == 'SEARCHING' || upper == 'PENDING';
  }

  static bool _isActiveAssignedStatus(String rawStatus) {
    final upper = rawStatus.trim().toUpperCase();
    return upper == 'ACCEPTED' || upper == 'ARRIVING' || upper == 'DRIVER_ARRIVED';
  }

  static int? _parseExpiresAtMs(dynamic rawExpiresAt) {
    if (rawExpiresAt == null) return null;
    if (rawExpiresAt is Timestamp) return rawExpiresAt.millisecondsSinceEpoch;
    if (rawExpiresAt is DateTime) return rawExpiresAt.millisecondsSinceEpoch;
    if (rawExpiresAt is num) return rawExpiresAt.toInt();
    if (rawExpiresAt is String) {
      return DateTime.tryParse(rawExpiresAt)?.millisecondsSinceEpoch;
    }
    return null;
  }

  /// Evaluates whether a ride should be discarded on the driver client.
  bool isRideDiscardedOrExpired(
    Map<String, dynamic> data, {
    String? driverId,
    int? clockOffsetMs,
  }) {
    final status = (data['status'] ?? '').toString();
    if (!_isOpenStatus(status)) return true;

    if (driverId != null && driverId.isNotEmpty) {
      final declined = data['declinedByDrivers'];
      if (declined is List && declined.map((e) => e.toString()).contains(driverId)) {
        return true;
      }
    }

    final expiresAtMs = _parseExpiresAtMs(data['expiresAt']);
    if (expiresAtMs != null) {
      final offset = clockOffsetMs ?? _cachedClockOffsetMs;
      final adjustedNowMs = DateTime.now().millisecondsSinceEpoch + offset;
      return adjustedNowMs >= expiresAtMs;
    }
    return false;
  }

  /// Marks an expired ride as `EXPIRED` only if still unassigned, past `expiresAt`,
  /// and there are zero `PENDING` offers in `ride_offers`.
  Future<void> markRideExpiredIfPending(
    String rideId, {
    int? clockOffsetMs,
  }) async {
    final offset = clockOffsetMs ?? _cachedClockOffsetMs;
    final db = _db;
    if (db == null) {
      final service = _rideService ?? FirestoreRideService();
      final mem = await service.getRide(rideId);
      if (mem != null &&
          mem.status == RideStatus.requested &&
          mem.isExpired(clockOffsetMs: offset)) {
        service.putMemoryRide(
          mem.copyWith(
            status: RideStatus.expired,
            discardReason: 'timeout',
            expiredAt: DateTime.now(),
          ),
        );
      }
      return;
    }

    try {
      // Do not globally expire a ride while any counter-offer is still PENDING.
      final pendingOffers = await db
          .collection(AppConstants.rideOffersCollection)
          .where('rideId', isEqualTo: rideId)
          .where('status', isEqualTo: 'PENDING')
          .limit(1)
          .get();
      if (pendingOffers.docs.isNotEmpty) return;

      final rideRef = db.collection(AppConstants.ridesCollection).doc(rideId);
      await db.runTransaction((tx) async {
        final snap = await tx.get(rideRef);
        if (!snap.exists || snap.data() == null) return;
        final data = snap.data()!;
        final status = (data['status'] ?? '').toString();
        if (!_isOpenStatus(status)) return;

        final expiresAtMs = _parseExpiresAtMs(data['expiresAt']);
        final adjustedNowMs = DateTime.now().millisecondsSinceEpoch + offset;
        if (expiresAtMs != null && adjustedNowMs >= expiresAtMs) {
          tx.update(rideRef, {
            'status': 'EXPIRED',
            'discardReason': 'timeout',
            'expiredAt': FieldValue.serverTimestamp(),
          });
        }
      });
    } catch (e) {
      debugPrint('[RideDispatchService] markRideExpiredIfPending error: $e');
    }
  }

  /// Atomically accepts a ride.
  ///
  /// When Firebase is active and a user is signed in, routes through the
  /// authoritative `submitOffer` Path A Cloud Function so competing offers are
  /// expired, RTDB tracking is initialized, and the passenger receives the
  /// `OFFER_ACCEPTED` FCM push. Falls back to in-memory transaction only in
  /// unit-test / offline mode (`_db == null`).
  Future<RideAcceptOutcome> acceptRide({
    required String rideId,
    required String driverName,
    required String vehicleInfo,
    double? acceptedFare,
    String? fallbackDemoDriverId,
    String? expectedPhone,
    void Function(bool)? onRequiresReauth,
    int? clockOffsetMs,
  }) async {
    lastAcceptErrorMessage = null;
    lastAcceptErrorCode = null;
    lastAcceptErrorHttpStatus = null;
    lastAcceptErrorDetails = null;
    final offset = clockOffsetMs ?? _cachedClockOffsetMs;
    final db = _db;

    if (db == null) {
      final driverId = resolveDriverId(fallbackDemoId: fallbackDemoDriverId);
      final service = _rideService ?? FirestoreRideService();
      final mem = await service.getRide(rideId);
      if (mem == null) return RideAcceptOutcome.alreadyCancelled;
      if (mem.status == RideStatus.cancelled) return RideAcceptOutcome.alreadyCancelled;
      if (mem.status == RideStatus.expired) return RideAcceptOutcome.expired;
      if (mem.status != RideStatus.requested) return RideAcceptOutcome.alreadyTaken;
      if (mem.driverId != null && mem.driverId!.isNotEmpty && mem.driverId != driverId) {
        return RideAcceptOutcome.alreadyTaken;
      }
      if (mem.isExpired(clockOffsetMs: offset)) {
        service.putMemoryRide(
          mem.copyWith(
            status: RideStatus.expired,
            discardReason: 'timeout',
            expiredAt: DateTime.now(),
          ),
        );
        return RideAcceptOutcome.expired;
      }
      service.putMemoryRide(
        mem.copyWith(
          status: RideStatus.accepted,
          driverId: driverId,
          acceptedFare: acceptedFare ?? mem.offeredFare,
        ),
      );
      return RideAcceptOutcome.accepted;
    }

    final User hydratedUser;
    try {
      hydratedUser = await AuthService.ensureAuthenticatedUser(
        phoneNumber: expectedPhone,
        expectedUid: fallbackDemoDriverId,
        actionLabel: 'accept rides',
        onRequiresReauth: onRequiresReauth,
        authOverride: _injectedAuth,
      );
    } on AuthSessionRequiredException {
      return RideAcceptOutcome.unauthenticated;
    }
    final driverId = hydratedUser.uid;

    try {
      final rideSnap =
          await db.collection(AppConstants.ridesCollection).doc(rideId).get();
      if (!rideSnap.exists || rideSnap.data() == null) {
        return RideAcceptOutcome.alreadyCancelled;
      }
      final data = rideSnap.data()!;
      final status = (data['status'] ?? '').toString().toUpperCase();
      final existingDriver = (data['driverId'] ?? '').toString();
      if (status == 'CANCELLED') return RideAcceptOutcome.alreadyCancelled;
      if (status == 'EXPIRED') return RideAcceptOutcome.expired;
      if (!_isOpenStatus(status)) return RideAcceptOutcome.alreadyTaken;
      if (existingDriver.isNotEmpty && existingDriver != driverId) {
        return RideAcceptOutcome.alreadyTaken;
      }
      final expiresAtMs = _parseExpiresAtMs(data['expiresAt']);
      final adjustedNowMs = DateTime.now().millisecondsSinceEpoch + offset;
      if (expiresAtMs != null && adjustedNowMs >= expiresAtMs) {
        return RideAcceptOutcome.expired;
      }

      try {
        await _auth?.currentUser?.getIdToken(true);
      } catch (_) {}

      final resolvedFare =
          acceptedFare ?? (data['offeredFare'] as num?)?.toDouble() ?? 50.0;

      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'submitOffer',
        {
          'rideId': rideId,
          'counterFare': resolvedFare,
          'offeredFare': resolvedFare,
          'driverName': driverName,
        },
      );
      final serverStatus = (res['status'] ?? '').toString().toUpperCase();
      if (serverStatus == 'ACCEPTED') {
        return RideAcceptOutcome.accepted;
      }
      return RideAcceptOutcome.error;
    } on AppFunctionException catch (e, st) {
      debugPrint(
        '[RideDispatchService] submitOffer failed: code=${e.code} http=${e.httpStatus} msg=${e.message}\n$st',
      );
      lastAcceptErrorCode = e.code;
      lastAcceptErrorHttpStatus = e.httpStatus;
      lastAcceptErrorMessage = sanitizeAcceptErrorMessage(e);
      lastAcceptErrorDetails = st.toString().split('\n').take(3).join(' | ');
      final msg = e.message.toLowerCase();
      if (e.code == 'unauthenticated') return RideAcceptOutcome.unauthenticated;
      if (e.code == 'not-found') return RideAcceptOutcome.alreadyCancelled;
      if (e.code == 'already-exists' ||
          msg.contains('already') ||
          msg.contains('no longer open')) {
        return RideAcceptOutcome.alreadyTaken;
      }
      if (msg.contains('expired')) return RideAcceptOutcome.expired;
      if (msg.contains('cancelled')) return RideAcceptOutcome.alreadyCancelled;
      return RideAcceptOutcome.error;
    } catch (e, st) {
      debugPrint('[RideDispatchService] acceptRide failed: $e\n$st');
      lastAcceptErrorCode = 'internal';
      lastAcceptErrorHttpStatus = null;
      lastAcceptErrorMessage =
          'Network or unexpected error while accepting ride. Please check your connection and try again.';
      lastAcceptErrorDetails = '${e.runtimeType}: $e';
      return RideAcceptOutcome.error;
    }
  }

  String? lastAcceptErrorMessage;
  String? lastAcceptErrorCode;
  int? lastAcceptErrorHttpStatus;
  String? lastAcceptErrorDetails;

  static String sanitizeAcceptErrorMessage(AppFunctionException e) {
    final raw = e.message.trim();
    switch (e.code) {
      case 'failed-precondition':
      case 'permission-denied':
      case 'invalid-argument':
      case 'app-check-failed':
        return raw.isNotEmpty
            ? raw
            : 'Unable to accept ride due to account or vehicle verification.';
      case 'unavailable':
      case 'deadline-exceeded':
        return 'Connection timed out while accepting ride. Please check your internet and try again.';
      default:
        return raw.isNotEmpty
            ? raw
            : 'Could not accept ride. Please try again.';
    }
  }

  /// Keeps Cancel/Decline working both before acceptance (incoming offer)
  /// and during an active trip (`ACCEPTED` / `DRIVER_ARRIVED`).
  Future<void> cancelOrDeclineRide({
    required String rideId,
    String? fallbackDemoDriverId,
    String reason = 'driver_cancelled',
    bool cancelEntireRide = false,
  }) async {
    final driverId = resolveDriverId(fallbackDemoId: fallbackDemoDriverId);
    final db = _db;

    if (db == null) {
      final service = _rideService ?? FirestoreRideService();
      final mem = await service.getRide(rideId);
      if (mem == null) return;
      if (mem.status == RideStatus.requested) {
        if (cancelEntireRide) {
          service.putMemoryRide(
            mem.copyWith(
              status: RideStatus.cancelled,
              cancelledBy: 'driver',
              cancelReason: reason,
            ),
          );
        } else {
          final nextDeclined = List<String>.from(mem.declinedByDrivers);
          if (!nextDeclined.contains(driverId)) nextDeclined.add(driverId);
          service.putMemoryRide(mem.copyWith(declinedByDrivers: nextDeclined));
        }
      } else if (mem.driverId == driverId &&
          (mem.status == RideStatus.accepted || mem.status == RideStatus.driverArrived)) {
        service.putMemoryRide(
          mem.copyWith(
            status: RideStatus.cancelled,
            cancelledBy: 'driver',
            cancelReason: reason,
          ),
        );
      }
      return;
    }

    if (driverId.isEmpty) return;

    final rideRef = db.collection(AppConstants.ridesCollection).doc(rideId);
    final driverRef = db.collection(AppConstants.driversCollection).doc(driverId);

    await db.runTransaction((tx) async {
      final snap = await tx.get(rideRef);
      if (!snap.exists || snap.data() == null) return;

      final data = snap.data()!;
      final status = (data['status'] ?? '').toString();
      final assignedDriver = (data['driverId'] ?? '').toString();

      if (_isOpenStatus(status)) {
        if (cancelEntireRide) {
          tx.update(rideRef, {
            'status': 'CANCELLED',
            'cancelledBy': 'driver',
            'cancelReason': reason,
            'cancellationReason': reason,
            'cancelledAt': FieldValue.serverTimestamp(),
          });
        } else {
          tx.update(rideRef, {
            'declinedByDrivers': FieldValue.arrayUnion([driverId]),
          });
        }
      } else if (assignedDriver == driverId && _isActiveAssignedStatus(status)) {
        tx.update(rideRef, {
          'status': 'CANCELLED',
          'cancelledBy': 'driver',
          'cancelReason': reason,
          'cancellationReason': reason,
          'cancelledAt': FieldValue.serverTimestamp(),
        });
        tx.set(
          driverRef,
          {
            'activeRideId': FieldValue.delete(),
            'isAvailable': true,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      }
    });
  }
}
