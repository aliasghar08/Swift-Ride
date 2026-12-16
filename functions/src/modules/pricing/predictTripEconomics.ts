import { onCall } from 'firebase-functions/v2/https';
import * as geofire from 'geofire-common';
import { z } from 'zod';
import { APP_CONSTANTS } from '../../config/constants';
import { db } from '../../config/firebase';
import { assertHasToken } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import defaultWeightsJson from './defaultPricingWeights.json';

interface DenseLayer {
  name?: string;
  activation: string;
  weights: number[][];
  bias: number[];
}

interface PricingModelWeights {
  version: string;
  features: string[];
  targets: string[];
  feature_min: number[];
  feature_max: number[];
  target_min: number[];
  target_max: number[];
  layers: DenseLayer[];
  calibrationMultiplier?: number;
}

const PredictTripEconomicsSchema = z.object({
  distanceKm: z.number().min(0.1).max(200),
  durationMin: z.number().min(0.5).max(600),
  congestionRatio: z.number().min(0.5).max(3.5).optional().default(1.0),
  vehicleTier: z.number().min(0).max(5),
  roadCondition: z.number().min(0).max(2).optional().default(1),
  acEnabled: z.number().min(0).max(1).optional().default(0),
  bookedSeats: z.number().min(1).max(8).optional().default(1),
  fuelPrice: z.number().min(0).max(1000).optional(),
  pickupLat: z.number().min(-90).max(90).optional(),
  pickupLng: z.number().min(-180).max(180).optional(),
  hourOfDay: z.number().min(0).max(23).optional(),
  approachDistanceKm: z.number().min(0).max(30).optional().default(0),
});

const CACHE_TTL_MS = 10 * 60 * 1000; // 10 minutes
const DEFAULT_FUEL_PRICE_PKR = 285.0;

let cachedWeights: PricingModelWeights =
  defaultWeightsJson as unknown as PricingModelWeights;
let weightsLoadedAt = 0;

let cachedFuelPrice = DEFAULT_FUEL_PRICE_PKR;
let fuelLoadedAt = 0;

async function getActiveModelWeights(): Promise<PricingModelWeights> {
  const now = Date.now();
  if (weightsLoadedAt > 0 && now - weightsLoadedAt < CACHE_TTL_MS) {
    return cachedWeights;
  }
  try {
    const snap = await db
      .collection('system_config')
      .doc('pricing_model_weights')
      .get();
    if (snap.exists) {
      const data = snap.data() as Partial<PricingModelWeights> | undefined;
      if (
        data &&
        Array.isArray(data.layers) &&
        data.layers.length > 0 &&
        Array.isArray(data.feature_min) &&
        Array.isArray(data.feature_max) &&
        Array.isArray(data.target_min) &&
        Array.isArray(data.target_max)
      ) {
        cachedWeights = data as PricingModelWeights;
      }
    }
  } catch (err) {
    console.warn('[predictTripEconomics] Weights refresh fallback to bundled:', err);
  } finally {
    weightsLoadedAt = now;
  }
  return cachedWeights;
}

async function getLiveFuelPrice(requestedPrice?: number): Promise<number> {
  if (requestedPrice !== undefined && requestedPrice > 0) {
    return Math.min(Math.max(requestedPrice, 150), 600);
  }
  const now = Date.now();
  if (fuelLoadedAt > 0 && now - fuelLoadedAt < CACHE_TTL_MS) {
    return cachedFuelPrice;
  }
  try {
    const snap = await db
      .collection('system_config')
      .doc('fuel_rates')
      .get();
    const petrol = snap.data()?.petrolPrice;
    if (typeof petrol === 'number' && petrol > 0) {
      cachedFuelPrice = petrol;
    }
  } catch (err) {
    console.warn('[predictTripEconomics] Fuel rate fallback:', err);
  } finally {
    fuelLoadedAt = now;
  }
  return cachedFuelPrice;
}

async function getDemandMultiplier(
  pickupLat?: number,
  pickupLng?: number,
): Promise<number> {
  if (pickupLat === undefined || pickupLng === undefined) {
    return 1.0;
  }
  try {
    const g6 = geofire.geohashForLocation([pickupLat, pickupLng], 6);
    const snap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.DEMAND_HOTSPOTS)
      .doc(g6)
      .get();
    if (!snap.exists) return 1.0;
    const data = snap.data();
    const score = Number(data?.demandScore ?? 0);
    if (!Number.isFinite(score) || score <= 1.0) return 1.0;
    // Bounded demand multiplier between 1.0 and 1.15
    const mult = 1.0 + Math.min(0.15, Math.max(0.0, (score - 1.0) * 0.05));
    return Number(mult.toFixed(4));
  } catch (err) {
    console.warn('[predictTripEconomics] Demand hotspot lookup fallback:', err);
    return 1.0;
  }
}

