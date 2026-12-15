import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/cargo_details_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/passenger_preferences_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/services/driver_voice_offer_service.dart';
import 'package:swiftride/services/passenger_preferences_service.dart';

void main() {
  group('Public Live Tracking (/track?token=...) Tests', () {
    test('RideModel serializes trackingToken and builds publicTrackingUrl', () {
      final ride = RideModel(
        id: 'ride_track_1',
        riderId: 'rider_1',
        pickup: const LocationPoint(latitude: 31.4, longitude: 73.0, address: 'Ayub Chowk, Jhang'),
        dropoff: const LocationPoint(latitude: 31.45, longitude: 73.1, address: 'Station'),
        offeredFare: 240,
        suggestedFare: 240,
        distanceKm: 5.2,
        durationMin: 12,
        pin: '4821',
        trackingToken: 'tok_abc123xyz',
        createdAt: DateTime(2026, 12, 15, 10, 50),
      );

      expect(ride.effectiveTrackingToken, 'tok_abc123xyz');
      expect(
        ride.publicTrackingUrl,
        'https://swift-ride-5ab75.web.app/track?token=tok_abc123xyz',
      );

      final parsed = RideModel.fromMap(ride.toMap());
      expect(parsed.trackingToken, 'tok_abc123xyz');
      expect(parsed.publicTrackingUrl, ride.publicTrackingUrl);
    });

    test('public/track/index.html and database.rules.json public_tracking rules are configured', () {
      final trackHtml = File('public/track/index.html').readAsStringSync();
      expect(trackHtml, contains('public_tracking/'));
      expect(trackHtml, contains('Driver is completing 1 nearby stop along your route'));

      final dbRules = jsonDecode(File('database.rules.json').readAsStringSync()) as Map<String, dynamic>;
      final rules = dbRules['rules'] as Map<String, dynamic>;
      final publicTracking = rules['public_tracking'] as Map<String, dynamic>;
      expect(publicTracking['.read'], isFalse);
      expect(publicTracking['.write'], isFalse);
      final tokenRule = publicTracking['\$token'] as Map<String, dynamic>;
      expect(tokenRule['.read'], isTrue);
      expect(tokenRule['.write'], isFalse);
    });
  });

  group('DriverVoiceOfferService Roman Urdu Tests', () {
    test('Formats Roman Urdu speech for passenger rides and cargo orders', () {
      final ride = RideModel(
        id: 'voice_ride_1',
        riderId: 'r1',
        pickup: const LocationPoint(latitude: 31.4, longitude: 73.0, address: 'Ayub Chowk, Jhang'),
        dropoff: const LocationPoint(latitude: 31.45, longitude: 73.1, address: 'Station, Jhang'),
        offeredFare: 240,
        suggestedFare: 240,
        distanceKm: 4.5,
        durationMin: 10,
        pin: '1111',
        createdAt: DateTime.now(),
      );

      expect(
        DriverVoiceOfferService.formatRomanUrduOffer(ride, netProfitPkr: 185),
        'Nayi ride: Ayub Chowk se Station, 4.5 kilometer, karaya 240 rupay, aapki bachat 185 rupay.',
      );

      final cargo = ride.copyWith(
        id: 'voice_cargo_1',
        bookingType: 'cargo',
        cargoDetails: const CargoDetails(
          title: 'Parcel',
          weightKg: 8.0,
          recipientName: 'Usman',
          recipientPhone: '+923001112233',
        ),
      );
      expect(
        DriverVoiceOfferService.formatRomanUrduOffer(cargo, netProfitPkr: 190),
        'Naya cargo 8 kilo: Ayub Chowk se Station, karaya 240 rupay, aapki bachat 190 rupay.',
      );
    });

    test('Deduplicates rideId and respects mute, turn-by-turn, and phone-call guards', () async {
      final spoken = <String>[];
      final service = DriverVoiceOfferService(
        speaker: (text) async {
          spoken.add(text);
          return true;
        },
      );

      final ride = RideModel(
        id: 'voice_dup_1',
        riderId: 'r1',
        pickup: const LocationPoint(latitude: 31.4, longitude: 73.0, address: 'Clock Tower'),
        dropoff: const LocationPoint(latitude: 31.45, longitude: 73.1, address: 'Superior College'),
        offeredFare: 300,
        suggestedFare: 300,
        distanceKm: 6.0,
        durationMin: 15,
        pin: '2222',
        createdAt: DateTime.now(),
      );

      expect(await service.announceOfferIfEligible(ride, netProfitPkr: 240), isTrue);
      expect(spoken.length, 1);

      // Duplicate rideId should not speak again
      expect(await service.announceOfferIfEligible(ride, netProfitPkr: 240), isFalse);
      expect(spoken.length, 1);

      // Suppressed during turn-by-turn speech or phone call or mute
      final ride2 = ride.copyWith(id: 'voice_dup_2');
      service.setTurnByTurnSpeaking(true);
      expect(await service.announceOfferIfEligible(ride2, netProfitPkr: 240), isFalse);
      service.setTurnByTurnSpeaking(false);

      service.setInPhoneCall(true);
      expect(await service.announceOfferIfEligible(ride2, netProfitPkr: 240), isFalse);
      service.setInPhoneCall(false);

      await service.setEnabled(false);
      expect(await service.announceOfferIfEligible(ride2, netProfitPkr: 240), isFalse);
      await service.setEnabled(true);

      expect(await service.announceOfferIfEligible(ride2, netProfitPkr: 240), isTrue);
      expect(spoken.length, 2);
    });
  });

  group('Saved Places & Favorite Captains Tests', () {
    test('SavedPlace and PassengerPreferences serialize and toggle favoriteDriverIds', () async {
      const uid = 'pass_pref_1';
      final prefsService = PassengerPreferencesService.instance;
      await prefsService.savePlace(
        uid,
        const SavedPlace(
          id: 'home',
          label: 'Home',
          address: 'Satellite Town, Jhang',
          lat: 31.27,
          lng: 72.33,
        ),
      );
      await prefsService.toggleFavoriteDriver(uid, 'drv_fav_1');

      final prefs = prefsService.preferencesFor(uid);
      expect(prefs.savedPlaces.length, 1);
      expect(prefs.savedPlaces.first.label, 'Home');
      expect(prefs.isFavoriteDriver('drv_fav_1'), isTrue);

      final roundtrip = PassengerPreferences.fromMap(prefs.toMap());
      expect(roundtrip.savedPlaces.first.address, 'Satellite Town, Jhang');
      expect(roundtrip.isFavoriteDriver('drv_fav_1'), isTrue);

      await prefsService.toggleFavoriteDriver(uid, 'drv_fav_1');
      expect(prefsService.preferencesFor(uid).isFavoriteDriver('drv_fav_1'), isFalse);
    });
  });
}
