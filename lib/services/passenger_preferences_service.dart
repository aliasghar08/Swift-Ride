import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import '../core/utils/geohash_util.dart';
import '../domain/models/location_point_model.dart';
import '../domain/models/passenger_preferences_model.dart';
import '../domain/models/ride_model.dart';
import '../domain/models/ride_status.dart';
import 'native/native_storage_service.dart';

class RoutineCommuteSuggestion {
  final LocationPoint pickupLocation;
  final String pickupAddress;
  final LocationPoint dropoffLocation;
  final String dropoffAddress;
  final String vehicleType;
  final int estimatedFare;

  const RoutineCommuteSuggestion({
    required this.pickupLocation,
    required this.pickupAddress,
    required this.dropoffLocation,
    required this.dropoffAddress,
    required this.vehicleType,
    required this.estimatedFare,
  });

  String get dropoffArea {
    final trimmed = dropoffAddress.trim();
    if (trimmed.isEmpty) return 'Destination';
    final comma = trimmed.indexOf(',');
    return (comma > 0 ? trimmed.substring(0, comma) : trimmed).trim();
  }
}

/// Manages Passenger `savedPlaces` and `favoriteDriverIds` under `/users/{uid}`.
class PassengerPreferencesService extends ChangeNotifier {
  PassengerPreferencesService._();
  static final PassengerPreferencesService instance = PassengerPreferencesService._();
  static const int maxSavedPlaces = 10;
  static const int maxFavoriteDrivers = 20;

  final NativeStorageService _storage = NativeStorageService();
  final Map<String, PassengerPreferences> _cache = {};

  static String _localKey(String uid) => 'passenger_prefs_$uid';

  PassengerPreferences preferencesFor(String uid) =>
      _cache[uid] ?? const PassengerPreferences();

  void setPreferencesForTesting(String uid, PassengerPreferences prefs) {
    _cache[uid] = prefs;
    notifyListeners();
  }

  Future<PassengerPreferences> loadForUser(String uid) async {
    if (uid.isEmpty) return preferencesFor(uid);
    // 1. Hydrate from local NativeStorageService first for instant offline availability
    try {
      final rawLocal = await _storage.getString(_localKey(uid));
      if (rawLocal != null && rawLocal.isNotEmpty) {
        final decoded = jsonDecode(rawLocal);
        if (decoded is Map) {
          _cache[uid] = PassengerPreferences.fromMap(
            Map<String, dynamic>.from(decoded),
          );
          notifyListeners();
        }
      }
    } catch (_) {}

    if (Firebase.apps.isEmpty) return preferencesFor(uid);
    try {
      final doc = await FirebaseFirestore.instance.collection('users').doc(uid).get();
      final prefs = PassengerPreferences.fromMap(doc.data());
      _cache[uid] = prefs;
      await _storage.setString(_localKey(uid), jsonEncode(prefs.toMap()));
      notifyListeners();
      return prefs;
    } catch (e) {
      debugPrint('[PassengerPreferencesService] loadForUser notice: $e');
      return preferencesFor(uid);
    }
  }

  Future<void> savePlace(String uid, SavedPlace place) async {
    final current = preferencesFor(uid);
    final nextPlaces = [
      ...current.savedPlaces.where((p) => p.id != place.id && p.label != place.label),
      place,
    ];
    if (nextPlaces.length > maxSavedPlaces) {
      nextPlaces.removeRange(0, nextPlaces.length - maxSavedPlaces);
    }
    final next = current.copyWith(savedPlaces: nextPlaces);
    _cache[uid] = next;
    notifyListeners();
    await _persist(uid, next);
  }

  /// Detects a repeated time-of-day commute from [recentRides] (past 21 days,
  /// within ±90 minutes of [now], matching weekday/weekend, >= 2 trips within 350m).
  static RoutineCommuteSuggestion? detectRoutineCommute(
    List<RideModel> recentRides, {
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final cutoff = ref.subtract(const Duration(days: 21));
    final refIsWeekend = ref.weekday >= DateTime.saturday;
    final refMinutes = ref.hour * 60 + ref.minute;

    final candidates = recentRides.where((r) {
      if (r.status != RideStatus.completed) return false;
      if (r.createdAt.isBefore(cutoff)) return false;
      final rideIsWeekend = r.createdAt.weekday >= DateTime.saturday;
      if (rideIsWeekend != refIsWeekend) return false;
      final rideMinutes = r.createdAt.hour * 60 + r.createdAt.minute;
      final diff = (rideMinutes - refMinutes).abs();
      final circularDiff = diff > 720 ? 1440 - diff : diff;
      return circularDiff <= 90;
    }).toList();

    if (candidates.length < 2) return null;

    // Cluster by dropoff within 350m (0.35 km)
    List<RideModel>? bestCluster;
    for (final seed in candidates) {
      final cluster = candidates.where((other) {
        final distKm = GeohashUtil.distanceKm(
          seed.dropoff.latitude,
          seed.dropoff.longitude,
          other.dropoff.latitude,
          other.dropoff.longitude,
        );
        return distKm <= 0.35;
      }).toList();
      if (cluster.length >= 2 &&
          (bestCluster == null || cluster.length > bestCluster.length)) {
        bestCluster = cluster;
      }
    }

    if (bestCluster == null || bestCluster.length < 2) return null;
    bestCluster.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final latest = bestCluster.first;
    final fare = (latest.acceptedFare ?? latest.offeredFare).round();
    return RoutineCommuteSuggestion(
      pickupLocation: latest.pickup,
      pickupAddress: latest.pickup.address,
      dropoffLocation: latest.dropoff,
      dropoffAddress: latest.dropoff.address,
      vehicleType: latest.vehicleType,
      estimatedFare: fare > 0 ? fare : latest.suggestedFare.round(),
    );
  }

  Future<void> toggleFavoriteDriver(String uid, String driverId) async {
    if (driverId.isEmpty) return;
    final current = preferencesFor(uid);
    final favs = [...current.favoriteDriverIds];
    if (favs.contains(driverId)) {
      favs.remove(driverId);
    } else {
      if (favs.length >= maxFavoriteDrivers) {
        favs.removeAt(0);
      }
      favs.add(driverId);
    }
    final next = current.copyWith(favoriteDriverIds: favs);
    _cache[uid] = next;
    notifyListeners();
    await _persist(uid, next);
  }

  Future<void> _persist(String uid, PassengerPreferences prefs) async {
    if (uid.isEmpty) return;
    try {
      await _storage.setString(_localKey(uid), jsonEncode(prefs.toMap()));
    } catch (_) {}
    if (Firebase.apps.isEmpty) return;
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .set(prefs.toMap(), SetOptions(merge: true));
    } catch (e) {
      debugPrint('[PassengerPreferencesService] persist notice: $e');
    }
  }
}