function forwardPass(
  rawFeatures: number[],
  model: PricingModelWeights,
): number[] {
  // 1. Min-Max normalize input features (clamped to [0, 1])
  let vec = rawFeatures.map((val, idx) => {
    const min = model.feature_min[idx] ?? 0;
    const max = model.feature_max[idx] ?? 1;
    const norm = (val - min) / (max - min + 1e-7);
    return Math.min(1.0, Math.max(0.0, norm));
  });

  // 2. Dense layer forward propagation
  for (const layer of model.layers) {
    const outDim = layer.bias.length;
    const nextVec = new Array<number>(outDim);
    const isRelu = layer.activation.toLowerCase() === 'relu';

    for (let j = 0; j < outDim; j++) {
      let sum = layer.bias[j] ?? 0;
      for (let i = 0; i < vec.length; i++) {
        sum += vec[i] * (layer.weights[i]?.[j] ?? 0);
      }
      nextVec[j] = isRelu ? Math.max(0, sum) : sum;
    }
    vec = nextVec;
  }

  // 3. Denormalize outputs
  return vec.map((normVal, idx) => {
    const min = model.target_min[idx] ?? 0;
    const max = model.target_max[idx] ?? 1;
    return normVal * (max - min) + min;
  });
}

export const predictTripEconomics = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false, cors: true },
  async (request) => {
    assertHasToken(request);
    const data = validateInput(PredictTripEconomicsSchema, request.data);

    const [model, fuelPrice, demandMultiplier] = await Promise.all([
      getActiveModelWeights(),
      getLiveFuelPrice(data.fuelPrice),
      getDemandMultiplier(data.pickupLat, data.pickupLng),
    ]);

    // Default hourOfDay to Pakistan Standard Time (UTC+5)
    const pktHour =
      data.hourOfDay ?? ((new Date().getUTCHours() + 5) % 24);
    const sinHour = Math.sin((2 * Math.PI * pktHour) / 24);
    const cosHour = Math.cos((2 * Math.PI * pktHour) / 24);
    const approachKm = data.approachDistanceKm ?? 0;

    const base8: number[] = [
      data.distanceKm,
      data.durationMin,
      data.congestionRatio ?? 1.0,
      data.vehicleTier,
      data.roadCondition ?? 1,
      data.acEnabled ?? 0,
      data.bookedSeats ?? 1,
      fuelPrice,
    ];
    const rawInputs: number[] =
      Array.isArray(model.features) && model.features.length >= 11
        ? [...base8, sinHour, cosHour, approachKm]
        : base8;

    const outputs = forwardPass(rawInputs, model);
    const rawFuelLiters = outputs[0] ?? 0.05;
    const rawMaintPkr = outputs[1] ?? 2.0;
    const rawFarePkr = outputs[2] ?? 100.0;
    const rawAcceptProb = outputs.length >= 4 ? outputs[3] : 0.78;

    const predictedFuelLiters = Number(
      Math.max(0.03, rawFuelLiters || 0.05).toFixed(3),
    );
    const predictedMaintenancePkr = Number(
      Math.max(2.0, rawMaintPkr || 2.0).toFixed(2),
    );
    const fuelCostPkr = Number((predictedFuelLiters * fuelPrice).toFixed(2));

    // Apply calibrationMultiplier ([0.90, 1.12]), demand multiplier, 1.18x cost floor, and round to nearest 5 PKR
    const rawCalib = typeof model.calibrationMultiplier === 'number' ? model.calibrationMultiplier : 1.0;
    const calibrationMultiplier = Math.min(1.12, Math.max(0.90, rawCalib));
    const costFloor = (fuelCostPkr + predictedMaintenancePkr) * 1.18;
    const demandAdjustedFare = Math.max(40.0, rawFarePkr) * demandMultiplier * calibrationMultiplier;
    const flooredFare = Math.max(demandAdjustedFare, costFloor);
    const predictedFarePkr = Math.round(flooredFare / 5) * 5;
    const driverNetProfit = Number(
      (predictedFarePkr - (fuelCostPkr + predictedMaintenancePkr)).toFixed(2),
    );
    const fastAcceptProbability = Number(
      Math.min(0.99, Math.max(0.05, rawAcceptProb || 0.78)).toFixed(4),
    );

    return {
      predictedFuelLiters,
      predictedMaintenancePkr,
      fuelCostPkr,
      predictedFarePkr,
      driverNetProfit,
      fastAcceptProbability,
      fuelPrice,
      demandMultiplier,
      modelVersion: model.version || 'v3-11feat-150k',
      isAiPredicted: true,
    };
  },
);
