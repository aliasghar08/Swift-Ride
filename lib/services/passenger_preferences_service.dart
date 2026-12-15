import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import '../domain/models/passenger_preferences_model.dart';

/// Manages Passenger `savedPlaces` and `favoriteDriverIds` under `/users/{uid}`.
class PassengerPreferencesService extends ChangeNotifier {
  PassengerPreferencesService._();
  static final PassengerPreferencesService instance = PassengerPreferencesService._();

  final Map<String, PassengerPreferences> _cache = {};

  PassengerPreferences preferencesFor(String uid) =>
      _cache[uid] ?? const PassengerPreferences();

  void setPreferencesForTesting(String uid, PassengerPreferences prefs) {
    _cache[uid] = prefs;
    notifyListeners();
  }

  Future<PassengerPreferences> loadForUser(String uid) async {
    if (uid.isEmpty || Firebase.apps.isEmpty) return preferencesFor(uid);
    try {
      final doc = await FirebaseFirestore.instance.collection('users').doc(uid).get();
      final prefs = PassengerPreferences.fromMap(doc.data());
      _cache[uid] = prefs;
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
      favs.add(driverId);
    }
    final next = current.copyWith(favoriteDriverIds: favs);
    _cache[uid] = next;
    notifyListeners();
    await _persist(uid, next);
  }

  Future<void> _persist(String uid, PassengerPreferences prefs) async {
    if (uid.isEmpty || Firebase.apps.isEmpty) return;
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
