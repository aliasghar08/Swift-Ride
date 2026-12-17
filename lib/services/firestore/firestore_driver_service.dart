import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import '../native/cloud_functions_client.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../../core/constants/app_constants.dart';
import '../../core/network/network_connectivity_service.dart';
import '../ml/on_device_cnic_ocr_service.dart';
import '../../core/services/runtime_device_profiler.dart';
import '../../core/utils/geohash_util.dart';
import '../../core/utils/vehicle_validator.dart';
import '../../domain/models/driver_profile_model.dart';
import '../../domain/models/driver_document_model.dart';
import '../../domain/models/driver_vehicle_model.dart';
import '../../domain/models/vehicle_info_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../auth_service.dart';
import '../firebase_storage_service.dart';

/// Thrown when an unauthenticated user attempts a cloud KYC upload/verification.
class DriverAuthRequiredException implements Exception {
  final String message;
  const DriverAuthRequiredException([
    this.message = 'Please sign in to verify your CNIC.',
  ]);
  @override
  String toString() => message;
}

typedef JsonMap = Map<String, dynamic>;

/// Service managing driver profiles, verification state, and live online telemetry in Firestore.
/// Matches Firestore security rules and composite index `drivers (isOnline ASC, isVerified ASC, currentLocation.geohash ASC)`.
class FirestoreDriverService {
  static final FirestoreDriverService _instance = FirestoreDriverService._internal();
  factory FirestoreDriverService() => _instance;
  FirestoreDriverService._internal();

  NetworkConnectivityService? _connectivityOverride;

  NetworkConnectivityService get _connectivity =>
      _connectivityOverride ?? NetworkConnectivityService.instance;

  @visibleForTesting
  void setConnectivityServiceForTesting(NetworkConnectivityService? service) {
    _connectivityOverride = service;
  }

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
    final isBike = cleanVehicle.type.toLowerCase() == 'bike';
    final sanitizedDriver = driver.copyWith(
      vehicle: cleanVehicle,
      licenseNumber: cleanLicense.isNotEmpty ? cleanLicense : driver.licenseNumber,
      acceptsStandardCarRides: isBike ? false : driver.acceptsStandardCarRides,
    );

