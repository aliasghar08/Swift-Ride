import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_offer_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/providers/ride_provider.dart';

void main() {
  group('Offer Lifecycle E2E Tests', () {
    test('RideOffer.fromMap normalizes uppercase/lowercase status and counterFare/fare fallback', () {
      final fromCounterFare = RideOffer.fromMap({
        'rideId': 'ride_1',
        'driverId': 'drv_1',
        'driverName': 'Captain Ali',
        'counterFare': 450,
        'status': 'pending',
        'etaMinutes': 4,
      }, docId: 'offer_1');

      expect(fromCounterFare.id, 'offer_1');
      expect(fromCounterFare.counterFare, 450.0);
      expect(fromCounterFare.status, 'PENDING');

      final fromFareAlias = RideOffer.fromMap({
        'rideId': 'ride_1',
        'driverId': 'drv_2',
        'fare': 400,
        'status': 'ACCEPTED',
      }, docId: 'offer_2');

      expect(fromFareAlias.counterFare, 400.0);
      expect(fromFareAlias.status, 'ACCEPTED');
    });

    test('RideProvider.submitDriverCounterOffer blocks self-bidding on own passenger request', () async {
      final provider = RideProvider();
      provider.setCurrentRideForTesting(
        RideModel(
          id: 'ride_self',
          riderId: 'uid_same',
          pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'Gulberg'),
          dropoff: const LocationPoint(latitude: 31.48, longitude: 74.30, address: 'Model Town'),
          vehicleType: 'car',
          offeredFare: 500,
          suggestedFare: 500,
          distanceKm: 8.5,
          durationMin: 18.0,
          pin: '1234',
          status: RideStatus.requested,
          createdAt: DateTime.now(),
        ),
      );

      final driver = DriverProfile(
        userId: 'uid_same',
        licenseNumber: 'LHR-9988',
        vehicle: const VehicleInfo(
          make: 'Suzuki',
          model: 'Alto',
          year: 2022,
          color: 'White',
          plate: 'LEA-2024',
          type: 'car',
        ),
        cnicStatus: 'verified',
        isVerified: true,
        subscriptionExpiresAt: DateTime.now().add(const Duration(days: 30)),
        createdAt: DateTime.now(),
      );

      final err = await provider.submitDriverCounterOffer(
        rideId: 'ride_self',
        driver: driver,
        driverName: 'Same User',
        counterFare: 500,
      );

      expect(err, isNotNull);
      expect(err!.toLowerCase(), contains('own passenger request'));
      provider.dispose();
    });

    test('RideProvider.handleIncomingOffers sorts lowest fare first and triggers Auto-Negotiate once', () async {
      final provider = RideProvider();
      String? banner;
      provider.onAutoNegotiateAccepted = (msg) => banner = msg;

      provider.setCurrentRideForTesting(
        RideModel(
          id: 'ride_auto',
          riderId: 'passenger_1',
          pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'Gulberg'),
          dropoff: const LocationPoint(latitude: 31.48, longitude: 74.30, address: 'Model Town'),
          vehicleType: 'car',
          offeredFare: 500,
          suggestedFare: 500,
          distanceKm: 8.5,
          durationMin: 18.0,
          pin: '1234',
          isAutoNegotiateEnabled: true,
          maxAutoAcceptFare: 500,
          status: RideStatus.requested,
          createdAt: DateTime.now(),
        ),
      );

      final offers = [
        RideOffer(
          id: 'offer_high',
          rideId: 'ride_auto',
          driverId: 'drv_high',
          driverName: 'Driver High',
          counterFare: 600,
          etaMinutes: 3,
          vehicleSummary: 'Alto',
          status: 'PENDING',
          createdAt: DateTime.now(),
        ),
        RideOffer(
          id: 'offer_match',
          rideId: 'ride_auto',
          driverId: 'drv_low',
          driverName: 'Driver Match',
          counterFare: 480,
          etaMinutes: 5,
          vehicleSummary: 'WagonR',
          status: 'pending',
          createdAt: DateTime.now(),
        ),
      ];

      provider.handleIncomingOffers(offers);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(provider.activeOffers.first.id, 'offer_match');
      expect(banner, contains('PKR 480'));
      expect(provider.isAcceptingOffer, isFalse);
      expect(provider.currentRide?.status, RideStatus.accepted);
      expect(provider.currentRide?.driverId, 'drv_low');
      provider.dispose();
    });

    test('effectiveDriverTelemetry falls back to ride.driverLocation when RTDB is idle', () {
      final now = DateTime.now();
      final telemetry = DriverTelemetry(
        latitude: 31.5210,
        longitude: 74.3590,
        heading: 90,
        speed: 8.5,
        updatedAt: now,
      );
      final provider = RideProvider(
        initialRide: RideModel(
          id: 'ride_rtdb_fb',
          riderId: 'rider_1',
          driverId: 'drv_1',
          status: RideStatus.accepted,
          pickup: const LocationPoint(latitude: 31.5204, longitude: 74.3587, address: 'Pickup'),
          dropoff: const LocationPoint(latitude: 31.5497, longitude: 74.3436, address: 'Dropoff'),
          offeredFare: 300,
          suggestedFare: 300,
          distanceKm: 5.0,
          durationMin: 12.0,
          pin: '1234',
          createdAt: now,
          driverLocation: telemetry,
        ),
      );
      expect(provider.effectiveDriverTelemetry?.latitude, 31.5210);
      expect(provider.effectiveDriverTelemetry?.longitude, 74.3590);
      provider.dispose();
    });
  });
}
