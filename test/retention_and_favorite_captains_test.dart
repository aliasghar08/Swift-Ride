import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/passenger_preferences_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/presentation/view_models/rider_view_model.dart';
import 'package:swiftride/services/passenger_preferences_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  RideModel completedRide({
    required String id,
    required DateTime createdAt,
    double dropoffLat = 31.2900,
    double dropoffLng = 72.3450,
    double fare = 320,
  }) =>
      RideModel(
        id: id,
        riderId: 'user_ret_1',
        status: RideStatus.completed,
        pickup: LocationPoint.withGeotag(
          latitude: 31.2785,
          longitude: 72.3317,
          address: 'Satellite Town, Jhang',
        ),
        dropoff: LocationPoint.withGeotag(
          latitude: dropoffLat,
          longitude: dropoffLng,
          address: 'DHQ Hospital, Jhang',
        ),
        offeredFare: fare,
        acceptedFare: fare,
        suggestedFare: fare,
        distanceKm: 4.5,
        durationMin: 12,
        pin: '1234',
        createdAt: createdAt,
      );

  group('SavedPlaces & Favorite Captains Persistence', () {
    test('enforces 10-place cap, 20-captain cap, and Cargo recipient pre-fill', () async {
      final service = PassengerPreferencesService.instance;
      const uid = 'uid_retention_caps';

      for (int i = 1; i <= 12; i++) {
        await service.savePlace(
          uid,
          SavedPlace(
            id: 'place_$i',
            label: 'Custom',
            address: 'Stop $i',
            lat: 31.27 + i * 0.001,
            lng: 72.33,
          ),
        );
      }
      // Note: savePlace deduplicates by label too, so use distinct ids/labels for 10-cap
      for (int i = 1; i <= 12; i++) {
        await service.savePlace(
          uid,
          SavedPlace(
            id: 'unique_$i',
            label: 'Place $i',
            address: 'Address $i',
            lat: 31.27 + i * 0.001,
            lng: 72.33,
          ),
        );
      }
      expect(
        service.preferencesFor(uid).savedPlaces.length,
        lessThanOrEqualTo(PassengerPreferencesService.maxSavedPlaces),
      );

      for (int i = 1; i <= 21; i++) {
        await service.toggleFavoriteDriver(uid, 'drv_$i');
      }
      final prefs = service.preferencesFor(uid);
      expect(prefs.favoriteDriverIds.length, 20);
      expect(prefs.favoriteDriverIds.contains('drv_1'), isFalse);
      expect(prefs.favoriteDriverIds.contains('drv_21'), isTrue);

      final vm = RiderViewModel();
      const shopPreset = SavedPlace(
        id: 'shop_1',
        label: 'Shop',
        address: 'Main Bazaar, Jhang',
        lat: 31.28,
        lng: 72.34,
        defaultCargoRecipientName: 'Tariq Traders',
        defaultCargoRecipientPhone: '+923007654321',
      );
      await vm.applySavedPlace(shopPreset);
      expect(vm.prefilledCargoRecipientName, 'Tariq Traders');
      expect(vm.prefilledCargoRecipientPhone, '+923007654321');
      expect(vm.dropoffLocation?.address, 'Main Bazaar, Jhang');
    });
  });

  group('Time-of-Day Smart Commute Detection', () {
    test('detects repeated weekday commute within ±90 min and ignores unrelated hours', () {
      // Wednesday 08:30 AM
      final now = DateTime(2026, 12, 16, 8, 30);
      final rides = [
        // Matching weekday rides around 08:15 and 09:00 within 21 days
        completedRide(id: 'r1', createdAt: DateTime(2026, 12, 14, 8, 15), fare: 310),
        completedRide(id: 'r2', createdAt: DateTime(2026, 12, 10, 9, 0), fare: 330),
        // Unrelated evening ride
        completedRide(
          id: 'r3',
          createdAt: DateTime(2026, 12, 15, 20, 0),
          dropoffLat: 31.35,
          dropoffLng: 72.40,
          fare: 600,
        ),
      ];

      final suggestion = PassengerPreferencesService.detectRoutineCommute(
        rides,
        now: now,
      );
      expect(suggestion, isNotNull);
      expect(suggestion!.dropoffArea, 'DHQ Hospital');
      expect(suggestion.estimatedFare, 310);

      // Unrelated hour (15:00) -> null
      final offHour = PassengerPreferencesService.detectRoutineCommute(
        rides,
        now: DateTime(2026, 12, 16, 15, 0),
      );
      expect(offHour, isNull);
    });
  });
}
