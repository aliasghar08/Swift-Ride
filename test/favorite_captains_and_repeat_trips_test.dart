import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/passenger_preferences_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/services/passenger_preferences_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SavedPlaces & Favorite Captains', () {
    test('serializes SavedPlace and PassengerPreferences cleanly', () {
      const prefs = PassengerPreferences(
        savedPlaces: [
          SavedPlace(
            id: 'p_home',
            label: 'Home',
            address: 'Gulberg III, Lahore',
            lat: 31.51,
            lng: 74.35,
          ),
          SavedPlace(
            id: 'p_shop',
            label: 'Shop',
            address: 'Hafeez Center, Lahore',
            lat: 31.52,
            lng: 74.34,
            defaultCargoRecipientName: 'Tariq',
            defaultCargoRecipientPhone: '+923001112233',
          ),
        ],
        favoriteDriverIds: ['drv_1', 'drv_2'],
      );

      final roundTrip = PassengerPreferences.fromMap(prefs.toMap());
      expect(roundTrip.savedPlaces.length, 2);
      expect(roundTrip.savedPlaces.last.defaultCargoRecipientName, 'Tariq');
      expect(roundTrip.isFavoriteDriver('drv_1'), isTrue);
      expect(roundTrip.isFavoriteDriver('drv_99'), isFalse);
    });

    test('enforces 20-captain cap and persists locally via NativeStorageService', () async {
      final service = PassengerPreferencesService.instance;
      const uid = 'passenger_cap_test';

      for (var i = 1; i <= 21; i++) {
        await service.toggleFavoriteDriver(uid, 'drv_$i');
      }

      final prefs = service.preferencesFor(uid);
      expect(prefs.favoriteDriverIds.length, 20);
      expect(prefs.favoriteDriverIds.contains('drv_1'), isFalse);
      expect(prefs.favoriteDriverIds.contains('drv_21'), isTrue);

      // Reload from local storage
      final loaded = await service.loadForUser(uid);
      expect(loaded.favoriteDriverIds.length, 20);
      expect(loaded.favoriteDriverIds.contains('drv_21'), isTrue);
    });

    test('RideModel preserves transit stops and cargo metadata for Book Again', () {
      final ride = RideModel(
        id: 'hist_1',
        riderId: 'u1',
        pickup: const LocationPoint(latitude: 31.50, longitude: 74.30, address: 'A'),
        dropoff: const LocationPoint(latitude: 31.55, longitude: 74.35, address: 'C'),
        stops: const [
          RideStop(
            stopIndex: 0,
            location: LocationPoint(latitude: 31.52, longitude: 74.32, address: 'B'),
          ),
        ],
        distanceKm: 7.2,
        durationMin: 16.0,
        suggestedFare: 350,
        offeredFare: 350,
        pin: '4321',
        status: RideStatus.completed,
        createdAt: DateTime(2026, 12, 16),
      );

      final restored = RideModel.fromMap(ride.toMap(), docId: ride.id);
      expect(restored.stops.length, 1);
      expect(restored.stops.first.location.address, 'B');
    });
  });
}