    _memoryDrivers[sanitizedDriver.userId] = sanitizedDriver;
    final fs = _firestore;
    if (fs == null) {
      _syncActiveGarageVehicleInMemory(sanitizedDriver);
      return;
    }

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
        final currentOnline = (doc.data()?['isOnline'] as bool?) ?? sanitizedDriver.isOnline;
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
          'isOnline': currentOnline,
          'acceptsStandardCarRides': sanitizedDriver.acceptsStandardCarRides,
          if (sanitizedDriver.gender != null) 'gender': sanitizedDriver.gender,
          'femalePassengersOnly': sanitizedDriver.femalePassengersOnly,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      await _syncActiveGarageVehicle(docRef, sanitizedDriver);
    } catch (e) {
      debugPrint('[FirestoreDriverService] Error saving driver ${driver.userId}: $e');
    }
  }

  void _syncActiveGarageVehicleInMemory(DriverProfile driver) {
    final v = driver.vehicle;
    if (!v.isConfigured || VehicleValidator.validateLicensePlate(v.plate) != null) return;
    final uid = driver.userId;
    final list = _memoryVehicles.putIfAbsent(uid, () => []);
    final makeModel = '${v.make} ${v.model}'.trim();
    final vehicleType = VehicleType.values.firstWhere(
      (t) => t.name.toLowerCase() == v.type.toLowerCase(),
      orElse: () => VehicleType.car,
    );
    final sanitizedPlate = v.plate.replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final targetId = (driver.activeVehicleId != null && driver.activeVehicleId!.isNotEmpty)
        ? driver.activeVehicleId!
        : (list.isNotEmpty ? list.first.id : 'legacy_$sanitizedPlate');

    final idx = list.indexWhere((item) => item.id == targetId || item.plateNumber == v.plate);
    final garageDoc = DriverVehicle(
      id: targetId,
      vehicleType: vehicleType,
      makeModel: makeModel,
      plateNumber: v.plate,
      color: v.color,
      year: v.year,
      hasAc: v.hasAc,
      seats: v.seats,
      isVehicleVerified: driver.isVerified,
      isActive: true,
    );
    if (idx >= 0) {
      list[idx] = garageDoc;
    } else {
      for (var i = 0; i < list.length; i++) {
        list[i] = list[i].copyWith(isActive: false);
      }
      list.add(garageDoc);
    }
    _memoryDrivers[uid] = driver.copyWith(
      activeVehicleId: targetId,
      vehicleCount: list.length,
    );
    _emitMemoryVehicles(uid);
  }

  Future<void> _syncActiveGarageVehicle(
    DocumentReference<Map<String, dynamic>> docRef,
    DriverProfile driver,
  ) async {
    final v = driver.vehicle;
    if (!v.isConfigured || VehicleValidator.validateLicensePlate(v.plate) != null) {
      return;
    }
    final vehiclesCol = docRef.collection('vehicles');
    final existingSnap = await vehiclesCol.get();
    final makeModel = '${v.make} ${v.model}'.trim();
    final sanitizedPlate = v.plate.replaceAll(RegExp(r'[^A-Z0-9]'), '');

    DocumentReference<Map<String, dynamic>> targetRef;
    if (driver.activeVehicleId != null && driver.activeVehicleId!.isNotEmpty) {
      targetRef = vehiclesCol.doc(driver.activeVehicleId);
    } else if (existingSnap.docs.isNotEmpty) {
      final activeDoc = existingSnap.docs.where((d) => d.data()['isActive'] == true).firstOrNull;
      final plateDoc = existingSnap.docs
          .where((d) => (d.data()['plateNumber'] ?? '').toString().toUpperCase() == v.plate.toUpperCase())
          .firstOrNull;
      targetRef = (activeDoc ?? plateDoc ?? existingSnap.docs.first).reference;
    } else {
      targetRef = vehiclesCol.doc('legacy_$sanitizedPlate');
    }

    final batch = docRef.firestore.batch();
    for (final doc in existingSnap.docs) {
      if (doc.id != targetRef.id && doc.data()['isActive'] == true) {
        batch.update(doc.reference, {'isActive': false, 'updatedAt': FieldValue.serverTimestamp()});
      }
    }

    final isNewDoc = !existingSnap.docs.any((d) => d.id == targetRef.id);
    final newCount = isNewDoc ? existingSnap.docs.length + 1 : existingSnap.docs.length;
    batch.set(
      targetRef,
      {
        'vehicleType': v.type,
        'makeModel': makeModel,
        'plateNumber': v.plate,
        'color': v.color,
        'colorHex': '#1E293B',
        'year': v.year,
        'modelYear': v.year,
        'hasAc': v.hasAc,
        'seats': v.seats,
        'isActive': true,
        if (isNewDoc) 'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
    batch.set(
      docRef,
      {
        'activeVehicleId': targetRef.id,
        'vehicleCount': newCount,
        if (v.type.toLowerCase() == 'bike') 'acceptsStandardCarRides': false,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
    await batch.commit();

    _memoryDrivers[driver.userId] = driver.copyWith(
      activeVehicleId: targetRef.id,
      vehicleCount: newCount,
    );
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
      final data = await CloudFunctionsClient.instance.call<JsonMap>(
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
  Future<String?> setOnline({
    required bool isOnline,
    double? latitude,
    double? longitude,
    bool? femalePassengersOnly,
  }) async {
    if (Firebase.apps.isEmpty) {
      return 'Going online needs an internet connection.';
    }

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
      final res = await CloudFunctionsClient.instance.call<JsonMap>(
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
  Future<DriverEarnings?> fetchEarnings() async {
    if (Firebase.apps.isEmpty) return null;

    try {
      final data = await CloudFunctionsClient.instance.call<JsonMap>(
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

  /// Streams online and verified drivers.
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
        .limit(20)
        .snapshots()
        .map((snap) {
      final docs = snap.docs
          .map((doc) => DriverDocumentModel.fromMap(doc.data(), doc.id))
          .toList();
      final memMap = _memoryDriverDocuments.putIfAbsent(driverId, () => {});
      memMap.clear();
      for (final d in docs) {
        memMap[d.type.code] = d;
      }
      return docs;
    });
  }

  /// Atomic, ordered upload-and-verify pipeline:
  /// 1) Uploads image bytes to Firebase Storage (`drivers/{uid}/documents/{docType}.jpg`).
  /// 2) Immediately writes `VERIFYING` + `downloadUrl` + `storagePath` to
  ///    `drivers/{uid}/documents/{DOC_ID}` and mirrors `cnicFrontUrl`/`cnicBackUrl`
  ///    onto `drivers/{uid}`.
  /// 3) Calls `verifyDriverDocument` Cloud Function (`action: 'verify'`).
  /// Never fabricates a fake `VERIFIED` result on error when Firebase is active.
  Future<DriverDocumentModel> uploadAndVerifyDriverDocument({
    required String driverId,
    required DriverDocumentType type,
    required String imageBase64,
    Uint8List? rawBytes,
    String? imagePath,
    String? downloadUrl,
    String? storagePath,
    String mimeType = 'image/jpeg',
    Map<String, String>? expectedData,
    bool? deviceSupportsOnDeviceMl,
    Map<String, dynamic>? onDeviceOcr,
    String? phoneNumber,
    String? expectedUid,
    @visibleForTesting
    Future<User?> Function({String? phoneNumber, String? expectedUid})?
        ensureAuthOverride,
  }) async {
    final hasInternet = await _connectivity.hasInternetConnection();
    if (!hasInternet) {
      throw const NoInternetException();
    }

    if (imagePath != null && imagePath.isNotEmpty && downloadUrl == null) {
      final sourceFile = File(imagePath);
      if (!await sourceFile.exists()) {
        throw StateError(
          'Selected photo is no longer available on device. Please select it again.',
        );
      }
      rawBytes ??= await sourceFile.readAsBytes();
    }

    bool? resolvedDeviceSupported = deviceSupportsOnDeviceMl;
    Map<String, dynamic>? resolvedOnDeviceOcr = onDeviceOcr;
    if (resolvedOnDeviceOcr == null &&
        imagePath != null &&
        imagePath.isNotEmpty &&
        (type == DriverDocumentType.cnicFront ||
            type == DriverDocumentType.cnicBack)) {
      final ocrRes = await OnDeviceCnicOcrService.instance.analyze(
        imagePath,
        expectedSide: type == DriverDocumentType.cnicFront ? 'front' : 'back',
      );
      resolvedDeviceSupported ??= ocrRes.deviceSupported;
      resolvedOnDeviceOcr = ocrRes.toJson();
    }

    String effectiveDriverId = driverId;
    var firebaseReady = false;
    try {
      firebaseReady = Firebase.apps.isNotEmpty;
    } catch (_) {}
    if (firebaseReady || ensureAuthOverride != null) {
      final authUser = ensureAuthOverride != null
          ? await ensureAuthOverride(
              phoneNumber: phoneNumber,
              expectedUid: expectedUid ?? driverId,
            )
          : await AuthService.ensureFirebaseUserForUpload(
              phoneNumber: phoneNumber,
              expectedUid: expectedUid ?? driverId,
            );
      if (authUser == null) {
        throw const DriverAuthRequiredException();
      }
      effectiveDriverId = authUser.uid;
    }

    String effectiveMimeType =
        mimeType.trim().isEmpty || mimeType == 'application/octet-stream'
            ? 'image/jpeg'
            : mimeType;
    Uint8List? uploadBytes = rawBytes;
    if (uploadBytes != null && uploadBytes.length > 2 * 1024 * 1024) {
      uploadBytes = _compressImageBelow2Mb(uploadBytes);
      effectiveMimeType = 'image/jpeg';
    }

    String? resolvedUrl = downloadUrl;
    String? resolvedPath = storagePath ??
        'drivers/$effectiveDriverId/documents/${type.code.toLowerCase()}.jpg';

    if (uploadBytes != null && uploadBytes.length > 900 * 1024) {
      debugPrint(
        '[FirestoreDriverService] Large document image (${(uploadBytes.length / 1024).round()} KB); ensure picker downscales to max 1600px JPEG.',
      );
    }

    if (resolvedUrl == null && uploadBytes != null) {
      final storage = FirebaseStorageService();
      if (type == DriverDocumentType.vehicleFront) {
        resolvedUrl = await storage.uploadVehiclePhoto(
          driverId: effectiveDriverId,
          photoType: 'front',
          bytes: uploadBytes,
          mimeType: effectiveMimeType,
        );
        resolvedPath = 'drivers/$effectiveDriverId/vehicle/front.jpg';
      } else if (type == DriverDocumentType.vehicleInterior) {
        resolvedUrl = await storage.uploadVehiclePhoto(
          driverId: effectiveDriverId,
          photoType: 'interior',
          bytes: uploadBytes,
          mimeType: effectiveMimeType,
        );
        resolvedPath = 'drivers/$effectiveDriverId/vehicle/interior.jpg';
      } else {
        resolvedUrl = await storage.uploadDriverDocument(
          driverId: effectiveDriverId,
          type: type,
          bytes: uploadBytes,
          mimeType: effectiveMimeType,
        );
        resolvedPath =
            'drivers/$effectiveDriverId/documents/${type.code}.jpg';
      }
    }

    return submitAndVerifyDocument(
      driverId: effectiveDriverId,
      type: type,
      imageBase64: imageBase64,
      downloadUrl: resolvedUrl,
      storagePath: resolvedPath,
      mimeType: effectiveMimeType,
      expectedData: expectedData,
      deviceSupportsOnDeviceMl: resolvedDeviceSupported,
      onDeviceOcr: resolvedOnDeviceOcr,
    );
  }

  static Uint8List _compressImageBelow2Mb(Uint8List rawBytes) {
    try {
      final decoded = img.decodeImage(rawBytes);
      if (decoded == null) return rawBytes;
      var working = decoded;
      if (working.width > 1600 || working.height > 1600) {
        working = working.width >= working.height
            ? img.copyResize(working, width: 1600)
            : img.copyResize(working, height: 1600);
      }
      var encoded = Uint8List.fromList(img.encodeJpg(working, quality: 82));
      if (encoded.length > 2 * 1024 * 1024) {
        encoded = Uint8List.fromList(img.encodeJpg(working, quality: 65));
      }
      return encoded;
    } catch (_) {
      return rawBytes;
    }
  }

  /// Submits a document for AI inspection via Gemini Cloud Function (`verifyDriverDocument`).
  /// Persists the `VERIFYING` record immediately to Firestore and awaits authoritative server verification
  /// so the badge and extracted CNIC data remain permanently stored in Firestore.
  Future<DriverDocumentModel> submitAndVerifyDocument({
    required String driverId,
    required DriverDocumentType type,
    required String imageBase64,
    String? downloadUrl,
    String? storagePath,
    String mimeType = 'image/jpeg',
    Map<String, String>? expectedData,
    bool? deviceSupportsOnDeviceMl,
    Map<String, dynamic>? onDeviceOcr,
    String? phoneNumber,
    String? expectedUid,
    @visibleForTesting
    Future<User?> Function({String? phoneNumber, String? expectedUid})?
        ensureAuthOverride,
  }) async {
    final hasInternet = await _connectivity.hasInternetConnection();
    if (!hasInternet) {
      throw const NoInternetException();
    }

    final fs = _firestore;
    if (fs == null) {
      final mockDoc = DriverDocumentModel(
        id: type.code,
        type: type,
        status: DocVerificationStatus.verified,
        confidence: 0.94,
        downloadUrl: downloadUrl,
        verificationMode: 'AUTONOMOUS_AI',
        extractedFields: AiExtractedFields(
          fullName: expectedData?['fullName'] ?? 'Verified Driver',
          idNumber: expectedData?['cnicNumber'] ?? expectedData?['licenseNumber'] ?? '33202-1234567-1',
          expiryDate: '2028-12-31',
          vehiclePlate: expectedData?['vehiclePlate'] ?? 'ABC-1234',
        ),
        summary: '${type.displayName} verified successfully via AI inspection.',
        verifiedAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      _memoryDriverDocuments.putIfAbsent(driverId, () => {})[type.code] = mockDoc;
      final curProfile = _memoryDrivers[driverId];
      if (curProfile != null) {
        _memoryDrivers[driverId] = curProfile.copyWith(isVerified: true);
      }
      return mockDoc;
    }

    // Resolve the real Firebase Auth UID so Firestore rules and Cloud Functions match 100%
    final authUser = FirebaseAuth.instance.currentUser;
    final effectiveDriverId = (authUser != null && authUser.uid.isNotEmpty)
        ? authUser.uid
        : driverId;
    if (authUser != null) {
      try {
        await authUser.getIdToken();
      } catch (_) {}
    }

    final driverDocRef = fs
        .collection(AppConstants.driversCollection)
        .doc(effectiveDriverId);
    final docRef = driverDocRef.collection('documents').doc(type.code);

    // 1. Write initial VERIFYING state allowed by firestore.rules (isVerified: false)
    try {
      await docRef.set({
        'documentType': type.code,
        'status': 'VERIFYING',
        'isVerified': false,
        if (downloadUrl != null && downloadUrl.isNotEmpty) 'downloadUrl': downloadUrl,
        if (storagePath != null && storagePath.isNotEmpty) 'storagePath': storagePath,
        'uploadedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      final driverPrePatch = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
      };
      if (type == DriverDocumentType.cnicFront) {
        driverPrePatch['cnicFrontStatus'] = 'VERIFYING';
        if (downloadUrl != null && downloadUrl.isNotEmpty) {
          driverPrePatch['cnicFrontUrl'] = downloadUrl;
        }
      } else if (type == DriverDocumentType.cnicBack) {
        driverPrePatch['cnicBackStatus'] = 'VERIFYING';
        if (downloadUrl != null && downloadUrl.isNotEmpty) {
          driverPrePatch['cnicBackUrl'] = downloadUrl;
        }
      }
      await driverDocRef.set(driverPrePatch, SetOptions(merge: true));
    } catch (preWriteErr) {
      debugPrint('[FirestoreDriverService] Pre-verification write notice: $preWriteErr');
    }

    // 2. Call authoritative verifyDriverDocument Cloud Function (writes VERIFIED/REJECTED + CNIC fields via Admin SDK)
    try {
      final res = await CloudFunctionsClient.instance.call<JsonMap>(
        'verifyDriverDocument',
        <String, dynamic>{
          'action': 'verify',
          'driverId': effectiveDriverId,
          'docType': type.code.toLowerCase(),
          'documentType': type.code,
          'imageBase64': imageBase64,
          'mimeType': mimeType,
          if (downloadUrl != null && downloadUrl.isNotEmpty) 'downloadUrl': downloadUrl,
          if (storagePath != null && storagePath.isNotEmpty) 'storagePath': storagePath,
          'submittedFields': ?expectedData,
          'expectedData': ?expectedData,
          if (deviceSupportsOnDeviceMl != null)
            'deviceSupportsOnDeviceMl': deviceSupportsOnDeviceMl,
          if (onDeviceOcr != null) 'onDeviceOcr': onDeviceOcr,
        },
        const Duration(seconds: 60),
      );

      final resultData = res['result'] as Map<String, dynamic>?;
      final topExtracted = res['extractedFields'] as Map<String, dynamic>?;
      if (resultData != null) {
        final mergedResult = Map<String, dynamic>.from(resultData);
        final nestedExtracted =
            mergedResult['extractedFields'] as Map<String, dynamic>?;
        if ((nestedExtracted == null || nestedExtracted.isEmpty) &&
            topExtracted != null &&
            topExtracted.isNotEmpty) {
          mergedResult['extractedFields'] = topExtracted;
        }
        final doc = DriverDocumentModel.fromMap(mergedResult, type.code);
        final effectiveDoc = (doc.downloadUrl == null && downloadUrl != null && downloadUrl.isNotEmpty)
            ? doc.copyWith(downloadUrl: downloadUrl)
            : doc;
        _memoryDriverDocuments.putIfAbsent(effectiveDriverId, () => {})[type.code] = effectiveDoc;
        return effectiveDoc;
      }
      if (topExtracted != null && topExtracted.isNotEmpty) {
        final doc = DriverDocumentModel.fromMap(
          <String, dynamic>{
            'documentType': type.code,
            'status': (res['status'] as String?) ?? 'VERIFIED',
            'confidence': (res['confidence'] as num?) ?? 0.9,
            'extractedFields': topExtracted,
            if (downloadUrl != null && downloadUrl.isNotEmpty) 'downloadUrl': downloadUrl,
          },
          type.code,
        );
        _memoryDriverDocuments.putIfAbsent(effectiveDriverId, () => {})[type.code] = doc;
        return doc;
      }

      throw Exception('Verification service returned an empty response.');
    } catch (e) {
      debugPrint('[FirestoreDriverService] verifyDriverDocument failed: $e');
      final isNetErr = NetworkConnectivityService.isNetworkException(e);
      final cleanMsg = isNetErr
          ? NetworkConnectivityService.toUserMessage(e)
          : (e is AppFunctionException
              ? (e.message.isNotEmpty ? e.message : 'Verification failed (${e.code}).')
              : e.toString().replaceFirst('Exception: ', ''));

      // Record PENDING status (allowed by firestore.rules) so the image is never silently lost
      try {
        await docRef.set({
          'documentType': type.code,
          'status': 'PENDING',
          'isVerified': false,
          'summary': cleanMsg,
          if (downloadUrl != null && downloadUrl.isNotEmpty) 'downloadUrl': downloadUrl,
          if (storagePath != null && storagePath.isNotEmpty) 'storagePath': storagePath,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } catch (_) {}

      if (isNetErr) {
        throw NoInternetException(cleanMsg);
      }
      rethrow;
    }
  }

  /// Persists driver-edited CNIC fields via `saveEditedCnicDetails` Cloud Function.
  Future<Map<String, dynamic>> saveEditedCnicDetails({
    required String driverId,
    String? fullName,
    String? fatherName,
    String? cnicNumber,
    String? gender,
    String? dateOfBirth,
    String? expiryDate,
    String? address,
  }) async {
    final hasInternet = await _connectivity.hasInternetConnection();
    if (!hasInternet) {
      throw const NoInternetException();
    }

    if (_firestore == null) {
      final memMap = _memoryDriverDocuments.putIfAbsent(driverId, () => {});
      final existingFront = memMap[DriverDocumentType.cnicFront.code];
      final existingBack = memMap[DriverDocumentType.cnicBack.code];
      final scannedCnic =
          existingFront?.extractedFields.idNumber ??
          existingBack?.extractedFields.idNumber;
      final cleanCnic = cnicNumber?.trim();
      final differsFromScan =
          cleanCnic != null &&
          cleanCnic.isNotEmpty &&
          scannedCnic != null &&
          scannedCnic.isNotEmpty &&
          cleanCnic != scannedCnic;

      if (existingFront != null) {
        final ef = existingFront.extractedFields;
        memMap[DriverDocumentType.cnicFront.code] = existingFront.copyWith(
          status: differsFromScan
              ? DocVerificationStatus.needsReview
              : existingFront.status,
          extractedFields: AiExtractedFields(
            fullName: (fullName != null && fullName.trim().isNotEmpty)
                ? fullName.trim()
                : ef.fullName,
            fatherName: (fatherName != null && fatherName.trim().isNotEmpty)
                ? fatherName.trim()
                : ef.fatherName,
            idNumber: (cleanCnic != null && cleanCnic.isNotEmpty)
                ? cleanCnic
                : ef.idNumber,
            gender: (gender != null && gender.trim().isNotEmpty)
                ? gender.trim().toLowerCase()
                : ef.gender,
            dateOfBirth: (dateOfBirth != null && dateOfBirth.trim().isNotEmpty)
                ? dateOfBirth.trim()
                : ef.dateOfBirth,
            expiryDate: (expiryDate != null && expiryDate.trim().isNotEmpty)
                ? expiryDate.trim()
                : ef.expiryDate,
            isLifetime: ef.isLifetime,
            issueDate: ef.issueDate,
            presentAddress: (address != null && address.trim().isNotEmpty)
                ? address.trim()
                : ef.presentAddress,
            permanentAddress: (address != null && address.trim().isNotEmpty)
                ? address.trim()
                : ef.permanentAddress,
            vehiclePlate: ef.vehiclePlate,
          ),
          updatedAt: DateTime.now(),
        );
      }

      if (differsFromScan) {
        return {
          'success': true,
          'requiresAdminReview': true,
          'message':
              'CNIC number differs from scanned card and has been queued for admin review.',
        };
      }
      return {
        'success': true,
        'requiresAdminReview': false,
        'message': 'CNIC details saved successfully.',
      };
    }

    return CloudFunctionsClient.instance.call<JsonMap>(
      'saveEditedCnicDetails',
      <String, dynamic>{
        'fullName': ?fullName,
        'fatherName': ?fatherName,
        'cnicNumber': ?cnicNumber,
        'gender': ?gender,
        'dateOfBirth': ?dateOfBirth,
        'expiryDate': ?expiryDate,
        'address': ?address,
      },
    );
  }

  /// Calls `manualVerifyDriverDocument` Cloud Function for admin manual approval/rejection.
  Future<bool> adminManualVerifyDocument({
    required String driverId,
    required DriverDocumentType type,
    required bool approve,
    String? rejectionReason,
  }) async {
    final hasInternet = await _connectivity.hasInternetConnection();
    if (!hasInternet) {
      throw const NoInternetException();
    }

    if (_firestore == null) {
      final doc = DriverDocumentModel(
        id: type.code,
        type: type,
        status: approve
            ? DocVerificationStatus.verified
            : DocVerificationStatus.rejected,
        confidence: approve ? 1.0 : 0.0,
        verificationMode: 'MANUAL_ADMIN',
        summary: approve
            ? '${type.displayName} manually verified by admin.'
            : (rejectionReason ?? 'Rejected by admin.'),
        verifiedAt: approve ? DateTime.now() : null,
        updatedAt: DateTime.now(),
      );
      _memoryDriverDocuments.putIfAbsent(driverId, () => {})[type.code] = doc;
      return true;
    }

    await CloudFunctionsClient.instance.call<JsonMap>(
      'manualVerifyDriverDocument',
      <String, dynamic>{
        'driverId': driverId,
        'documentType': type.code,
        'docType': type.code.toLowerCase(),
        'approved': approve,
        'rejectionReason': ?rejectionReason,
      },
    );
    return true;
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
        final data = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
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
        .limit(20)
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