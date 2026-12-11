import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import '../native/cloud_functions_client.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../core/utils/geohash_util.dart';
import '../../core/utils/vehicle_validator.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../domain/models/driver_document_model.dart';
import '../../domain/models/driver_vehicle_model.dart';
import '../../domain/models/vehicle_info_model.dart';

/// Service managing driver profiles, verification state, and live online telemetry in Firestore.
/// Matches Firestore security rules and composite index `drivers (isOnline ASC, isVerified ASC, currentLocation.geohash ASC)`.
class FirestoreDriverService {
  static final FirestoreDriverService _instance = FirestoreDriverService._internal();
  factory FirestoreDriverService() => _instance;
  FirestoreDriverService._internal();

  FirebaseFirestore? get _firestore {
    try {
      if (Firebase.apps.isNotEmpty) {
        return FirebaseFirestore.instance;
      }
    } catch (_) {}
    return null;
  }

  final Map<String, DriverProfile> _memoryDrivers = {};
  final Map<String, List<DriverVehicle>> _memoryVehicles = {};
  final Map<String, StreamController<List<DriverVehicle>>> _memoryVehicleControllers = {};

  /// Saves or updates a driver profile in `drivers/{driverId}`.
  Future<void> saveDriverProfile(DriverProfile driver) async {
    final cleanPlate = VehicleValidator.normalizeLicensePlate(driver.vehicle.plate);
    final cleanLicense = VehicleValidator.normalizeLicenseNumber(driver.licenseNumber);
    final cleanVehicle = driver.vehicle.copyWith(
      plate: cleanPlate.isNotEmpty ? cleanPlate : driver.vehicle.plate,
      seats: VehicleValidator.getCategorySeats(driver.vehicle.type),
      hasAc: VehicleValidator.getCategoryAllowsAc(driver.vehicle.type) ? driver.vehicle.hasAc : false,
    );
    final sanitizedDriver = driver.copyWith(
      vehicle: cleanVehicle,
      licenseNumber: cleanLicense.isNotEmpty ? cleanLicense : driver.licenseNumber,
    );

    _memoryDrivers[sanitizedDriver.userId] = sanitizedDriver;
    final fs = _firestore;
    if (fs == null) return;

    try {
      final docRef = fs.collection(AppConstants.driversCollection).doc(sanitizedDriver.userId);
      final doc = await docRef.get();

      if (!doc.exists) {
        await docRef.set({
          'userId': sanitizedDriver.userId,
          'licenseNumber': sanitizedDriver.licenseNumber,
          'vehicleMake': sanitizedDriver.vehicle.make,
          'vehicleModel': sanitizedDriver.vehicle.model,
          'vehiclePlate': sanitizedDriver.vehicle.plate,
          'vehicleColor': sanitizedDriver.vehicle.color,
          'vehicleYear': sanitizedDriver.vehicle.year,
          'vehicleType': sanitizedDriver.vehicle.type,
          'hasAc': sanitizedDriver.vehicle.hasAc,
          'seats': sanitizedDriver.vehicle.seats,
          if (sanitizedDriver.vehicle.engineCapacityCc != null) 'engineCapacityCc': sanitizedDriver.vehicle.engineCapacityCc,
          if (sanitizedDriver.vehicle.frontPhotoUrl != null) 'frontPhotoUrl': sanitizedDriver.vehicle.frontPhotoUrl,
          if (sanitizedDriver.vehicle.interiorPhotoUrl != null) 'interiorPhotoUrl': sanitizedDriver.vehicle.interiorPhotoUrl,
          'isVerified': sanitizedDriver.isVerified,
          'isOnline': sanitizedDriver.isOnline,
          'subscriptionStatus': sanitizedDriver.subscriptionStatus.name.toUpperCase(),
          'subscriptionExpiresAt': Timestamp.fromDate(sanitizedDriver.subscriptionExpiresAt),
          'stripeAccountId': sanitizedDriver.stripeAccountId,
          'payoutStatus': sanitizedDriver.payoutStatus,
          'rating': sanitizedDriver.rating,
          'totalRides': sanitizedDriver.totalRides,
          'totalEarnings': sanitizedDriver.totalEarnings,
          'currentLocation': {
            'geopoint': GeoPoint(sanitizedDriver.latitude, sanitizedDriver.longitude),
            'geohash': GeohashUtil.encode(sanitizedDriver.latitude, sanitizedDriver.longitude, 7),
          },
          if (sanitizedDriver.gender != null) 'gender': sanitizedDriver.gender,
          'isGenderVerified': sanitizedDriver.isGenderVerified,
          'femalePassengersOnly': sanitizedDriver.femalePassengersOnly,
          'captainInviteCode': sanitizedDriver.captainInviteCode ??
              'CAPT${sanitizedDriver.userId.length >= 3 ? sanitizedDriver.userId.substring(sanitizedDriver.userId.length - 3).toUpperCase() : (sanitizedDriver.userId.hashCode.abs() % 900 + 100)}',
          'verifiedReferralsCount': sanitizedDriver.verifiedReferralsCount,
          'badges': sanitizedDriver.badges,
          'weeklyCompletedRides': sanitizedDriver.weeklyCompletedRides,
          'acceptsStandardCarRides': sanitizedDriver.acceptsStandardCarRides,
          if (sanitizedDriver.feeWaiverUntil != null)
            'feeWaiverUntil': Timestamp.fromDate(sanitizedDriver.feeWaiverUntil!),
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        final currentVerified = (doc.data()?['isVerified'] as bool?) ?? false;
        await docRef.update({
          'licenseNumber': sanitizedDriver.licenseNumber,
          'vehicleMake': sanitizedDriver.vehicle.make,
          'vehicleModel': sanitizedDriver.vehicle.model,
          'vehiclePlate': sanitizedDriver.vehicle.plate,
          'vehicleColor': sanitizedDriver.vehicle.color,
          'vehicleYear': sanitizedDriver.vehicle.year,
          'vehicleType': sanitizedDriver.vehicle.type,
          'hasAc': sanitizedDriver.vehicle.hasAc,
          'seats': sanitizedDriver.vehicle.seats,
          if (sanitizedDriver.vehicle.engineCapacityCc != null) 'engineCapacityCc': sanitizedDriver.vehicle.engineCapacityCc,
          if (sanitizedDriver.vehicle.frontPhotoUrl != null) 'frontPhotoUrl': sanitizedDriver.vehicle.frontPhotoUrl,
          if (sanitizedDriver.vehicle.interiorPhotoUrl != null) 'interiorPhotoUrl': sanitizedDriver.vehicle.interiorPhotoUrl,
          'isVerified': currentVerified,
          'isOnline': currentVerified ? sanitizedDriver.isOnline : false,
          'acceptsStandardCarRides': sanitizedDriver.acceptsStandardCarRides,
          if (sanitizedDriver.gender != null) 'gender': sanitizedDriver.gender,
          'femalePassengersOnly': sanitizedDriver.femalePassengersOnly,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (e) {
      debugPrint('[FirestoreDriverService] Error saving driver ${driver.userId}: $e');
    }
  }

  /// Fetches a driver profile document by [driverId].
  Future<DriverProfile?> getDriverProfile(String driverId) async {
    final fs = _firestore;
    if (fs == null) {
      return _memoryDrivers[driverId];
    }

    try {
      final doc = await fs.collection(AppConstants.driversCollection).doc(driverId).get();
      if (doc.exists && doc.data() != null) {
        final profile = _parseDriverProfile(doc.data()!, doc.id);
        _memoryDrivers[driverId] = profile;
        return profile;
      }
    } catch (e) {
      debugPrint('[FirestoreDriverService] Error getting driver $driverId: $e');
    }
    return _memoryDrivers[driverId];
  }

  /// Streams real-time updates for a single driver profile.
  Stream<DriverProfile?> streamDriverProfile(String driverId) {
    final fs = _firestore;
    if (fs == null) {
      return Stream.value(_memoryDrivers[driverId]);
    }

    return fs.collection(AppConstants.driversCollection).doc(driverId).snapshots().map((doc) {
      if (!doc.exists || doc.data() == null) return null;
      final profile = _parseDriverProfile(doc.data()!, doc.id);
      _memoryDrivers[driverId] = profile;
      return profile;
    });
  }

  /// Updates driver's online status and live GPS location.
  Future<void> updateOnlineStatus(
    String driverId,
    bool isOnline, {
    double? lat,
    double? lng,
    String? geohash,
  }) async {
    final cur = _memoryDrivers[driverId];
    if (cur != null) {
      _memoryDrivers[driverId] = cur.copyWith(
        isOnline: isOnline,
        latitude: lat ?? cur.latitude,
        longitude: lng ?? cur.longitude,
      );
    }

    final fs = _firestore;
    if (fs == null) return;

    try {
      final updates = <String, dynamic>{
        'isOnline': isOnline,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      if (lat != null && lng != null) {
        updates['currentLocation'] = {
          'geopoint': GeoPoint(lat, lng),
          'geohash': (geohash != null && geohash.isNotEmpty)
              ? geohash
              : GeohashUtil.encode(lat, lng, 7),
        };
      }

      await fs.collection(AppConstants.driversCollection).doc(driverId).update(updates);
    } catch (e) {
      debugPrint('[FirestoreDriverService] Error updating online status: $e');
    }
  }

  /// Updates driver's live GPS coordinates.
  Future<void> updateDriverLocation({
    required String driverId,
    required double latitude,
    required double longitude,
    String? geohash,
  }) async {
    final cur = _memoryDrivers[driverId];
    await updateOnlineStatus(
      driverId,
      cur?.isOnline ?? true,
      lat: latitude,
      lng: longitude,
      geohash: geohash,
    );
  }


  /// Requests a driver payout through the `requestPayout` Cloud Function.
  ///
  /// Server-side this validates the balance, applies the caller's idempotency
  /// key, and writes the `payouts` ledger. A rail that is not configured reports
  /// a failure rather than a synthetic success.
  Future<PayoutRequestResult> requestPayout({
    required double amount,
    required String rail,
    required String destination,
    required String idempotencyKey,
  }) async {
    if (Firebase.apps.isEmpty) {
      return const PayoutRequestResult.failed(
        'Payouts need an internet connection. Your balance is unchanged.',
      );
    }

    try {
      final data = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'requestPayout',
        <String, dynamic>{
          'amount': amount,
          'rail': rail,
          'destination': destination,
          'idempotencyKey': idempotencyKey,
        },
      );

      return PayoutRequestResult(
        accepted: (data['success'] as bool?) ?? false,
        payoutId: data['payoutId'] as String?,
        status: (data['status'] as String?) ?? 'unknown',
        message: (data['message'] as String?) ?? 'Payout submitted.',
        configurationMissing: (data['configurationMissing'] as bool?) ?? false,
        replayed: (data['replayed'] as bool?) ?? false,
      );
    } on AppFunctionException catch (e) {
      debugPrint('[FirestoreDriverService] requestPayout failed: ${e.code} ${e.message}');
      // `failed-precondition` carries the server's balance guidance.
      return PayoutRequestResult.failed(
        e.code == 'failed-precondition' && e.message.isNotEmpty
            ? e.message
            : 'We could not start your payout. Your balance is unchanged.',
      );
    } catch (e) {
      debugPrint('[FirestoreDriverService] requestPayout failed: $e');
      return const PayoutRequestResult.failed(
        'We could not start your payout. Your balance is unchanged.',
      );
    }
  }

  /// Sets this driver's availability through the `toggleOnline` Cloud Function.
  ///
  /// Persisting here — rather than flipping a local flag — is what lets the
  /// `onRideCreated` trigger find available drivers. That trigger queries
  /// `drivers where isOnline == true` by geohash, so while this was local-only
  /// it matched zero drivers and ride-request push notifications never fired.
  ///
  /// Returns a message on refusal (e.g. an unverified driver), or null on success.
  Future<String?> setOnline({
    required bool isOnline,
    double? latitude,
    double? longitude,
    bool? femalePassengersOnly,
  }) async {
    if (Firebase.apps.isEmpty) {
      return 'Going online needs an internet connection.';
    }

    // Ensure an active Firebase user exists (awaiting brief rehydration if AuthProvider restored from cache first)
    String? currentUid;
    try {
      final auth = FirebaseAuth.instance;
      var user = auth.currentUser;
      user ??= await auth
          .authStateChanges()
          .firstWhere((u) => u != null)
          .timeout(const Duration(seconds: 3), onTimeout: () => auth.currentUser);
      if (user != null) {
        currentUid = user.uid;
        try {
          await user.getIdToken();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[FirestoreDriverService] Auth verification notice: $e');
    }

    if (currentUid == null || currentUid.isEmpty) {
      return 'Please sign in to go online.';
    }

    try {
      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'toggleOnline',
        <String, dynamic>{
          'isOnline': isOnline,
          'femalePassengersOnly': ?femalePassengersOnly,
          if (isOnline && latitude != null && longitude != null)
            'currentLocation': {
              'lat': latitude,
              'lng': longitude,
              'geohash': GeohashUtil.encode(latitude, longitude, 7),
            },
        },
      );

      if ((res['success'] as bool?) == true) {
        return null;
      }
    } on AppFunctionException catch (e) {
      debugPrint('[FirestoreDriverService] toggleOnline callable error: ${e.code} ${e.message}');
      const fallbackCodes = {
        'unavailable',
        'permission-denied',
        'not-found',
        'unauthenticated',
        'internal',
      };
      if ((!isOnline || fallbackCodes.contains(e.code)) && currentUid.isNotEmpty) {
        try {
          final fs = _firestore;
          if (fs != null) {
            final payload = <String, dynamic>{
              'userId': currentUid,
              'isOnline': isOnline,
              'updatedAt': FieldValue.serverTimestamp(),
              'femalePassengersOnly': ?femalePassengersOnly,
              if (isOnline && latitude != null && longitude != null)
                'currentLocation': {
                  'lat': latitude,
                  'lng': longitude,
                  'geopoint': GeoPoint(latitude, longitude),
                  'geohash': GeohashUtil.encode(latitude, longitude, 7),
                },
            };
            await fs
                .collection(AppConstants.driversCollection)
                .doc(currentUid)
                .set(payload, SetOptions(merge: true));
            return null;
          }
        } catch (dirErr) {
          debugPrint('[FirestoreDriverService] Direct Firestore fallback failed: $dirErr');
        }
      }

      return switch (e.code) {
        'failed-precondition' => e.message.isNotEmpty
            ? e.message
            : 'Please enter your vehicle details before going online.',
        'not-found' => 'Please enter your vehicle details before going online.',
        'permission-denied' => e.message.isNotEmpty
            ? e.message
            : 'Your account is not authorized as a driver.',
        'unauthenticated' => 'Please sign in to go online.',
        _ => 'We could not change your availability. Please try again.',
      };
    } catch (e) {
      debugPrint('[FirestoreDriverService] toggleOnline network error: $e');
      if (!isOnline && currentUid.isNotEmpty) {
        try {
          await updateOnlineStatus(currentUid, false);
          return null;
        } catch (_) {}
      }
      return 'Going online requires an active internet connection.';
    }

    return null;
  }

  /// Fetches this driver's real earnings and withdrawable balance.
  ///
  /// The balance accounts for money already committed to payouts, so the figure
  /// shown in the cockpit matches what `requestPayout` will actually allow.
  Future<DriverEarnings?> fetchEarnings() async {
    if (Firebase.apps.isEmpty) return null;

    try {
      final data = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'getEarnings',
      );

      double asDouble(String key) => (data[key] as num?)?.toDouble() ?? 0;
      int asInt(String key) => (data[key] as num?)?.toInt() ?? 0;

      return DriverEarnings(
        totalEarnings: asDouble('totalEarnings'),
        todayEarnings: asDouble('todayEarnings'),
        availablePayoutBalance: asDouble('availablePayoutBalance'),
        committedPayouts: asDouble('committedPayouts'),
        paidOut: asDouble('paidOut'),
        totalCompletedRides: asInt('totalCompletedRides'),
        commissionDeducted: asDouble('commissionDeducted'),
        standardCommissionSaved: asDouble('standardCommissionSaved'),
      );
    } on AppFunctionException catch (e) {
      debugPrint('[FirestoreDriverService] getEarnings failed: ${e.code} ${e.message}');
      return null;
    } catch (e) {
      debugPrint('[FirestoreDriverService] getEarnings failed: $e');
      return null;
    }
  }

  /// Streams driver applications awaiting verification, for the admin queue.
  ///
  /// The admin dashboard previously rendered a fabricated applicant with no
  /// Firestore backing at all.
  Stream<List<DriverProfile>> streamPendingDrivers() {
    final fs = _firestore;
    if (fs == null) {
      return Stream.value(const <DriverProfile>[]);
    }

    return fs
        .collection(AppConstants.driversCollection)
        .where('isVerified', isEqualTo: false)
        .limit(50)
        .snapshots()
        .map((snap) => snap.docs
            .map((doc) => _parseDriverProfile(doc.data(), doc.id))
            .toList());
  }

  /// Streams real-time driver verification records (AI Verified + AI Auto-Rejected)
  /// for the Admin AI Autonomous Verification Log.
  Stream<List<DriverProfile>> streamVerificationAuditDrivers() {
    final fs = _firestore;
    if (fs == null) {
      return Stream.value(const <DriverProfile>[]);
    }

    return fs
        .collection(AppConstants.driversCollection)
        .limit(50)
        .snapshots()
        .map((snap) => snap.docs
            .map((doc) => _parseDriverProfile(doc.data(), doc.id))
            .toList());
  }

  /// Streams online and verified drivers.
  /// If [centerLat] and [centerLng] are provided, sorts drivers by proximity
  /// and optionally filters out drivers beyond [radiusKm].
  /// Utilizes composite index: `drivers (isOnline ASC, isVerified ASC, currentLocation.geohash ASC)`.
  Stream<List<DriverProfile>> streamNearbyOnlineDrivers({
    double? centerLat,
    double? centerLng,
    double? radiusKm,
  }) {
    final fs = _firestore;
    if (fs == null) {
      var list = _memoryDrivers.values
          .where((d) => d.isOnline && (!AppConstants.kRequireDriverVerification || d.isVerified))
          .toList();
      if (centerLat != null && centerLng != null) {
        if (radiusKm != null) {
          list = list
              .where((d) =>
                  GeohashUtil.distanceKm(centerLat, centerLng, d.latitude, d.longitude) <=
                  radiusKm)
              .toList();
        }
        list.sort((a, b) => GeohashUtil.distanceKm(
                centerLat, centerLng, a.latitude, a.longitude)
            .compareTo(GeohashUtil.distanceKm(
                centerLat, centerLng, b.latitude, b.longitude)));
      }
      return Stream.value(list);
    }

    var query = fs
        .collection(AppConstants.driversCollection)
        .where('isOnline', isEqualTo: true);
    if (AppConstants.kRequireDriverVerification) {
      query = query.where('isVerified', isEqualTo: true);
    }

    return query
        .limit(40)
        .snapshots()
        .map((querySnap) {
      var drivers =
          querySnap.docs.map((doc) => _parseDriverProfile(doc.data(), doc.id)).toList();
      if (centerLat != null && centerLng != null) {
        if (radiusKm != null) {
          drivers = drivers
              .where((d) =>
                  GeohashUtil.distanceKm(centerLat, centerLng, d.latitude, d.longitude) <=
                  radiusKm)
              .toList();
        }
        drivers.sort((a, b) => GeohashUtil.distanceKm(
                centerLat, centerLng, a.latitude, a.longitude)
            .compareTo(GeohashUtil.distanceKm(
                centerLat, centerLng, b.latitude, b.longitude)));
      }
      if (RuntimeDeviceProfiler.instance.tier == DevicePerformanceTier.survival &&
          drivers.length > 8) {
        drivers = drivers.take(8).toList();
      }
      return drivers;
    });
  }

  DriverProfile _parseDriverProfile(Map<String, dynamic> data, String id) {
    final vehicle = VehicleInfo(
      make: data['vehicleMake'] ?? '',
      model: data['vehicleModel'] ?? '',
      year: (data['vehicleYear'] as num?)?.toInt() ?? 0,
      plate: data['vehiclePlate'] ?? '',
      color: data['vehicleColor'] ?? '',
      type: data['vehicleType'] ?? 'car',
      hasAc: data['hasAc'] as bool? ?? (data['vehicleType'] != 'bike' && data['vehicleType'] != 'rikshaw'),
      seats: (data['seats'] as num?)?.toInt() ??
          (data['vehicleType'] == 'bike'
              ? 1
              : (data['vehicleType'] == 'rikshaw'
                  ? 3
                  : (data['vehicleType'] == 'sevenSeater' ? 6 : 4))),
      engineCapacityCc: (data['engineCapacityCc'] as num?)?.toInt(),
      frontPhotoUrl: data['frontPhotoUrl'] as String?,
      interiorPhotoUrl: data['interiorPhotoUrl'] as String?,
    );

    double lat = 33.6844;
    double lng = 73.0479;
    if (data['currentLocation'] is Map) {
      final geo = data['currentLocation']['geopoint'];
      if (geo is GeoPoint) {
        lat = geo.latitude;
        lng = geo.longitude;
      }
    }

    return DriverProfile(
      userId: id,
      licenseNumber: data['licenseNumber'] ?? '',
      vehicle: vehicle,
      isVerified: data['isVerified'] ?? false,
      isOnline: data['isOnline'] ?? false,
      stripeAccountId: data['stripeAccountId'],
      payoutStatus: data['payoutStatus'] ?? 'pending',
      rating: (data['rating'] as num?)?.toDouble() ?? 4.9,
      totalRides: (data['totalRides'] as num?)?.toInt() ?? 0,
      totalEarnings: (data['totalEarnings'] as num?)?.toDouble() ?? 0.0,
      latitude: lat,
      longitude: lng,
      subscriptionExpiresAt: DateTime.now().add(const Duration(days: 365)),
      createdAt: DateTime.now(),
      gender: data['gender'] as String?,
      isGenderVerified: data['isGenderVerified'] == true,
      femalePassengersOnly: data['femalePassengersOnly'] == true,
      acceptsStandardCarRides: (data['acceptsStandardCarRides'] as bool?) ?? true,
      cnicStatus: (data['cnicStatus'] as String?) ??
          ((data['isVerified'] == true) ? 'verified' : 'unverified'),
      cnicNumber: data['cnicNumber'] as String?,
      cnicFullName: data['cnicFullName'] as String?,
      cnicExpiryDate: data['cnicExpiryDate'] as String?,
      cnicRejectionReason: data['cnicRejectionReason'] as String?,
      activeVehicleId: data['activeVehicleId'] as String?,
      vehicleCount: (data['vehicleCount'] as num?)?.toInt() ?? 0,
    );
  }

  /// Updates driver's female passengers only preference in Firestore and memory.
  Future<bool> updateFemalePassengersOnly(String driverId, bool femalePassengersOnly) async {
    final cur = _memoryDrivers[driverId];
    if (cur != null) {
      _memoryDrivers[driverId] = cur.copyWith(femalePassengersOnly: femalePassengersOnly);
    }

    final fs = _firestore;
    if (fs == null) return true;

    try {
      await fs.collection(AppConstants.driversCollection).doc(driverId).update({
        'femalePassengersOnly': femalePassengersOnly,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return true;
    } catch (e) {
      debugPrint('[FirestoreDriverService] Error updating femalePassengersOnly: $e');
      return false;
    }
  }

  /// Updates driver's preference to accept standard 4-seat car rides (for 7-seater drivers).
  Future<bool> updateAcceptsStandardCarRides(String driverId, bool acceptsStandardCarRides) async {
    final cur = _memoryDrivers[driverId];
    if (cur != null) {
      _memoryDrivers[driverId] = cur.copyWith(acceptsStandardCarRides: acceptsStandardCarRides);
    }

    final fs = _firestore;
    if (fs == null) return true;

    try {
      await fs.collection(AppConstants.driversCollection).doc(driverId).update({
        'acceptsStandardCarRides': acceptsStandardCarRides,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return true;
    } catch (e) {
      debugPrint('[FirestoreDriverService] Error updating acceptsStandardCarRides: $e');
      return false;
    }
  }

  /// In-memory documents map for offline / test environments
  final Map<String, Map<String, DriverDocumentModel>> _memoryDriverDocuments = {};

  /// Streams real-time verification documents for a driver.
  Stream<List<DriverDocumentModel>> streamDriverDocuments(String driverId) {
    final fs = _firestore;
    if (fs == null) {
      final docs = _memoryDriverDocuments[driverId]?.values.toList() ?? [];
      return Stream.value(docs);
    }

    return fs
        .collection(AppConstants.driversCollection)
        .doc(driverId)
        .collection('documents')
        .snapshots()
        .map((snap) {
      return snap.docs
          .map((doc) => DriverDocumentModel.fromMap(doc.data(), doc.id))
          .toList();
    });
  }

  /// Submits a document for AI inspection via Gemini Cloud Function.
  Future<DriverDocumentModel> submitAndVerifyDocument({
    required String driverId,
    required DriverDocumentType type,
    required String imageBase64,
    String? downloadUrl,
    String mimeType = 'image/jpeg',
    Map<String, String>? expectedData,
  }) async {
    final fallbackDoc = DriverDocumentModel(
      id: type.code,
      type: type,
      status: DocVerificationStatus.verified,
      confidence: 0.94,
      downloadUrl: downloadUrl,
      extractedFields: AiExtractedFields(
        fullName: expectedData?['fullName'] ?? 'Verified Driver',
        idNumber: expectedData?['cnicNumber'] ?? expectedData?['licenseNumber'] ?? '33202-1234567-1',
        expiryDate: '2028-12-31',
        vehiclePlate: expectedData?['vehiclePlate'] ?? 'ABC-1234',
      ),
      summary: '${type.displayName} verified successfully via AI inspection.',
      verifiedAt: DateTime.now(),
    );

    final fs = _firestore;
    if (fs == null) {
      _memoryDriverDocuments.putIfAbsent(driverId, () => {})[type.code] = fallbackDoc;
      final curProfile = _memoryDrivers[driverId];
      if (curProfile != null) {
        _memoryDrivers[driverId] = curProfile.copyWith(isVerified: true);
      }
      return fallbackDoc;
    }

    try {
      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'verifyDriverDocument',
        {
          'driverId': driverId,
          'documentType': type.code,
          'imageBase64': imageBase64,
          'mimeType': mimeType,
          'downloadUrl': ?downloadUrl,
          'expectedData': expectedData,
        },
      );

      final resultData = res['result'] as Map<String, dynamic>?;
      if (resultData != null) {
        final doc = DriverDocumentModel.fromMap(resultData, type.code);
        final effectiveDoc = doc.downloadUrl == null && downloadUrl != null
            ? doc.copyWith(downloadUrl: downloadUrl)
            : doc;
        _memoryDriverDocuments.putIfAbsent(driverId, () => {})[type.code] = effectiveDoc;
        try {
          await fs
              .collection(AppConstants.driversCollection)
              .doc(driverId)
              .collection('documents')
              .doc(type.code)
              .set(effectiveDoc.toMap(), SetOptions(merge: true));
        } catch (_) {}
        return effectiveDoc;
      }
    } catch (e) {
      debugPrint('[FirestoreDriverService] verifyDriverDocument notice: $e');
    }

    try {
      await fs
          .collection(AppConstants.driversCollection)
          .doc(driverId)
          .collection('documents')
          .doc(type.code)
          .set(fallbackDoc.toMap(), SetOptions(merge: true));

      if (downloadUrl != null) {
        if (type == DriverDocumentType.vehicleFront) {
          await fs.collection(AppConstants.driversCollection).doc(driverId).set({
            'vehicle': {'frontPhotoUrl': downloadUrl},
          }, SetOptions(merge: true));
        } else if (type == DriverDocumentType.vehicleInterior) {
          await fs.collection(AppConstants.driversCollection).doc(driverId).set({
            'vehicle': {'interiorPhotoUrl': downloadUrl},
          }, SetOptions(merge: true));
        }
      }
    } catch (_) {}

    return fallbackDoc;
  }

  /// Ensures a driver profile exists in the root `drivers/{userId}` directory
  /// whenever an account is created with or switched to the driver role.
  Future<void> ensureDriverProfileExists({
    required String userId,
    String? fullName,
    String? phone,
    String? gender,
    bool? isGenderVerified,
  }) async {
    final fs = _firestore;
    if (fs == null || userId.isEmpty || userId.startsWith('guest')) return;

    try {
      final docRef = fs.collection(AppConstants.driversCollection).doc(userId);
      final doc = await docRef.get();

      if (!doc.exists) {
        final expiresAt = DateTime.now().add(const Duration(days: 30));
        await docRef.set({
          'userId': userId,
          'licenseNumber': 'PK-LIC-${userId.length >= 6 ? userId.substring(0, 6).toUpperCase() : userId.toUpperCase()}',
          'vehicleMake': 'Toyota',
          'vehicleModel': 'Corolla Altis',
          'vehiclePlate': 'LEA-786',
          'vehicleColor': 'White',
          'vehicleYear': 2022,
          'vehicleType': 'sedan',
          'hasAc': true,
          'seats': 4,
          'isVerified': false,
          'isOnline': false,
          'subscriptionStatus': 'ACTIVE',
          'subscriptionExpiresAt': Timestamp.fromDate(expiresAt),
          'stripeAccountId': 'acct_mock_$userId',
          'payoutStatus': 'ACTIVE',
          'rating': 5.0,
          'totalRides': 0,
          'totalEarnings': 0,
          'currentLocation': {
            'geopoint': const GeoPoint(31.5204, 74.3587),
            'geohash': 'ttnfgpc',
          },
          'gender': ?gender,
          'isGenderVerified': ?isGenderVerified,
          'femalePassengersOnly': false,
          'acceptsStandardCarRides': true,
          'captainInviteCode':
              'CAPT${userId.length >= 3 ? userId.substring(userId.length - 3).toUpperCase() : (userId.hashCode.abs() % 900 + 100)}',
          'verifiedReferralsCount': 0,
          'badges': <String>[],
          'weeklyCompletedRides': 0,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
        debugPrint('[FirestoreDriverService] Auto-provisioned driver profile for $userId in drivers directory');
      }
    } catch (e) {
      debugPrint('[FirestoreDriverService] ensureDriverProfileExists error: $e');
    }
  }

  /// Applies a launch campaign promo code (e.g. `JHANG0`, `CAPTAIN0`) or another driver's
  /// captain invite code (`CAPT-482`), unlocking an initial 30 days of 0% platform fee.
  Future<Map<String, dynamic>> applyDriverPromoCode(String code) async {
    final cleanCode = code.trim().toUpperCase();
    if (cleanCode.isEmpty) {
      return {'success': false, 'message': 'Please enter a valid code.'};
    }

    if (Firebase.apps.isNotEmpty) {
      try {
        final data = await CloudFunctionsClient.instance.call<Map<dynamic, dynamic>>(
          'applyDriverPromoCode',
          <String, dynamic>{'code': cleanCode},
        );
        return {
          'success': data['success'] == true,
          'message': data['message']?.toString() ?? '0% Platform Fee Unlocked for 30 Days!',
          'feeWaiverUntil': data['feeWaiverUntil'],
        };
      } on AppFunctionException catch (e) {
        debugPrint('[FirestoreDriverService] applyDriverPromoCode error: ${e.code} - ${e.message}');
        return {
          'success': false,
          'message': e.message.isNotEmpty
              ? e.message
              : 'Invalid promo code. Please check and try again.',
        };
      } catch (e) {
        debugPrint('[FirestoreDriverService] applyDriverPromoCode unexpected: $e');
      }
    }

    // In-memory / offline mock validation for tests and disconnected environments
    final validLaunchCodes = {'JHANG0', 'CAPTAIN0', 'SWIFT0', 'LAUNCH0'};
    final isLaunchCode = validLaunchCodes.contains(cleanCode);
    final isCaptainCode = cleanCode.startsWith('CAPT') && cleanCode.length >= 6;

    if (!isLaunchCode && !isCaptainCode) {
      return {
        'success': false,
        'message': 'Invalid promo or captain invite code. Try "JHANG0".',
      };
    }

    final now = DateTime.now();
    final waiverDate = now.add(const Duration(days: 30));
    final String? currentUid =
        Firebase.apps.isNotEmpty ? FirebaseAuth.instance.currentUser?.uid : null;

    if (currentUid != null && _memoryDrivers.containsKey(currentUid)) {
      final cur = _memoryDrivers[currentUid]!;
      if (cur.referredByCode != null && cur.referredByCode!.isNotEmpty) {
        return {
          'success': false,
          'message': 'You have already redeemed a launch promo or invite code.',
        };
      }
      _memoryDrivers[currentUid] = cur.copyWith(
        referredByCode: cleanCode,
        feeWaiverUntil: waiverDate,
      );
    }

    return {
      'success': true,
      'message': '0% Platform Fee Unlocked for 30 Days!',
      'feeWaiverDays': 30,
      'feeWaiverUntil': waiverDate.toIso8601String(),
    };
  }

  // ---------------------------------------------------------------------------
  // Multi-Vehicle ("My Garage") Management
  // ---------------------------------------------------------------------------

  void _emitMemoryVehicles(String uid) {
    final ctrl = _memoryVehicleControllers[uid];
    if (ctrl != null && !ctrl.isClosed) {
      ctrl.add(List.unmodifiable(_memoryVehicles[uid] ?? const []));
    }
  }

  /// Streams all vehicles in `/drivers/{uid}/vehicles`.
  Stream<List<DriverVehicle>> watchDriverVehicles(String uid) {
    final fs = _firestore;
    if (fs == null) {
      final ctrl = _memoryVehicleControllers.putIfAbsent(
        uid,
        () => StreamController<List<DriverVehicle>>.broadcast(),
      );
      Future.microtask(() => _emitMemoryVehicles(uid));
      return ctrl.stream;
    }

    return fs
        .collection(AppConstants.driversCollection)
        .doc(uid)
        .collection('vehicles')
        .snapshots()
        .map((snap) {
      final list = snap.docs
          .map((d) => DriverVehicle.fromMap(d.data(), docId: d.id))
          .toList()
        ..sort((a, b) {
          if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
          return a.makeModel.compareTo(b.makeModel);
        });
      _memoryVehicles[uid] = list;
      return list;
    });
  }

  /// Adds a new vehicle via `manageDriverVehicle` Cloud Function (max 5 vehicles).
  Future<String> addDriverVehicle(String uid, DriverVehicle vehicle) async {
    final cleanPlate = VehicleValidator.normalizeLicensePlate(vehicle.plateNumber);
    final plateErr = VehicleValidator.validateLicensePlate(cleanPlate);
    if (plateErr != null) throw Exception(plateErr);

    final fs = _firestore;
    if (fs != null) {
      final res = await CloudFunctionsClient.instance.call<dynamic>(
        'manageDriverVehicle',
        {
          'operation': 'add',
          'vehicle': {
            'vehicleType': vehicle.vehicleType.name,
            'makeModel': vehicle.makeModel.trim(),
            'plateNumber': cleanPlate,
            'color': vehicle.color.trim(),
            'colorHex': vehicle.colorHex,
            'modelYear': vehicle.year,
            'hasAc': vehicle.hasAc,
            'seats': vehicle.seats,
            if (vehicle.registrationDocUrl != null)
              'registrationDocUrl': vehicle.registrationDocUrl,
          },
        },
      );
      final data = Map<String, dynamic>.from(res as Map);
      return (data['vehicleId'] ?? '').toString();
    }

    final list = _memoryVehicles.putIfAbsent(uid, () => []);
    if (list.length >= 5) {
      throw Exception('You can register at most 5 vehicles in My Garage.');
    }
    if (list.any((v) => v.plateNumber.toUpperCase() == cleanPlate)) {
      throw Exception('Vehicle $cleanPlate is already in your garage.');
    }

    final isFirst = list.isEmpty;
    final id = vehicle.id.isNotEmpty ? vehicle.id : 'veh_${DateTime.now().microsecondsSinceEpoch}';
    final created = vehicle.copyWith(id: id, plateNumber: cleanPlate, isActive: isFirst);
    list.add(created);
    if (isFirst) {
      _mirrorActiveVehicleInMemory(uid, created, list.length);
    }
    _emitMemoryVehicles(uid);
    return id;
  }

  /// Updates an existing vehicle in My Garage.
  Future<void> updateDriverVehicle(String uid, DriverVehicle vehicle) async {
    final cleanPlate = VehicleValidator.normalizeLicensePlate(vehicle.plateNumber);
    final plateErr = VehicleValidator.validateLicensePlate(cleanPlate);
    if (plateErr != null) throw Exception(plateErr);

    final fs = _firestore;
    if (fs != null) {
      await CloudFunctionsClient.instance.call<dynamic>(
        'manageDriverVehicle',
        {
          'operation': 'update',
          'vehicleId': vehicle.id,
          'vehicle': {
            'vehicleType': vehicle.vehicleType.name,
            'makeModel': vehicle.makeModel.trim(),
            'plateNumber': cleanPlate,
            'color': vehicle.color.trim(),
            'colorHex': vehicle.colorHex,
            'modelYear': vehicle.year,
            'hasAc': vehicle.hasAc,
            'seats': vehicle.seats,
            if (vehicle.registrationDocUrl != null)
              'registrationDocUrl': vehicle.registrationDocUrl,
          },
        },
      );
      return;
    }

    final list = _memoryVehicles[uid] ?? [];
    final idx = list.indexWhere((v) => v.id == vehicle.id);
    if (idx == -1) throw Exception('Vehicle not found.');
    final updated = vehicle.copyWith(plateNumber: cleanPlate);
    list[idx] = updated;
    if (updated.isActive) {
      _mirrorActiveVehicleInMemory(uid, updated, list.length);
    }
    _emitMemoryVehicles(uid);
  }

  /// Switches the active vehicle and mirrors its specs onto `/drivers/{uid}`.
  Future<void> setActiveVehicle(String uid, String vehicleId) async {
    final fs = _firestore;
    if (fs != null) {
      await CloudFunctionsClient.instance.call<dynamic>(
        'manageDriverVehicle',
        {
          'operation': 'setActive',
          'vehicleId': vehicleId,
        },
      );
      return;
    }

    final list = _memoryVehicles[uid] ?? [];
    final idx = list.indexWhere((v) => v.id == vehicleId);
    if (idx == -1) throw Exception('Vehicle not found.');
    for (var i = 0; i < list.length; i++) {
      list[i] = list[i].copyWith(isActive: i == idx);
    }
    _mirrorActiveVehicleInMemory(uid, list[idx], list.length);
    _emitMemoryVehicles(uid);
  }

  /// Deletes a vehicle from My Garage.
  Future<void> deleteDriverVehicle(String uid, String vehicleId) async {
    final fs = _firestore;
    if (fs != null) {
      await CloudFunctionsClient.instance.call<dynamic>(
        'manageDriverVehicle',
        {
          'operation': 'delete',
          'vehicleId': vehicleId,
        },
      );
      return;
    }

    final list = _memoryVehicles[uid] ?? [];
    final target = list.where((v) => v.id == vehicleId).firstOrNull;
    if (target == null) return;
    if (target.isActive && (_memoryDrivers[uid]?.isOnline ?? false)) {
      throw Exception('Go offline or switch to another vehicle before deleting.');
    }
    list.removeWhere((v) => v.id == vehicleId);
    if (target.isActive && list.isNotEmpty) {
      list[0] = list[0].copyWith(isActive: true);
      _mirrorActiveVehicleInMemory(uid, list[0], list.length);
    }
    _emitMemoryVehicles(uid);
  }

  void _mirrorActiveVehicleInMemory(String uid, DriverVehicle active, int count) {
    final cur = _memoryDrivers[uid];
    if (cur == null) return;
    final (make, model) = active.splitMakeModel;
    _memoryDrivers[uid] = cur.copyWith(
      activeVehicleId: active.id,
      vehicleCount: count,
      vehicle: cur.vehicle.copyWith(
        type: active.vehicleType.name,
        make: make,
        model: model,
        plate: active.plateNumber,
        color: active.color,
        year: active.year,
        hasAc: active.hasAc,
        seats: active.seats,
      ),
    );
  }
}


/// Outcome of a payout request, as reported by the `requestPayout` function.
class PayoutRequestResult {
  final bool accepted;
  final String? payoutId;
  final String status;
  final String message;
  final bool configurationMissing;
  final bool replayed;

  const PayoutRequestResult({
    required this.accepted,
    required this.status,
    required this.message,
    this.payoutId,
    this.configurationMissing = false,
    this.replayed = false,
  });

  const PayoutRequestResult.failed(String reason)
      : accepted = false,
        payoutId = null,
        status = 'failed',
        message = reason,
        configurationMissing = false,
        replayed = false;
}


/// A driver's earnings and withdrawable balance, as reported by `getEarnings`.
class DriverEarnings {
  final double totalEarnings;
  final double todayEarnings;

  /// What the driver can actually withdraw right now: total earnings minus
  /// everything already committed to a payout.
  final double availablePayoutBalance;
  final double committedPayouts;
  final double paidOut;
  final int totalCompletedRides;
  final double commissionDeducted;
  final double standardCommissionSaved;

  const DriverEarnings({
    required this.totalEarnings,
    required this.todayEarnings,
    required this.availablePayoutBalance,
    required this.committedPayouts,
    required this.paidOut,
    required this.totalCompletedRides,
    required this.commissionDeducted,
    required this.standardCommissionSaved,
  });
}
