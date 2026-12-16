import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/utils/global_region_registry.dart';
import 'package:swiftride/domain/models/cargo_details_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/presentation/widgets/ride_chat_sheet.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/driver_voice_offer_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  RideModel sampleRide({bool isCargo = false}) => RideModel(
        id: isCargo ? 'cargo_voice_1' : 'ride_voice_1',
        riderId: 'rider_1',
        pickup: LocationPoint.withGeotag(
          latitude: 31.2785,
          longitude: 72.3317,
          address: 'Main Gate, Jhang',
        ),
        dropoff: LocationPoint.withGeotag(
          latitude: 31.2900,
          longitude: 72.3450,
          address: 'DHQ Hospital, Jhang',
        ),
        offeredFare: 350,
        suggestedFare: 340,
        distanceKm: 4.2,
        durationMin: 11,
        pin: '1234',
        createdAt: DateTime(2026, 12, 16),
        bookingType: isCargo ? 'cargo' : 'ride',
        cargoDetails: isCargo
            ? const CargoDetails(
                title: 'Parcel',
                weightKg: 3.0,
                recipientName: 'Usman',
                recipientPhone: '+923007654321',
              )
            : null,
      );

  group('Hands-Free Roman Urdu / English Offer Reader', () {
    test('formats Roman Urdu (PK) and English (US/AE) offers for Ride, Pool, and Cargo', () {
      final pk = GlobalRegionRegistry.resolveFromIso('PK')!;
      final us = GlobalRegionRegistry.resolveFromIso('US')!;
      final ae = GlobalRegionRegistry.resolveFromIso('AE')!;

      final pkRide = DriverVoiceOfferService.formatOffer(
        sampleRide(),
        netProfitPkr: 240,
        region: pk,
      );
      expect(
        pkRide,
        'Nayi ride: Main Gate se DHQ Hospital, 4.2 kilometer, karaya 350 rupay, aapki bachat 240 rupay.',
      );

      final pkPool = DriverVoiceOfferService.formatOffer(
        sampleRide(),
        netProfitPkr: 240,
        isSharedPool: true,
        detourKm: 1.1,
        region: pk,
      );
      expect(
        pkPool,
        'Saath sawari: Main Gate se DHQ Hospital, izafi faasla 1.1 kilometer, izafi kamayi 350 rupay.',
      );

      final pkCargo = DriverVoiceOfferService.formatOffer(
        sampleRide(isCargo: true),
        netProfitPkr: 260,
        region: pk,
      );
      expect(
        pkCargo,
        'Naya cargo 3 kilo: Main Gate se DHQ Hospital, karaya 350 rupay, aapki bachat 260 rupay.',
      );

      final usRide = DriverVoiceOfferService.formatOffer(
        sampleRide(),
        netProfitPkr: 10,
        region: us,
      );
      expect(
        usRide,
        r'New ride: Main Gate to DHQ Hospital, 4.2 kilometers, fare $ 350, net profit $ 10.',
      );

      final aeCargo = DriverVoiceOfferService.formatOffer(
        sampleRide(isCargo: true),
        netProfitPkr: 25,
        region: ae,
      );
      expect(
        aeCargo,
        'New cargo 3 kilograms: Main Gate to DHQ Hospital, fare AED 350, net profit AED 25.',
      );
    });

    test('deduplicates rideId, respects mute, and preempts during turn-by-turn speech', () async {
      final spoken = <String>[];
      final service = DriverVoiceOfferService(
        speaker: (text) async {
          spoken.add(text);
          return true;
        },
      );

      final ride = sampleRide();
      expect(
        await service.announceOfferIfEligible(ride, netProfitPkr: 220),
        isTrue,
      );
      expect(spoken.length, 1);

      // Duplicate rideId is skipped
      expect(
        await service.announceOfferIfEligible(ride, netProfitPkr: 220),
        isFalse,
      );
      expect(spoken.length, 1);

      // Turn-by-turn speech preempts offer announcements
      service.setTurnByTurnSpeaking(true);
      final ride2 = sampleRide().copyWith(id: 'ride_voice_2');
      expect(
        await service.announceOfferIfEligible(ride2, netProfitPkr: 220),
        isFalse,
      );
      service.setTurnByTurnSpeaking(false);

      // Mute blocks announcements
      await service.setEnabled(false);
      expect(
        await service.announceOfferIfEligible(ride2, netProfitPkr: 220),
        isFalse,
      );
    });
  });

  group('1-Tap Ride Chat Quick-Reply Pills', () {
    testWidgets('renders region-aware Captain vs Passenger quick-reply pills', (tester) async {
      final locPk = LocationProvider(autoStart: false);

      await tester.pumpWidget(
        CustomChangeNotifierProvider<LocationProvider>(
          notifier: locPk,
          child: const MaterialApp(
            home: Scaffold(
              body: RideChatSheet(
                rideId: 'ride_chat_1',
                currentUserId: 'driver_1',
                currentUserRole: 'driver',
                otherUserName: 'Ali',
                otherUserId: 'rider_1',
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Main 2 min mein pahunch raha hoon'), findsOneWidget);
      expect(find.text('Main gate par khara hoon'), findsOneWidget);

      // Switch to US (outside PK) and Passenger role
      locPk.updatePosition(40.7128, -74.0060);
      await tester.pumpWidget(
        CustomChangeNotifierProvider<LocationProvider>(
          notifier: locPk,
          child: const MaterialApp(
            home: Scaffold(
              body: RideChatSheet(
                rideId: 'ride_chat_1',
                currentUserId: 'rider_1',
                currentUserRole: 'rider',
                otherUserName: 'Captain',
                otherUserId: 'driver_1',
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text("I'm at the main gate"), findsOneWidget);
      expect(find.text('Coming out in 2 minutes'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      locPk.dispose();
    });
  });
}
