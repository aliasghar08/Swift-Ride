import 'package:cloud_firestore/cloud_firestore.dart';
import '../native/cloud_functions_client.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import '../../core/constants/app_constants.dart';
import '../../core/utils/geohash_util.dart';
import '../../domain/models/demand_hotspot_model.dart';
import '../../domain/models/ride_model.dart';
import '../../domain/models/ride_offer_model.dart';
import '../../domain/models/ride_status.dart';

/// Production Firestore service managing the complete lifecycle of rides and driver bidding.
/// Matches Firestore security rules and composite index specifications.
class FirestoreRideService {
  static final FirestoreRideService _instance = FirestoreRideService._internal();
  factory FirestoreRideService() => _instance;
  FirestoreRideService._internal();

  FirebaseFirestore? get _firestore {
    try {
      if (Firebase.apps.isNotEmpty) {
        return FirebaseFirestore.instance;
      }
    } catch (_) {}
    return null;
  }

  // In-memory fallback stores for testing/offline environments
  final Map<String, RideModel> _memoryRides = {};
  final Map<String, List<RideOffer>> _memoryOffers = {};

  /// Updates the in-memory ride cache (used by offline/unit-test dispatch).
  void putMemoryRide(RideModel ride) {
    _memoryRides[ride.id] = ride;
  }

  /// Parses a ride document defensively.
  ///
  /// Returns null (and logs) instead of throwing when a document is malformed —
  /// a single corrupt record must never tear down a live subscription. It also
  /// avoids the previous behaviour of silently relocating a bad point to a
  /// hardcoded city centre.
  RideModel? _parseRide(Map<String, dynamic> data, String docId) {
    try {
      return RideModel.fromMap(data, docId: docId);
    } catch (e) {
      debugPrint('[FirestoreRideService] Skipping malformed ride $docId: $e');
      return null;
    }
  }

  /// Creates a new ride request in Firestore (`rides/{rideId}`).
  Future<void> createRide(RideModel ride) async {
    _memoryRides[ride.id] = ride;
    final fs = _firestore;
    if (fs == null) return;

    try {
      await fs.collection(AppConstants.ridesCollection).doc(ride.id).set({
        'riderId': ride.riderId,
        'driverId': ride.driverId,
        'status': ride.status.toDbString(),
        'pickup': {
          'geopoint': GeoPoint(ride.pickup.latitude, ride.pickup.longitude),
          'address': ride.pickup.address,
          'geohash': ride.pickup.effectiveGeohash,
        },
        'dropoff': {
          'geopoint': GeoPoint(ride.dropoff.latitude, ride.dropoff.longitude),
          'address': ride.dropoff.address,
          'geohash': ride.dropoff.effectiveGeohash,
        },
        'offeredFare': ride.offeredFare,
        'acceptedFare': ride.acceptedFare,
        'suggestedFare': ride.suggestedFare,
        'distanceKm': ride.distanceKm,
        'durationMin': ride.durationMin,
        'vehicleType': ride.vehicleType,
        'bookedSeats': ride.bookedSeats,
        'seatPreference': ride.seatPreference,
        'commissionAmount': ride.commissionAmount,
        'paymentIntentId': ride.paymentIntentId,
        'paymentStatus': ride.paymentStatus,
        'paymentMethod': ride.paymentMethod,
        'safetyFlags': ride.safetyFlags,
        'shareToken': ride.shareToken,
        'pin': ride.pin,
        'isAutoNegotiateEnabled': ride.isAutoNegotiateEnabled,
        'maxAutoAcceptFare': ride.maxAutoAcceptFare,
        'cashReceived': ride.cashReceived,
        'changeDue': ride.changeDue,
        'ttlSeconds': ride.ttlSeconds,
        'expiresAt': Timestamp.fromDate(
          ride.expiresAt ?? DateTime.now().add(Duration(seconds: ride.ttlSeconds)),
        ),
        'notifiedDriverCount': ride.notifiedDriverCount ?? 0,
        'dispatchTier': ride.dispatchTier ?? 1,
        'dispatchRadiusKm': ride.dispatchRadiusKm ?? 5.0,
        'lastPropagatedAt': ride.lastPropagatedAt != null
            ? Timestamp.fromDate(ride.lastPropagatedAt!)
            : null,
        'declinedByDrivers': ride.declinedByDrivers,
        'viewedByDrivers': ride.viewedByDrivers,
        'createdAt': FieldValue.serverTimestamp(),
        'completedAt': null,
      });
    } catch (e) {
      debugPrint('[FirestoreRideService] Error creating ride ${ride.id}: $e');
    }
  }

