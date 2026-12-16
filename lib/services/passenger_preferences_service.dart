import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import '../domain/models/passenger_preferences_model.dart';
import 'native/native_storage_service.dart';

/// Manages Passenger `savedPlaces` and `favoriteDriverIds` under `/users/{uid}`.
class PassengerPreferencesService extends ChangeNotifier {
  PassengerPreferencesService._();
  static final PassengerPreferencesService instance = PassengerPreferencesService._();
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
    final next = current.copyWith(savedPlaces: nextPlaces);
    _cache[uid] = next;
    notifyListeners();
    await _persist(uid, next);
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
