import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/ai/ml/pricing_ml_service.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/trip_economics_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/view_models/rider_view_model.dart';
import 'package:swiftride/services/map_service.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Curb-Snap & Gate Pickup Suggestions', () {
    test('snaps pins 20-120m away, ignores <20m and >120m, and caches via LruMemoizer', () async {
      final mapService = MapService.instance;
      var calls = 0;

      // ~55m offset -> valid CurbSnapSuggestion + cached on repeat call
      const pin = LatLng(31.4697, 74.2728);
      final first = await mapService.suggestAccessiblePickup(
        pin,
        roadResolver: (lat, lng) async {
          calls++;
          return (lat: 31.4702, lng: 74.2728, roadName: 'Canal Bank Road');
        },
      );
      expect(first, isNotNull);
      expect(first!.roadOrGateName, 'Canal Bank Road');
      expect(first.walkDistanceMeters, inInclusiveRange(20.0, 120.0));

      final second = await mapService.suggestAccessiblePickup(
        pin,
        roadResolver: (lat, lng) async {
          calls++;
          return (lat: 31.4702, lng: 74.2728, roadName: 'Canal Bank Road');
        },
      );
      expect(second, isNotNull);
      expect(calls, 1);

      // < 20m offset -> ignored
      final tooClose = await mapService.suggestAccessiblePickup(
        const LatLng(31.4800, 74.2800),
        roadResolver: (lat, lng) async =>
            (lat: 31.48005, lng: 74.2800, roadName: 'Side Lane'),
      );
      expect(tooClose, isNull);

      // > 120m offset -> ignored
      final tooFar = await mapService.suggestAccessiblePickup(
        const LatLng(31.4900, 74.2900),
        roadResolver: (lat, lng) async =>
            (lat: 31.4925, lng: 74.2900, roadName: 'Ring Road'),
      );
      expect(tooFar, isNull);
    });
  });

  group('1-Tap Pickup Landmark & Gate Chips', () {
    test('RideModel.pickupNote serializes cleanly across toMap, fromMap, and copyWith', () {
      final pickup = LocationPoint.withGeotag(
        latitude: 31.2785,
        longitude: 72.3317,
        address: 'College Road, Jhang',
      );
      final dropoff = LocationPoint.withGeotag(
        latitude: 31.2900,
        longitude: 72.3500,
        address: 'DHQ Hospital, Jhang',
      );

      final ride = RideModel(
        id: 'ride_note_1',
        riderId: 'user_1',
        pickup: pickup,
        dropoff: dropoff,
        offeredFare: 300,
        suggestedFare: 300,
        distanceKm: 4.5,
        durationMin: 12,
        pin: '4821',
        createdAt: DateTime(2026, 12, 16),
        pickupNote: 'Hospital Gate',
      );

      final map = ride.toMap();
      expect(map['pickupNote'], 'Hospital Gate');

      final hydrated = RideModel.fromMap(map, docId: 'ride_note_1');
      expect(hydrated.pickupNote, 'Hospital Gate');

      final updated = hydrated.copyWith(pickupNote: 'Main Gate');
      expect(updated.pickupNote, 'Main Gate');
    });

    test('RiderViewModel.setPickupNote trims, caps at 80 chars, and toggles cleanly', () {
      final vm = RiderViewModel();
      expect(vm.pickupNote, isNull);

      vm.setPickupNote('  Main Gate  ');
      expect(vm.pickupNote, 'Main Gate');

      vm.setPickupNote(null);
      expect(vm.pickupNote, isNull);

      final longNote = 'A' * 100;
      vm.setPickupNote(longNote);
      expect(vm.pickupNote!.length, 80);
    });
  });

  group('Live Match-Probability Gauge', () {
    test('evaluateBidMatchOutlook returns high, moderate, and low tiers as fare changes', () {
      final baseline = const TripEconomics(
        distanceKm: 8.0,
        durationMin: 18.0,
        totalFare: 400.0,
        fuelPricePerL: 260.0,
        fuelPriceSource: 'test',
        isFuelPriceLive: false,
        vehicleMileageKmPerL: 14.0,
        fuelConsumedLiters: 0.57,
        fuelCost: 148.0,
        maintenanceRatePerKm: 4.5,
        maintenanceCost: 36.0,
        serviceCharges: 8.0,
        driverTotalExpenses: 192.0,
        driverNetProfit: 208.0,
        profitPerMinute: 11.5,
        bookedSeats: 1,
        totalSeats: 4,
        vehicleType: VehicleType.car,
        fastAcceptProbability: 0.78,
      );

      final high = PricingMLService.evaluateBidMatchOutlook(
        proposedFarePkr: 420.0,
        baselineEconomics: baseline,
      );
      expect(high.tier, 'high');
      expect(high.suggestedBoostPkr, 0);
      expect(high.probability, inInclusiveRange(0.70, 0.98));
      expect(high.label, 'High match chance • ~1–3 min');

      final moderate = PricingMLService.evaluateBidMatchOutlook(
        proposedFarePkr: 320.0,
        baselineEconomics: baseline,
      );
      expect(moderate.tier, 'moderate');
      expect(moderate.suggestedBoostPkr, 0);
      expect(moderate.probability, inInclusiveRange(0.42, 0.699));
      expect(moderate.label, 'Moderate match chance • ~3–6 min');

      final low = PricingMLService.evaluateBidMatchOutlook(
        proposedFarePkr: 220.0,
        baselineEconomics: baseline,
      );
      expect(low.tier, 'low');
      expect(low.suggestedBoostPkr, 25);
      expect(low.probability, inInclusiveRange(0.08, 0.419));
      expect(low.label, 'Low match chance • +PKR 25 boosts speed');
    });
  });
}
