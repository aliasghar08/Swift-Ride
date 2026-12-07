export interface VehiclePoolingProfile {
  vehicleCategory: 'bike' | 'rikshaw' | 'car' | 'sevenSeater';
  maxPassengerSeats: number;
  maxDetourKm: number;
  minOverlapKm: number;
  multiStopUplift: number;
}

export function getVehiclePoolingProfile(
  rawVehicleType: string,
  cityName?: string
): VehiclePoolingProfile {
  const t = (rawVehicleType || 'car').toLowerCase().trim();
  const city = (cityName || '').toLowerCase().trim();
  const isMetro = city === 'lahore' || city === 'islamabad' || city === 'karachi';

  if (t.includes('bike') || t.includes('moto')) {
    return {
      vehicleCategory: 'bike',
      maxPassengerSeats: 1,
      maxDetourKm: 0,
      minOverlapKm: 0,
      multiStopUplift: 1.0,
    };
  }
  if (t.includes('rik')) {
    return {
      vehicleCategory: 'rikshaw',
      maxPassengerSeats: 2,
      maxDetourKm: 0.8,
      minOverlapKm: 1.5,
      multiStopUplift: 1.08,
    };
  }
  if (t.includes('seven') || t.includes('7') || t.includes('van') || t.includes('mpv')) {
    return {
      vehicleCategory: 'sevenSeater',
      maxPassengerSeats: 6,
      maxDetourKm: isMetro ? 2.5 : 2.2,
      minOverlapKm: 2.5,
      multiStopUplift: 1.16,
    };
  }
  return {
    vehicleCategory: 'car',
    maxPassengerSeats: 4,
    maxDetourKm: 1.5,
    minOverlapKm: 2.0,
    multiStopUplift: 1.12,
  };
}

export interface SharedPassengerLeg {
  passengerUid: string;
  rideId: string;
  bookedSeats: number;
  soloDistanceKm: number;
  sharedDistanceKm: number;
  soloMaxFare: number;
  currentFare: number;
  pinVerified: boolean;
  congestionRatio?: number;
  roadQuality?: number;
  acEnabled?: boolean;
  estimatedFuelSharePkr?: number;
  platformFeePkr?: number;
  driverPayoutSharePkr?: number;
}

export interface SharedFareRecalculationOutput {
  legs: SharedPassengerLeg[];
  totalDriverGross: number;
  totalFuelCost: number;
  totalMaintenanceCost: number;
  directCostFloor: number;
  driverNetProfit: number;
}

/**
 * Recalculates step-down fares for all PIN-verified onboard passengers
 * using vehicle-specific uplifts and per-segment traffic/road/A/C physics,
 * while enforcing the 1.18x direct cost floor and keeping every passenger's
 * fare <= their locked `soloMaxFare`.
 */