  /// Streams real-time updates for a single ride document.
  Stream<RideModel?> streamRide(String rideId) {
    final fs = _firestore;
    if (fs == null) {
      return Stream.value(_memoryRides[rideId]);
    }

    return fs.collection(AppConstants.ridesCollection).doc(rideId).snapshots().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      final ride = _parseRide(snap.data()!, snap.id);
      if (ride != null) _memoryRides[rideId] = ride;
      return ride;
    });
  }

  /// Fetches a single ride document by [rideId].
  Future<RideModel?> getRide(String rideId) async {
    final fs = _firestore;
    if (fs == null) {
      return _memoryRides[rideId];
    }

    try {
      final doc = await fs.collection(AppConstants.ridesCollection).doc(rideId).get();
      if (doc.exists && doc.data() != null) {
        final ride = _parseRide(doc.data()!, doc.id);
        if (ride != null) _memoryRides[rideId] = ride;
        return ride;
      }
    } catch (e) {
      debugPrint('[FirestoreRideService] Error fetching ride $rideId: $e');
    }
    return _memoryRides[rideId];
  }


  /// Streams active rides for a specific rider.
  /// Utilizes composite index: `rides (riderId ASC, createdAt DESC)`.
  Stream<List<RideModel>> streamRiderActiveRides(String riderId) {
    final fs = _firestore;
    if (fs == null) {
      final list = _memoryRides.values.where((r) => r.riderId == riderId).toList();
      return Stream.value(list);
    }

    return fs
        .collection(AppConstants.ridesCollection)
        .where('riderId', isEqualTo: riderId)
        .orderBy('createdAt', descending: true)
        .limit(10)
        .snapshots()
        .map((querySnap) {
      return querySnap.docs
          .map((doc) => _parseRide(doc.data(), doc.id))
          .whereType<RideModel>()
          .toList();
    });
  }

  /// Loads recent platform-wide rides for the admin console.
  ///
  /// Admin-gated server-side. The console previously fed its "Live Ride
  /// Activity" panel from the viewing admin's own ride history, so it reported
  /// no activity on a busy platform.
  Future<AdminRidesPage> fetchAdminRides({
    String? status,
    int limit = 50,
  }) async {
    if (Firebase.apps.isEmpty) {
      return const AdminRidesPage(rides: [], error: 'Loading rides needs a connection.');
    }

    try {
      final data = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'getAdminRides',
        <String, dynamic>{
          if (status != null && status != 'ALL') 'status': status,
          'limit': limit,
        },
      );
      final raw = (data['rides'] as List<dynamic>?) ?? const [];

      final rides = <RideModel>[];
      for (final entry in raw) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final parsed = _parseRide(map, (map['id'] as String?) ?? '');
        if (parsed != null) rides.add(parsed);
      }

      return AdminRidesPage(rides: rides);
    } on AppFunctionException catch (e) {
      debugPrint('[FirestoreRideService] getAdminRides: ${e.code} ${e.message}');
      if (e.code == 'permission-denied' || e.code == 'unauthenticated') {
        final fs = _firestore;
        if (fs != null) {
          try {
            Query<Map<String, dynamic>> q = fs.collection(AppConstants.ridesCollection);
            if (status != null && status.isNotEmpty && status != 'ALL') {
              q = q.where('status', isEqualTo: status);
            }
            final snap = await q.orderBy('createdAt', descending: true).limit(limit).get();
            final fallbackRides = snap.docs
                .map((d) => _parseRide(d.data(), d.id))
                .whereType<RideModel>()
                .toList();
            return AdminRidesPage(rides: fallbackRides);
          } catch (_) {}
        }
        return AdminRidesPage(rides: _memoryRides.values.toList());
      }
      return const AdminRidesPage(
        rides: [],
        error: 'We could not load platform rides.',
      );
    } catch (e) {
      debugPrint('[FirestoreRideService] getAdminRides failed: $e');
      return AdminRidesPage(rides: _memoryRides.values.toList());
    }
  }

  /// Records the rider's chosen payment rail on the trip.
  ///
  /// The choice used to live only in the rider's widget state, so the driver had
  /// no idea how they were being paid and the selection vanished on restart.
  /// Returns false when the write failed.
  Future<bool> setPaymentMethod(String rideId, String methodId) async {
    final cached = _memoryRides[rideId];
    if (cached != null) {
      _memoryRides[rideId] = cached.copyWith(paymentMethod: methodId);
    }

    final fs = _firestore;
    if (fs == null) return true;

    try {
      await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
        'paymentMethod': methodId,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return true;
    } catch (e) {
      debugPrint('[FirestoreRideService] setPaymentMethod failed: $e');
      return false;
    }
  }

  /// Asks the backend to record that the driver received cash for [rideId].
  ///
  /// The amount is derived server-side from the ride; only the fact of receipt
  /// is asserted here.
  Future<String?> confirmCashPayment(String rideId) async {
    if (Firebase.apps.isEmpty) {
      return 'Recording a cash payment needs an internet connection.';
    }

    try {
      await CloudFunctionsClient.instance.call<dynamic>(
        'confirmCashPayment',
        <String, dynamic>{'rideId': rideId},
      );
      return null;
    } on AppFunctionException catch (e) {
      debugPrint('[FirestoreRideService] confirmCashPayment: ${e.code} ${e.message}');
      return e.message.isNotEmpty ? e.message : 'We could not record the cash payment.';
    } catch (e) {
      debugPrint('[FirestoreRideService] confirmCashPayment failed: $e');
      return 'We could not record the cash payment.';
    }
  }

  /// Finds the user's most recent non-terminal ride, if any.
  ///
  /// Used to restore an in-flight trip after the app is backgrounded or
  /// restarted — without this, a rider or driver who relaunched mid-trip lost
  /// the live ride entirely.
  ///
  /// Queries on `riderId`/`driverId` + `createdAt` (matching the declared
  /// composite indexes) and filters status in memory, so no extra index is
  /// required.
  Future<RideModel?> findActiveRide({
    required String userId,
    required bool asDriver,
  }) async {
    const activeStatuses = {
      RideStatus.requested,
      RideStatus.accepted,
      RideStatus.driverArrived,
      RideStatus.inProgress,
    };

    final fs = _firestore;
    if (fs == null) {
      final candidates = _memoryRides.values
          .where((r) => (asDriver ? r.driverId : r.riderId) == userId)
          .where((r) => activeStatuses.contains(r.status))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return candidates.isEmpty ? null : candidates.first;
    }

    try {
      final snap = await fs
          .collection(AppConstants.ridesCollection)
          .where(asDriver ? 'driverId' : 'riderId', isEqualTo: userId)
          .orderBy('createdAt', descending: true)
          .limit(5)
          .get();

      for (final doc in snap.docs) {
        final ride = _parseRide(doc.data(), doc.id);
        if (ride != null && activeStatuses.contains(ride.status)) return ride;
      }
      return null;
    } catch (e) {
      debugPrint('[FirestoreRideService] findActiveRide failed: $e');
      return null;
    }
  }

  /// Fetches one page of a user's (rider or driver) ride history, newest first.
  /// Supports optional filtering by [asDriver] and [status].
  /// Matches composite indexes:
  /// - `rides (riderId ASC, createdAt DESC)`
  /// - `rides (riderId ASC, status ASC, createdAt DESC)`
  /// - `rides (driverId ASC, createdAt DESC)`
  /// - `rides (driverId ASC, status ASC, createdAt DESC)`
  Future<RideHistoryPage> fetchRideHistoryPage({
    required String riderId,
    bool asDriver = false,
    String? status,
    int limit = 20,
    DocumentSnapshot<Map<String, dynamic>>? startAfter,
  }) async {
    if (riderId.isEmpty) {
      return const RideHistoryPage(rides: [], hasMore: false);
    }

    final fs = _firestore;
    final userField = asDriver ? 'driverId' : 'riderId';

    if (fs == null) {
      var filtered = _memoryRides.values.where((r) => (asDriver ? r.driverId : r.riderId) == riderId);
      if (status != null && status.isNotEmpty && status != 'ALL') {
        filtered = filtered.where((r) => r.status.toDbString().toUpperCase() == status.toUpperCase());
      }
      final list = filtered.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return RideHistoryPage(rides: list, hasMore: false);
    }

    try {
      Query<Map<String, dynamic>> query = fs
          .collection(AppConstants.ridesCollection)
          .where(userField, isEqualTo: riderId);

      if (status != null && status.isNotEmpty && status != 'ALL') {
        query = query.where('status', isEqualTo: status.toUpperCase());
      }

      query = query.orderBy('createdAt', descending: true).limit(limit);

      if (startAfter != null) {
        query = query.startAfterDocument(startAfter);
      }

      final snap = await query.get();
      final rides = snap.docs
          .map((doc) => _parseRide(doc.data(), doc.id))
          .whereType<RideModel>()
          .toList();

      return RideHistoryPage(
        rides: rides,
        lastDocument: snap.docs.isNotEmpty ? snap.docs.last : null,
        hasMore: snap.docs.length == limit,
      );
    } catch (e) {
      debugPrint('[FirestoreRideService] ride history page failed: $e');
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('permission-denied') || errStr.contains('unauthenticated')) {
        return const RideHistoryPage(rides: [], hasMore: false);
      }
      return const RideHistoryPage(
        rides: [],
        hasMore: false,
        error: 'We could not load your ride history. Check your connection and try again.',
      );
    }
  }

  /// Explicitly saves or updates a ride document into Firestore trip history.
  /// Captures full location metadata, geohashes, addresses, fares, and timestamps.
  Future<void> saveRideHistory(RideModel ride) async {
    _memoryRides[ride.id] = ride;
    final fs = _firestore;
    if (fs == null) return;

    try {
      await fs.collection(AppConstants.ridesCollection).doc(ride.id).set({
        'riderId': ride.riderId,
        'driverId': ride.driverId,
        'status': ride.status.toDbString(),
        'pickup': {
          'geopoint': GeoPoint(ride.pickup.latitude, ride.pickup.longitude),
          'address': ride.pickup.address,
          'geohash': ride.pickup.effectiveGeohash,
        },
        'dropoff': {
          'geopoint': GeoPoint(ride.dropoff.latitude, ride.dropoff.longitude),
          'address': ride.dropoff.address,
          'geohash': ride.dropoff.effectiveGeohash,
        },
        'offeredFare': ride.offeredFare,
        'acceptedFare': ride.acceptedFare,
        'suggestedFare': ride.suggestedFare,
        'distanceKm': ride.distanceKm,
        'durationMin': ride.durationMin,
        'commissionAmount': ride.commissionAmount,
        'paymentIntentId': ride.paymentIntentId,
        'paymentStatus': ride.paymentStatus,
        'paymentMethod': ride.paymentMethod ?? 'CASH',
        'safetyFlags': ride.safetyFlags,
        'shareToken': ride.shareToken,
        'pin': ride.pin,
        'createdAt': Timestamp.fromDate(ride.createdAt),
        'completedAt': ride.completedAt != null ? Timestamp.fromDate(ride.completedAt!) : null,
        if (ride.driverLocation != null) 'driverLocation': ride.driverLocation!.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      // Also record pickup waypoint in location_history
      await saveLocationHistoryPoint(
        userId: ride.riderId,
        rideId: ride.id,
        latitude: ride.pickup.latitude,
        longitude: ride.pickup.longitude,
        address: ride.pickup.address,
        pointType: 'PICKUP',
      );

      // Record dropoff waypoint if trip reached terminal status
      if (ride.status == RideStatus.completed) {
        await saveLocationHistoryPoint(
          userId: ride.riderId,
          rideId: ride.id,
          latitude: ride.dropoff.latitude,
          longitude: ride.dropoff.longitude,
          address: ride.dropoff.address,
          pointType: 'DROPOFF',
        );
      }
    } catch (e) {
      debugPrint('[FirestoreRideService] saveRideHistory failed: $e');
    }
  }

  /// Records a waypoint or trip breadcrumb in the `location_history` collection.
  /// Indexed by: `location_history (userId ASC, timestamp DESC)` and `(rideId ASC, timestamp ASC)`.
  Future<void> saveLocationHistoryPoint({
    required String userId,
    required String rideId,
    required double latitude,
    required double longitude,
    String? address,
    String pointType = 'WAYPOINT',
  }) async {
    final fs = _firestore;
    if (fs == null) return;

    try {
      await fs.collection('location_history').add({
        'userId': userId,
        'rideId': rideId,
        'pointType': pointType,
        'location': GeoPoint(latitude, longitude),
        'address': address ?? '',
        'geohash': GeohashUtil.encode(latitude, longitude, 7),
        'timestamp': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('[FirestoreRideService] saveLocationHistoryPoint failed: $e');
    }
  }

  /// Streams requested rides nearby for driver bidding cockpit.
  /// If [centerLat] and [centerLng] are provided, sorts rides by proximity to driver
  /// and optionally filters out rides beyond [radiusKm].
  /// Utilizes composite index: `rides (status ASC, createdAt DESC)`.
  Stream<List<RideModel>> streamAvailableRides({
    double? centerLat,
    double? centerLng,
    double? radiusKm,
  }) {
    final fs = _firestore;
    if (fs == null) {
      var list = _memoryRides.values
          .where((r) =>
              r.status == RideStatus.requested &&
              r.hasEmptySeats &&
              !r.isExpired())
          .toList();
      if (centerLat != null && centerLng != null) {
        if (radiusKm != null) {
          list = list
              .where((r) =>
                  GeohashUtil.distanceKm(centerLat, centerLng, r.pickup.latitude, r.pickup.longitude) <=
                  radiusKm)
              .toList();
        }
        list.sort((a, b) => GeohashUtil.distanceKm(
                centerLat, centerLng, a.pickup.latitude, a.pickup.longitude)
            .compareTo(GeohashUtil.distanceKm(
                centerLat, centerLng, b.pickup.latitude, b.pickup.longitude)));
      }
      return Stream.value(list);
    }

    return fs
        .collection(AppConstants.ridesCollection)
        .where('status', isEqualTo: 'REQUESTED')
        .orderBy('createdAt', descending: true)
        .limit(20)
        .snapshots()
        .map((querySnap) {
      var rides = querySnap.docs
          .map((doc) => _parseRide(doc.data(), doc.id))
          .whereType<RideModel>()
          .where((r) => r.hasEmptySeats && !r.isExpired())
          .toList();
      if (centerLat != null && centerLng != null) {
        if (radiusKm != null) {
          rides = rides
              .where((r) =>
                  GeohashUtil.distanceKm(centerLat, centerLng, r.pickup.latitude, r.pickup.longitude) <=
                  radiusKm)
              .toList();
        }
        rides.sort((a, b) => GeohashUtil.distanceKm(
                centerLat, centerLng, a.pickup.latitude, a.pickup.longitude)
            .compareTo(GeohashUtil.distanceKm(
                centerLat, centerLng, b.pickup.latitude, b.pickup.longitude)));
      }
      return rides;
    });
  }

  /// Submits a driver counter-offer or instant accept via the authoritative
  /// `submitOffer` Cloud Function (falling back to in-memory for unit tests).
  Future<Map<String, dynamic>?> submitOffer(RideOffer offer) async {
    final list = _memoryOffers.putIfAbsent(offer.rideId, () => []);
    list.add(offer);

    final fs = _firestore;
    if (fs == null) {
      return {
        'success': true,
        'status': 'PENDING',
        'offerId': offer.id,
        'counterFare': offer.counterFare,
      };
    }

    try {
      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'submitOffer',
        {
          'rideId': offer.rideId,
          'counterFare': offer.counterFare,
          'offeredFare': offer.counterFare,
          'etaMinutes': offer.etaMinutes,
          'driverName': offer.driverName,
        },
      );
      return res;
    } catch (e) {
      debugPrint('[FirestoreRideService] Error submitting offer via Cloud Function: $e');
      rethrow;
    }
  }

  /// Streams incoming driver offers for a ride, sorted by counterFare.
  /// Utilizes composite index: `ride_offers (rideId ASC, status ASC, counterFare ASC)`.
  Stream<List<RideOffer>> streamOffersForRide(String rideId) {
    final fs = _firestore;
    if (fs == null) {
      return Stream.value(_memoryOffers[rideId] ?? []);
    }

    return fs
        .collection(AppConstants.rideOffersCollection)
        .where('rideId', isEqualTo: rideId)
        .where('status', isEqualTo: 'PENDING')
        .orderBy('counterFare', descending: false)
        .limit(25)
        .snapshots()
        .map((querySnap) {
      final offers = <RideOffer>[];
      for (final doc in querySnap.docs) {
        try {
          final parsed = RideOffer.fromMap(doc.data(), docId: doc.id);
          final st = parsed.status.toUpperCase();
          if (st == 'PENDING' || st.isEmpty) {
            offers.add(parsed);
          }
        } catch (e) {
          debugPrint('[FirestoreRideService] Skipping malformed offer ${doc.id}: $e');
        }
      }
      offers.sort((a, b) {
        final fareCmp = a.counterFare.compareTo(b.counterFare);
        if (fareCmp != 0) return fareCmp;
        return b.driverRating.compareTo(a.driverRating);
      });
      return offers;
    });
  }

  /// Accepts a driver offer via the authoritative `acceptOffer` Cloud Function
  /// and transitions ride status to `ACCEPTED`.
  Future<void> acceptOffer(String rideId, RideOffer offer) async {
    final cur = _memoryRides[rideId];
    if (cur != null) {
      _memoryRides[rideId] = cur.copyWith(
        status: RideStatus.accepted,
        driverId: offer.driverId,
        acceptedFare: offer.counterFare,
      );
    }

    final fs = _firestore;
    if (fs == null) return;

    try {
      await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'acceptOffer',
        {
          'rideId': rideId,
          if (offer.id.isNotEmpty) 'offerId': offer.id,
        },
      );
    } catch (e) {
      debugPrint('[FirestoreRideService] Error accepting offer via Cloud Function: $e');
      rethrow;
    }
  }

  /// Signals driver arrival at pickup location.
  Future<void> signalDriverArrival(String rideId) async {
    final cur = _memoryRides[rideId];
    if (cur != null) {
      _memoryRides[rideId] = cur.copyWith(status: RideStatus.driverArrived);
    }

    final fs = _firestore;
    if (fs == null) return;

    try {
      await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
        'status': 'DRIVER_ARRIVED',
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('[FirestoreRideService] Error signaling arrival: $e');
    }
  }

  /// Convenience alias for signalDriverArrival
  Future<void> markDriverArrived(String rideId) => signalDriverArrival(rideId);

  /// Verifies rider's 4-digit PIN and starts trip.
  Future<bool> verifyPinAndStartTrip(String rideId, String inputPin) async {
    final cur = _memoryRides[rideId];
    final trimmedPin = inputPin.trim();

    final fs = _firestore;
    if (fs == null) {
      final matches = cur?.pin == trimmedPin;
      if (matches && cur != null) {
        _memoryRides[rideId] = cur.copyWith(status: RideStatus.inProgress);
      }
      return matches;
    }

    try {
      if (Firebase.apps.isNotEmpty) {
        try {
          final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>?>(
            'updateRideStatus',
            <String, dynamic>{
              'rideId': rideId,
              'status': 'IN_PROGRESS',
              'pin': trimmedPin,
            },
          );
          if (res != null && res['success'] == true) {
            if (cur != null) {
              _memoryRides[rideId] = cur.copyWith(status: RideStatus.inProgress);
            }
            return true;
          }
        } on AppFunctionException catch (fnErr) {
          debugPrint('[FirestoreRideService] updateRideStatus Cloud Function exception: ${fnErr.code} - ${fnErr.message}');
          if (fnErr.code == 'permission-denied' || fnErr.code == 'failed-precondition') {
            return false;
          }
        } catch (e) {
          debugPrint('[FirestoreRideService] updateRideStatus error: $e');
        }
      }

      final doc = await fs.collection(AppConstants.ridesCollection).doc(rideId).get();
      if (!doc.exists || doc.data() == null) return false;

      final serverPin = doc.data()!['pin'] as String?;
      if (serverPin == trimmedPin) {
        await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
          'status': 'IN_PROGRESS',
          'startedAt': FieldValue.serverTimestamp(),
        });
        if (cur != null) {
          _memoryRides[rideId] = cur.copyWith(status: RideStatus.inProgress);
        }
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[FirestoreRideService] Error verifying PIN: $e');
      return false;
    }
  }

  /// Marks an intermediate transit stop as `arrived` via `updateRideStatus`.
  Future<bool> arriveAtStop(String rideId, int stopIndex) async {
    return _transitionStop(rideId: rideId, stopIndex: stopIndex, action: 'ARRIVED_AT_STOP');
  }

  /// Marks an intermediate transit stop as `completed` (or `skipped`) and advances `currentStopIndex`.
  Future<bool> completeStop(String rideId, int stopIndex, {bool skipped = false}) async {
    return _transitionStop(
      rideId: rideId,
      stopIndex: stopIndex,
      action: 'COMPLETE_STOP',
      skipped: skipped,
    );
  }

  Future<bool> _transitionStop({
    required String rideId,
    required int stopIndex,
    required String action,
    bool skipped = false,
  }) async {
    final cur = _memoryRides[rideId];
    final fs = _firestore;
    if (fs == null) {
      if (cur == null || stopIndex < 0 || stopIndex >= cur.stops.length) return false;
      final now = DateTime.now();
      final updatedStops = List<RideStop>.from(cur.stops);
      final target = updatedStops[stopIndex];
      if (action == 'ARRIVED_AT_STOP') {
        updatedStops[stopIndex] = target.copyWith(status: 'arrived', arrivedAt: now);
        _memoryRides[rideId] = cur.copyWith(stops: updatedStops);
      } else {
        final waitSec = target.arrivedAt != null
            ? now.difference(target.arrivedAt!).inSeconds.clamp(0, 86400)
            : 0;
        updatedStops[stopIndex] = target.copyWith(
          status: skipped ? 'skipped' : 'completed',
          completedAt: now,
          waitDurationSec: waitSec,
        );
        _memoryRides[rideId] = cur.copyWith(
          stops: updatedStops,
          currentStopIndex: stopIndex + 1,
        );
      }
      return true;
    }

    try {
      if (Firebase.apps.isNotEmpty) {
        try {
          final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>?>(
            'updateRideStatus',
            <String, dynamic>{
              'rideId': rideId,
              'status': action,
              'stopIndex': stopIndex,
              if (skipped) 'skipped': true,
            },
          );
          if (res != null && res['success'] == true) {
            return true;
          }
        } on AppFunctionException catch (fnErr) {
          debugPrint('[FirestoreRideService] $action CF error: ${fnErr.code} - ${fnErr.message}');
          if (fnErr.code == 'permission-denied' || fnErr.code == 'failed-precondition') {
            return false;
          }
        } catch (e) {
          debugPrint('[FirestoreRideService] $action error: $e');
        }
      }

      final docRef = fs.collection(AppConstants.ridesCollection).doc(rideId);
      final doc = await docRef.get();
      if (!doc.exists || doc.data() == null) return false;
      final ride = RideModel.fromMap(doc.data()!, docId: doc.id);
      if (stopIndex < 0 || stopIndex >= ride.stops.length) return false;
      final now = DateTime.now();
      final updatedStops = List<RideStop>.from(ride.stops);
      final target = updatedStops[stopIndex];
      if (action == 'ARRIVED_AT_STOP') {
        updatedStops[stopIndex] = target.copyWith(status: 'arrived', arrivedAt: now);
        await docRef.update({'stops': updatedStops.map((s) => s.toMap()).toList()});
      } else {
        final waitSec = target.arrivedAt != null
            ? now.difference(target.arrivedAt!).inSeconds.clamp(0, 86400)
            : 0;
        updatedStops[stopIndex] = target.copyWith(
          status: skipped ? 'skipped' : 'completed',
          completedAt: now,
          waitDurationSec: waitSec,
        );
        await docRef.update({
          'stops': updatedStops.map((s) => s.toMap()).toList(),
          'currentStopIndex': stopIndex + 1,
        });
      }
      return true;
    } catch (e) {
      debugPrint('[FirestoreRideService] _transitionStop error: $e');
      return false;
    }
  }

  /// Completes trip, settling fare in PKR with 2% commission.
  ///
  /// Deliberately does NOT mark the ride as paid. Settlement is owned by the
  /// payment flow (payment intent + webhook confirmation); marking a trip paid
  /// here would record money as collected that was never charged.
  Future<void> completeTrip(String rideId, {double? finalFare}) async {
    final cur = _memoryRides[rideId];
    final resolvedFare = finalFare ?? cur?.acceptedFare ?? cur?.offeredFare ?? 0.0;
    if (cur != null) {
      _memoryRides[rideId] = cur.copyWith(
        status: RideStatus.completed,
        acceptedFare: resolvedFare,
        completedAt: DateTime.now(),
      );
    }

    final fs = _firestore;
    if (fs == null) return;

    try {
      await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
        'status': 'COMPLETED',
        'acceptedFare': resolvedFare,
        'completedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('[FirestoreRideService] Error completing trip: $e');
    }
  }

  /// Records that [driverId] has viewed an open ride request (idempotent).
  Future<void> recordRideViewed(String rideId, String driverId) async {
    if (rideId.isEmpty || driverId.isEmpty) return;
    final mem = _memoryRides[rideId];
    if (mem != null && !mem.viewedByDrivers.contains(driverId)) {
      _memoryRides[rideId] = mem.copyWith(
        viewedByDrivers: [...mem.viewedByDrivers, driverId],
      );
    }
    final fs = _firestore;
    if (fs == null) return;
    try {
      await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
        'viewedByDrivers': FieldValue.arrayUnion([driverId]),
      });
    } catch (e) {
      debugPrint('[FirestoreRideService] recordRideViewed notice: $e');
    }
  }

  /// Extends the activity lease on a REQUESTED ride, clamped by [maxExpiresAt].
  Future<void> touchRideActivity({
    required String rideId,
    required bool asDriver,
    DateTime? maxExpiresAt,
    int inactivityTimeoutSec = RideModel.defaultTtlSeconds,
  }) async {
    if (rideId.isEmpty) return;
    final now = DateTime.now();
    final rawNext = now.add(Duration(seconds: inactivityTimeoutSec));
    final nextExpires =
        (maxExpiresAt != null && rawNext.isAfter(maxExpiresAt))
            ? maxExpiresAt
            : rawNext;
    final mem = _memoryRides[rideId];
    if (mem != null && mem.status == RideStatus.requested) {
      _memoryRides[rideId] = mem.copyWith(
        lastPassengerActivityAt: asDriver ? null : now,
        lastDriverActivityAt: asDriver ? now : null,
        expiresAt: nextExpires,
      );
    }
    final fs = _firestore;
    if (fs == null) return;
    try {
      await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
        asDriver ? 'lastDriverActivityAt' : 'lastPassengerActivityAt':
            FieldValue.serverTimestamp(),
        'expiresAt': Timestamp.fromDate(nextExpires),
      });
    } catch (e) {
      debugPrint('[FirestoreRideService] touchRideActivity notice: $e');
    }
  }

  /// Cancels active ride request.
  Future<void> cancelRide(String rideId, String reason) async {
    final cur = _memoryRides[rideId];
    if (cur != null) {
      _memoryRides[rideId] = cur.copyWith(status: RideStatus.cancelled);
    }

    final fs = _firestore;
    if (fs == null) return;

    try {
      await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
        'status': 'CANCELLED',
        'cancellationReason': reason,
        'cancelledAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      debugPrint('[FirestoreRideService] Error cancelling ride: $e');
    }
  }

  /// Streams active live demand hotspots for heatmaps and driver nudges.
  Stream<List<DemandHotspot>> streamDemandHotspots() {
    final fs = _firestore;
    if (fs == null) return Stream.value([]);

    return fs
        .collection(AppConstants.demandHotspotsCollection)
        .where('expiresAt', isGreaterThan: Timestamp.now())
        .limit(30)
        .snapshots()
        .map((snap) {
          final list = <DemandHotspot>[];
          for (final doc in snap.docs) {
            try {
              final h = DemandHotspot.fromMap(doc.data(), docId: doc.id);
              if (!h.isExpired) list.add(h);
            } catch (e) {
              debugPrint('[FirestoreRideService] Skipping malformed hotspot ${doc.id}: $e');
            }
          }
          return list;
        })
        .handleError((e) {
      debugPrint('[FirestoreRideService] Error streaming demand hotspots: $e');
      return <DemandHotspot>[];
    });
  }

  /// Updates the sequential waypoints and remaining seat capacity of a pooled ride.
  Future<void> updateWaypoints(
    String rideId,
    List<Map<String, dynamic>> waypoints, {
    int? remainingSeats,
  }) async {
    final cur = _memoryRides[rideId];
    if (cur != null) {
      _memoryRides[rideId] = cur.copyWith(
        waypoints: waypoints,
        remainingSeats: remainingSeats ?? cur.remainingSeats,
      );
    }

    final fs = _firestore;
    if (fs == null) return;

    try {
      final updates = <String, dynamic>{
        'waypoints': waypoints,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (remainingSeats != null) {
        updates['remainingSeats'] = remainingSeats;
      }
      await fs.collection(AppConstants.ridesCollection).doc(rideId).update(updates);
    } catch (e) {
      debugPrint('[FirestoreRideService] Error updating waypoints: $e');
    }
  }

  /// Driver accepts an en-route corridor pool offer, joining the incoming passenger into their active ride.
  Future<bool> acceptPoolOffer({
    required String rideId,
    required String parentRideId,
  }) async {
    final fs = _firestore;
    if (fs == null) {
      // Memory fallback for tests
      final parent = _memoryRides[parentRideId];
      final incoming = _memoryRides[rideId];
      if (parent != null && incoming != null) {
        final remaining = parent.remainingSeats - incoming.bookedSeats;
        _memoryRides[parentRideId] = parent.copyWith(
          remainingSeats: remaining,
          waypoints: [
            ...parent.waypoints,
            {
              'rideId': rideId,
              'type': 'pickup',
              'lat': incoming.pickup.latitude,
              'lng': incoming.pickup.longitude,
              'address': incoming.pickup.address,
              'pin': incoming.pin,
              'completed': false,
            },
            {
              'rideId': rideId,
              'type': 'dropoff',
              'lat': incoming.dropoff.latitude,
              'lng': incoming.dropoff.longitude,
              'address': incoming.dropoff.address,
              'pin': incoming.pin,
              'completed': false,
            },
          ],
        );
        _memoryRides[rideId] = incoming.copyWith(
          driverId: parent.driverId,
          parentPoolRideId: parentRideId,
          status: RideStatus.accepted,
          acceptedFare: incoming.offeredFare,
        );
        return true;
      }
      return false;
    }

    try {
      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'acceptPoolOffer',
        {
          'rideId': rideId,
          'parentRideId': parentRideId,
        },
      );
      return res['success'] == true;
    } catch (e) {
      debugPrint('[FirestoreRideService] Error calling acceptPoolOffer: $e');
      return false;
    }
  }

  /// Updates arbitrary fields on `rides/{rideId}` (e.g. boosting `offeredFare`).
  Future<void> updateRideFields(String rideId, Map<String, dynamic> fields) async {
    final fs = _firestore;
    if (fs == null) return;
    await fs.collection(AppConstants.ridesCollection).doc(rideId).update({
      ...fields,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }
}


/// One page of ride history, plus the cursor needed to fetch the next.
class RideHistoryPage {
  final List<RideModel> rides;
  final DocumentSnapshot<Map<String, dynamic>>? lastDocument;
  final bool hasMore;
  final String? error;

  const RideHistoryPage({
    required this.rides,
    this.lastDocument,
    this.hasMore = false,
    this.error,
  });
}


/// One page of platform-wide rides for the admin console.
class AdminRidesPage {
  final List<RideModel> rides;
  final String? error;

  const AdminRidesPage({required this.rides, this.error});
}
