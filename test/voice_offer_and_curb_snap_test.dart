import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/cargo_details_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/services/driver_voice_offer_service.dart';
import 'package:swiftride/services/map_service.dart';
import 'package:swiftride/services/native/native_storage_service.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Hands-Free Roman Urdu Offer Reader', () {
    test('formats Ride, Shared Pool, and Swift Cargo offers in Roman Urdu', () {
      final now = DateTime(2026, 12, 16);
      final ride = RideModel(
        id: 'r1',
        riderId: 'u1',
        pickup: const LocationPoint(
          latitude: 31.5204,
          longitude: 74.3587,
          address: 'Liberty Market, Gulberg',
        ),
        dropoff: const LocationPoint(
          latitude: 31.4700,
          longitude: 74.4100,
          address: 'DHA Phase 5, Lahore',
        ),
        distanceKm: 8.4,
        durationMin: 18.0,
        suggestedFare: 400,
        offeredFare: 420,
        pin: '1234',
        status: RideStatus.requested,
        createdAt: now,
      );

      final stdText = DriverVoiceOfferService.formatRomanUrduOffer(
        ride,
        netProfitPkr: 310,
      );
      expect(
        stdText,
        'Nayi ride: Liberty Market se DHA Phase 5, 8.4 kilometer, karaya 420 rupay, aapki bachat 310 rupay.',
      );

      final poolText = DriverVoiceOfferService.formatRomanUrduOffer(
        ride,
        netProfitPkr: 150,
        isSharedPool: true,
        detourKm: 1.2,
      );
      expect(
        poolText,
        'Saath sawari: Liberty Market se DHA Phase 5, izafi faasla 1.2 kilometer, izafi kamayi 420 rupay.',
      );

      final cargoRide = ride.copyWith(
        bookingType: 'cargo',
        cargoDetails: const CargoDetails(
          title: 'Medium Box',
          weightKg: 7.0,
          recipientName: 'Bilal',
          recipientPhone: '+923001234567',
        ),
      );
      final cargoText = DriverVoiceOfferService.formatRomanUrduOffer(
        cargoRide,
        netProfitPkr: 295,
      );
      expect(
        cargoText,
        'Naya cargo 7 kilo: Liberty Market se DHA Phase 5, karaya 420 rupay, aapki bachat 295 rupay.',
      );
    });

    test('deduplicates rideIds, respects mute toggle, and yields to turn-by-turn', () async {
      final spoken = <String>[];
      final service = DriverVoiceOfferService(
        storageService: NativeStorageService(),
        speaker: (text) async {
          spoken.add(text);
          return true;
        },
      );

      final ride = RideModel(
        id: 'r_dedup_1',
        riderId: 'u1',
        pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'Gulberg'),
        dropoff: const LocationPoint(latitude: 31.47, longitude: 74.41, address: 'DHA'),
        distanceKm: 6.0,
        durationMin: 14.0,
        suggestedFare: 300,
        offeredFare: 300,
        pin: '1234',
        status: RideStatus.requested,
        createdAt: DateTime(2026, 12, 16),
      );

      expect(await service.announceOfferIfEligible(ride, netProfitPkr: 220), isTrue);
      // Duplicate rideId is suppressed
      expect(await service.announceOfferIfEligible(ride, netProfitPkr: 220), isFalse);
      expect(spoken.length, 1);

      // Clearing history allows re-announcing; turn-by-turn speaking blocks it
      service.clearHistory();
      service.setTurnByTurnSpeaking(true);
      expect(await service.announceOfferIfEligible(ride, netProfitPkr: 220), isFalse);
      service.setTurnByTurnSpeaking(false);

      // Muting persists and blocks announcements
      await service.setEnabled(false);
      expect(await service.loadPreference(), isFalse);
      expect(await service.announceOfferIfEligible(ride, netProfitPkr: 220), isFalse);
    });
  });

  group('Curb-Snap & Gate Pickup Suggestions', () {
    test('snaps pins 20-120m away, ignores <20m and >120m, and caches via LruMemoizer', () async {
      final mapService = MapService.instance;
      var resolverCalls = 0;

      // 1. ~55m offset -> returns CurbSnapSuggestion and caches
      final rawPin = const LatLng(31.5200, 74.3500);
      final s1 = await mapService.suggestAccessiblePickup(
        rawPin,
        roadResolver: (lat, lng) async {
          resolverCalls++;
          return (lat: 31.5205, lng: 74.3500, roadName: 'Main Boulevard');
        },
      );
      expect(s1, isNotNull);
      expect(s1!.roadOrGateName, 'Main Boulevard');
      expect(s1.walkDistanceMeters, inInclusiveRange(20.0, 120.0));

      // Second call hits LruMemoizer cache without calling roadResolver again
      final s2 = await mapService.suggestAccessiblePickup(
        rawPin,
        roadResolver: (lat, lng) async {
          resolverCalls++;
          return (lat: 31.5205, lng: 74.3500, roadName: 'Main Boulevard');
        },
      );
      expect(s2, isNotNull);
      expect(resolverCalls, 1);

      // 2. < 20m offset -> ignored (returns null)
      final tooClose = await mapService.suggestAccessiblePickup(
        const LatLng(31.5300, 74.3600),
        roadResolver: (lat, lng) async =>
            (lat: 31.53005, lng: 74.3600, roadName: 'Street 1'),
      );
      expect(tooClose, isNull);

      // 3. > 120m offset -> ignored (returns null)
      final tooFar = await mapService.suggestAccessiblePickup(
        const LatLng(31.5400, 74.3700),
        roadResolver: (lat, lng) async =>
            (lat: 31.5420, lng: 74.3700, roadName: 'Highway'),
      );
      expect(tooFar, isNull);
    });
  });
}