export function recalculateSharedLegFares(params: {
  legs: SharedPassengerLeg[];
  vehicleType: string;
  cityName?: string;
  fuelPricePerL?: number;
  detourKm?: number;
  platformFeeRate?: number;
}): SharedFareRecalculationOutput {
  const {
    legs,
    vehicleType,
    cityName,
    fuelPricePerL = 285.0,
    detourKm = 0.0,
    platformFeeRate = 0.02,
  } = params;

  if (legs.length === 0) {
    return {
      legs: [],
      totalDriverGross: 0,
      totalFuelCost: 0,
      totalMaintenanceCost: 0,
      directCostFloor: 0,
      driverNetProfit: 0,
    };
  }

  const profile = getVehiclePoolingProfile(vehicleType, cityName);
  const kmPerL =
    profile.vehicleCategory === 'sevenSeater'
      ? 11.5
      : profile.vehicleCategory === 'rikshaw'
      ? 23.0
      : 16.0;
  const wearPerKm =
    profile.vehicleCategory === 'sevenSeater'
      ? 5.0
      : profile.vehicleCategory === 'rikshaw'
      ? 2.5
      : 4.0;

  const verifiedLegs = legs.filter((l) => l.pinVerified);
  if (verifiedLegs.length <= 1) {
    const soloLegs = legs.map((l) => {
      const dist = Math.max(0.5, (l.soloDistanceKm || 0) + (l.sharedDistanceKm || 0));
      const cong = Math.min(3.0, Math.max(1.0, l.congestionRatio ?? 1.0));
      const rq = l.roadQuality ?? 1;
      const roadMult = rq === 0 ? 1.0 : rq === 1 ? 1.075 : 1.19;
      const acMult = l.acEnabled !== false && profile.vehicleCategory !== 'rikshaw' ? 1.065 : 1.0;
      const fuelShare = (dist / kmPerL) * (1.0 + (cong - 1.0) * 0.35) * roadMult * acMult * fuelPricePerL;
      const fee = Math.round(l.soloMaxFare * platformFeeRate * 10) / 10;
      return {
        ...l,
        currentFare: l.soloMaxFare,
        estimatedFuelSharePkr: Math.round(fuelShare * 10) / 10,
        platformFeePkr: fee,
        driverPayoutSharePkr: l.soloMaxFare - fee,
      };
    });
    const first = soloLegs[0];
    const dist = Math.max(0.5, (first.soloDistanceKm || 0) + (first.sharedDistanceKm || 0));
    const cong = Math.min(3.0, Math.max(1.0, first.congestionRatio ?? 1.0));
    const fuelCost = (dist / kmPerL) * (1.0 + (cong - 1.0) * 0.35) * fuelPricePerL;
    const maintCost = dist * wearPerKm * (1.0 + (cong - 1.0) * 0.50);
    const gross = soloLegs.reduce((s, l) => s + l.currentFare, 0);
    return {
      legs: soloLegs,
      totalDriverGross: gross,
      totalFuelCost: fuelCost,
      totalMaintenanceCost: maintCost,
      directCostFloor: (fuelCost + maintCost) * 1.18,
      driverNetProfit: gross - fuelCost - maintCost - gross * platformFeeRate,
    };
  }

  const totalSeatsOnboard = Math.min(
    profile.maxPassengerSeats,
    Math.max(1, verifiedLegs.reduce((s, l) => s + (l.bookedSeats || 1), 0))
  );
  const extraPassengers = Math.max(0, totalSeatsOnboard - 1);

  const baseRouteKm = Math.max(
    ...verifiedLegs.map((l) => (l.soloDistanceKm || 0) + (l.sharedDistanceKm || 0))
  );
  const totalRouteKm = Math.max(0.5, baseRouteKm + Math.max(0, Math.min(15, detourKm)));

  const avgCongestion =
    verifiedLegs.reduce((s, l) => s + Math.min(3.0, Math.max(1.0, l.congestionRatio ?? 1.0)), 0) /
    verifiedLegs.length;
  const avgRoadMult =
    verifiedLegs.reduce((s, l) => {
      const rq = l.roadQuality ?? 1;
      return s + (rq === 0 ? 1.0 : rq === 1 ? 1.075 : 1.19);
    }, 0) / verifiedLegs.length;
  const anyAc =
    verifiedLegs.some((l) => l.acEnabled !== false) && profile.vehicleCategory !== 'rikshaw';

  const trafficFuelMult = 1.0 + (avgCongestion - 1.0) * 0.35;
  const trafficMaintMult = 1.0 + (avgCongestion - 1.0) * 0.50;
  const acMult = anyAc ? 1.065 : 1.0;
  const payloadPenalty = 1.0 + extraPassengers * 0.035;

  const totalFuelCost =
    (totalRouteKm / kmPerL) * trafficFuelMult * avgRoadMult * acMult * payloadPenalty * fuelPricePerL;
  const totalMaintCost = totalRouteKm * wearPerKm * trafficMaintMult;
  const directCostFloor = (totalFuelCost + totalMaintCost) * 1.18;

  const detourCost =
    (detourKm / kmPerL) * trafficFuelMult * avgRoadMult * acMult * payloadPenalty * fuelPricePerL +
    detourKm * wearPerKm * trafficMaintMult;
  const multiStopUplift = profile.multiStopUplift;

  const rawFares: number[] = verifiedLegs.map((leg) => {
    const legTotalKm = Math.max(0.5, leg.soloDistanceKm + leg.sharedDistanceKm);
    const legCong = Math.min(3.0, Math.max(1.0, leg.congestionRatio ?? 1.0));
    const legTrafficFactor = 1.0 + (legCong - 1.0) * 0.12;
    const perKmSolo = (leg.soloMaxFare / legTotalKm) * legTrafficFactor;
    const soloPortion = leg.soloDistanceKm * perKmSolo;
    const sharedDivisor = 1.0 + (totalSeatsOnboard - 1) * 0.42;
    const sharedPortion = (leg.sharedDistanceKm * perKmSolo * multiStopUplift) / sharedDivisor;
    const detourShare =
      detourCost * ((leg.bookedSeats || 1) / totalSeatsOnboard) * multiStopUplift;
    const rounded = Math.round((soloPortion + sharedPortion + detourShare) / 5.0) * 5.0;
    return Math.min(leg.soloMaxFare, Math.max(50.0, rounded));
  });

  let sumFares = rawFares.reduce((s, v) => s + v, 0);
  if (sumFares < directCostFloor) {
    const deficit = directCostFloor - sumFares;
    const perLegAdd = Math.ceil(deficit / verifiedLegs.length / 5.0) * 5.0;
    for (let i = 0; i < rawFares.length; i++) {
      rawFares[i] = Math.min(verifiedLegs[i].soloMaxFare, rawFares[i] + perLegAdd);
    }
    sumFares = rawFares.reduce((s, v) => s + v, 0);
  }

  let vIdx = 0;
  const updatedLegs = legs.map((leg) => {
    if (!leg.pinVerified) {
      const fee = Math.round(leg.soloMaxFare * platformFeeRate * 10) / 10;
      return {
        ...leg,
        currentFare: leg.soloMaxFare,
        platformFeePkr: fee,
        driverPayoutSharePkr: leg.soloMaxFare - fee,
      };
    }
    const nextFare = rawFares[vIdx++];
    const fuelShare =
      Math.round(totalFuelCost * ((leg.bookedSeats || 1) / totalSeatsOnboard) * 10) / 10;
    const fee = Math.round(nextFare * platformFeeRate * 10) / 10;
    return {
      ...leg,
      currentFare: nextFare,
      estimatedFuelSharePkr: fuelShare,
      platformFeePkr: fee,
      driverPayoutSharePkr: nextFare - fee,
    };
  });

  return {
    legs: updatedLegs,
    totalDriverGross: sumFares,
    totalFuelCost,
    totalMaintenanceCost: totalMaintCost,
    directCostFloor,
    driverNetProfit: sumFares - totalFuelCost - totalMaintCost - sumFares * platformFeeRate,
  };
}
