import { describe, it, expect } from 'vitest';
import {
  recalculateSharedLegFares,
  getVehiclePoolingProfile,
} from '../src/modules/rides/recalculateSharedFares';

describe('recalculateSharedLegFares', () => {
  it('keeps solo fare at 100% when only 1 passenger is PIN-verified', () => {
    const res = recalculateSharedLegFares({
      legs: [
        {
          passengerUid: 'p1',
          rideId: 'r1',
          bookedSeats: 1,
          soloDistanceKm: 4,
          sharedDistanceKm: 6,
          soloMaxFare: 520,
          currentFare: 520,
          pinVerified: true,
        },
        {
          passengerUid: 'p2',
          rideId: 'r2',
          bookedSeats: 1,
          soloDistanceKm: 0,
          sharedDistanceKm: 6,
          soloMaxFare: 320,
          currentFare: 320,
          pinVerified: false,
        },
      ],
      vehicleType: 'car',
      detourKm: 0.6,
    });

    expect(res.legs[0].currentFare).toBe(520);
  });

  it('steps down fares when co-passenger PIN is verified while beating 1.18x floor', () => {
    const res = recalculateSharedLegFares({
      legs: [
        {
          passengerUid: 'p1',
          rideId: 'r1',
          bookedSeats: 1,
          soloDistanceKm: 4,
          sharedDistanceKm: 6,
          soloMaxFare: 520,
          currentFare: 520,
          pinVerified: true,
        },
        {
          passengerUid: 'p2',
          rideId: 'r2',
          bookedSeats: 1,
          soloDistanceKm: 0,
          sharedDistanceKm: 6,
          soloMaxFare: 320,
          currentFare: 320,
          pinVerified: true,
        },
      ],
      vehicleType: 'car',
      detourKm: 0.6,
    });

    expect(res.legs[0].currentFare).toBeLessThan(520);
    expect(res.totalDriverGross).toBeGreaterThanOrEqual(res.directCostFloor);
  });

  it('returns vehicle-specific pooling profiles and mega-city sevenSeater detour threshold', () => {
    const rikshaw = getVehiclePoolingProfile('rikshaw');
    expect(rikshaw.maxPassengerSeats).toBe(2);
    expect(rikshaw.maxDetourKm).toBe(0.8);
    expect(rikshaw.minOverlapKm).toBe(1.5);
    expect(rikshaw.multiStopUplift).toBe(1.08);

    const car = getVehiclePoolingProfile('car');
    expect(car.maxPassengerSeats).toBe(4);
    expect(car.maxDetourKm).toBe(1.5);
    expect(car.minOverlapKm).toBe(2.0);
    expect(car.multiStopUplift).toBe(1.12);

    const sevenDefault = getVehiclePoolingProfile('sevenSeater', 'Jhang');
    expect(sevenDefault.maxDetourKm).toBe(2.2);
    expect(sevenDefault.minOverlapKm).toBe(2.5);
    expect(sevenDefault.multiStopUplift).toBe(1.16);

    const sevenLahore = getVehiclePoolingProfile('sevenSeater', 'Lahore');
    expect(sevenLahore.maxDetourKm).toBe(2.5);

    const bike = getVehiclePoolingProfile('bike');
    expect(bike.maxPassengerSeats).toBe(1);
  });

  it('scales fuel share and cost floor higher in heavy traffic than free-flow', () => {
    const freeFlow = recalculateSharedLegFares({
      legs: [
        {
          passengerUid: 'p1',
          rideId: 'r1',
          bookedSeats: 1,
          soloDistanceKm: 4,
          sharedDistanceKm: 6,
          soloMaxFare: 520,
          currentFare: 520,
          pinVerified: true,
          congestionRatio: 1.0,
          roadQuality: 1,
          acEnabled: false,
        },
        {
          passengerUid: 'p2',
          rideId: 'r2',
          bookedSeats: 1,
          soloDistanceKm: 0,
          sharedDistanceKm: 6,
          soloMaxFare: 320,
          currentFare: 320,
          pinVerified: true,
          congestionRatio: 1.0,
          roadQuality: 1,
          acEnabled: false,
        },
      ],
      vehicleType: 'car',
      detourKm: 0.6,
    });

    const heavyTraffic = recalculateSharedLegFares({
      legs: [
        {
          passengerUid: 'p1',
          rideId: 'r1',
          bookedSeats: 1,
          soloDistanceKm: 4,
          sharedDistanceKm: 6,
          soloMaxFare: 520,
          currentFare: 520,
          pinVerified: true,
          congestionRatio: 1.8,
          roadQuality: 2,
          acEnabled: true,
        },
        {
          passengerUid: 'p2',
          rideId: 'r2',
          bookedSeats: 1,
          soloDistanceKm: 0,
          sharedDistanceKm: 6,
          soloMaxFare: 320,
          currentFare: 320,
          pinVerified: true,
          congestionRatio: 1.8,
          roadQuality: 2,
          acEnabled: true,
        },
      ],
      vehicleType: 'car',
      detourKm: 0.6,
    });

    expect(heavyTraffic.directCostFloor).toBeGreaterThan(freeFlow.directCostFloor);
    expect(heavyTraffic.legs[0].estimatedFuelSharePkr).toBeGreaterThan(
      freeFlow.legs[0].estimatedFuelSharePkr ?? 0,
    );
  });
});
