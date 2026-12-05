import { onCall } from 'firebase-functions/v2/https';
import * as geofire from 'geofire-common';
import { z } from 'zod';
import { APP_CONSTANTS } from '../../config/constants';
import { db } from '../../config/firebase';
import { getGeminiModel, AI_CONFIG, logger } from '../../config/ai';
import { assertHasToken } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';

const CaptainCoPilotSchema = z.object({
  driverLat: z.number().min(-90).max(90),
  driverLng: z.number().min(-180).max(180),
  vehicleType: z.string().max(32).optional().default('car'),
  isOnline: z.boolean().optional().default(true),
  idleMinutes: z.number().min(0).max(1440).optional().default(0),
  todayNetProfitPkr: z.number().min(0).max(500000).optional().default(0),
  todayCompletedTrips: z.number().min(0).max(200).optional().default(0),
  weeklyCompletedRides: z.number().min(0).max(500).optional().default(0),
  autoAcceptEnabled: z.boolean().optional().default(false),
});

export interface CoPilotRecommendedZone {
  name: string;
  lat: number;
  lng: number;
  distanceKm: number;
  repositionFuelCostPkr: number;
  demandLevel: 'HIGH' | 'MEDIUM' | 'STEADY';
  reason: string;
  avgFarePkr: number;
  source: 'live' | 'predicted';
}

export type CoPilotActionType =
  | 'NAVIGATE_ZONE'
  | 'ENABLE_AUTO_ACCEPT'
  | 'ENABLE_SHARED_POOLING'
  | 'VIEW_WAIVER_TARGET';

export interface CoPilotActionItem {
  type: CoPilotActionType;
  title: string;
  subtitle: string;
  ctaLabel: string;
  targetLat?: number;
  targetLng?: number;
  targetName?: string;
}

export interface CaptainCoPilotResponse {
  headline: string;
  recommendedZones: CoPilotRecommendedZone[];
  actionItems: CoPilotActionItem[];
  romanUrduVoiceScript: string;
  cached: boolean;
  source: 'gemini' | 'heuristic';
}

const CACHE_TTL_MS = 10 * 60 * 1000;
const adviceCache = new Map<
  string,
  { response: CaptainCoPilotResponse; cachedAt: number }
>();

function mileageForVehicle(vehicleType: string): number {
  const v = vehicleType.toLowerCase();
  if (v.includes('bike')) return 44.0;
  if (v.includes('rikshaw') || v.includes('rickshaw')) return 23.0;
  if (v.includes('seven') || v.includes('van') || v.includes('mpv')) return 11.0;
  return 16.0;
}

function haversineKm(
  lat1: number,
  lng1: number,
  lat2: number,
  lng2: number,
): number {
  const r = 6371.0;
  const dLat = ((lat2 - lat1) * Math.PI) / 180.0;
  const dLng = ((lng2 - lng1) * Math.PI) / 180.0;
  const a =
    Math.sin(dLat / 2) * Math.sin(dLat / 2) +
    Math.cos((lat1 * Math.PI) / 180.0) *
      Math.cos((lat2 * Math.PI) / 180.0) *
      Math.sin(dLng / 2) *
      Math.sin(dLng / 2);
  return r * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

export const getCaptainCoPilotAdvice = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: true, cors: true },
  async (request): Promise<CaptainCoPilotResponse> => {
    const uid = assertHasToken(request);
    const raw = validateInput(CaptainCoPilotSchema, request.data);
    const data = {
      driverLat: raw.driverLat,
      driverLng: raw.driverLng,
      vehicleType: raw.vehicleType ?? 'car',
      isOnline: raw.isOnline ?? true,
      idleMinutes: raw.idleMinutes ?? 0,
      todayNetProfitPkr: raw.todayNetProfitPkr ?? 0,
      todayCompletedTrips: raw.todayCompletedTrips ?? 0,
      weeklyCompletedRides: raw.weeklyCompletedRides ?? 0,
      autoAcceptEnabled: raw.autoAcceptEnabled ?? false,
    };

    const g5 = geofire.geohashForLocation(
      [data.driverLat, data.driverLng],
      5,
    );
    const cacheKey = `${uid}:${g5}:${data.vehicleType}:${data.autoAcceptEnabled}`;
    const existing = adviceCache.get(cacheKey);
    if (existing && Date.now() - existing.cachedAt < CACHE_TTL_MS) {
      return { ...existing.response, cached: true };
    }

    // 1. Fetch live fuel price, demand_hotspots, and nearby open REQUESTED rides
    let fuelPrice = 285.0;
    try {
      const fuelDoc = await db
        .collection('system_config')
        .doc('fuel_rates')
        .get();
      const petrol = fuelDoc.data()?.petrolPrice;
      if (typeof petrol === 'number' && petrol > 0) fuelPrice = petrol;
    } catch (_) {}

    const kmPerL = mileageForVehicle(data.vehicleType);

    const hotspotsSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.DEMAND_HOTSPOTS)
      .limit(20)
      .get();

    const openRidesSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
      .where('status', '==', 'REQUESTED')
      .limit(25)
      .get();

    let nearbyOpenRides = 0;
    for (const rDoc of openRidesSnap.docs) {
      const gp = rDoc.data()?.pickup?.geopoint;
      if (gp && haversineKm(data.driverLat, data.driverLng, gp.latitude, gp.longitude) <= 6.0) {
        nearbyOpenRides++;
      }
    }

    // 2. Score and rank candidate zones by Net Opportunity (expectedFare - repositionFuelCost)
    const candidates: Array<
      CoPilotRecommendedZone & { netOpportunity: number }
    > = [];

    for (const doc of hotspotsSnap.docs) {
      const d = doc.data();
      const lat = Number(d.lat);
      const lng = Number(d.lng);
      if (!Number.isFinite(lat) || !Number.isFinite(lng)) continue;

      const distKm = Math.max(
        0.2,
        Math.round(
          haversineKm(data.driverLat, data.driverLng, lat, lng) * 10,
        ) / 10,
      );
      const fuelCost = Math.round((distKm / kmPerL) * fuelPrice);
      const avgFare = Number(d.avgFarePkr ?? 260);
      const score = Number(d.demandScore ?? 0.5);
      const src = d.source === 'live' ? 'live' : 'predicted';
      const netOpp = avgFare * (0.7 + score * 0.5) - fuelCost;

      candidates.push({
        name: (d.zoneName as string) || 'Active Pickup Zone',
        lat,
        lng,
        distanceKm: distKm,
        repositionFuelCostPkr: fuelCost,
        demandLevel: score >= 0.7 ? 'HIGH' : score >= 0.5 ? 'MEDIUM' : 'STEADY',
        reason:
          src === 'live'
            ? 'Live rider requests active nearby'
            : 'Peak commuter stand window',
        avgFarePkr: avgFare,
        source: src,
        netOpportunity: netOpp,
      });
    }

    if (candidates.length === 0) {
      candidates.push({
        name: 'Jhang Saddar Chowk & Bazaar',
        lat: 31.2681,
        lng: 72.3181,
        distanceKm: 1.4,
        repositionFuelCostPkr: Math.round((1.4 / kmPerL) * fuelPrice),
        demandLevel: 'HIGH',
        reason: 'Primary commercial & commuter hub',
        avgFarePkr: 260,
        source: 'predicted',
        netOpportunity: 240,
      });
    }

    candidates.sort((a, b) => b.netOpportunity - a.netOpportunity);
    const topZones: CoPilotRecommendedZone[] = candidates
      .slice(0, 3)
      .map(({ netOpportunity: _ignored, ...zone }) => zone);

    const top = topZones[0];
    const ridesToWaiver = Math.max(0, 15 - data.weeklyCompletedRides);

    // 3. Build deterministic action items & fallback
    const defaultActions: CoPilotActionItem[] = [
      {
        type: 'NAVIGATE_ZONE',
        title: `Move to ${top.name}`,
        subtitle: `${top.distanceKm} km away · Est. fuel PKR ${top.repositionFuelCostPkr}`,
        ctaLabel: 'Go Now',
        targetLat: top.lat,
        targetLng: top.lng,
        targetName: top.name,
      },
      ifAutoAcceptAction(data.autoAcceptEnabled),
      ridesToWaiver > 0
        ? {
            type: 'VIEW_WAIVER_TARGET',
            title: `${ridesToWaiver} rides to 0% Fee Waiver`,
            subtitle: `Today's profit: PKR ${Math.round(data.todayNetProfitPkr)} (${data.todayCompletedTrips} trips)`,
            ctaLabel: 'View Progress',
          }
        : {
            type: 'ENABLE_SHARED_POOLING',
            title: 'Turn on Hotspot Overlay',
            subtitle: `${nearbyOpenRides} open requests within 6 km`,
            ctaLabel: 'Show Hotspots',
          },
    ];

    const fallbackHeadline =
      nearbyOpenRides > 0
        ? `${nearbyOpenRides} open rides nearby · Best zone ${top.name} (${top.distanceKm} km)`
        : `Best pickup opportunity ${top.distanceKm} km away at ${top.name}`;

    const fallbackRomanUrdu = `Abhi ${top.name} par sawariyan zyada hain, ${top.distanceKm} kilometer door. Wahan jaayein aur AI Auto-Accept on karein taake ride miss na ho.`;

    let finalResponse: CaptainCoPilotResponse = {
      headline: fallbackHeadline,
      recommendedZones: topZones,
      actionItems: defaultActions,
      romanUrduVoiceScript: fallbackRomanUrdu,
      cached: false,
      source: 'heuristic',
    };

    // 4. Enrich headline & Roman Urdu script with Gemini when available
    try {
      const model = getGeminiModel(
        AI_CONFIG.MAX_OUTPUT_TOKENS_INSIGHT,
        'You are SwiftRide Captain Co-Pilot for Pakistani ride-hailing drivers. Return ONLY valid JSON.',
      );
      const prompt = `Driver context: vehicle=${data.vehicleType}, idleMinutes=${data.idleMinutes}, openRidesNearby=${nearbyOpenRides}, ridesToZeroFeeWaiver=${ridesToWaiver}, topZone=${JSON.stringify(top)}.
Return JSON with keys:
{
  "headline": "concise 1-sentence English status (< 90 chars)",
  "romanUrduVoiceScript": "clear, natural 2-sentence Roman Urdu spoken briefing telling the captain where to go and what to do"
}`;
      const res = await model.generateContent(prompt);
      const raw = res.response
        .text()
        .trim()
        .replace(/^```json\s*/i, '')
        .replace(/```\s*$/i, '')
        .trim();
      const parsed = JSON.parse(raw) as {
        headline?: string;
        romanUrduVoiceScript?: string;
      };
      if (parsed.headline && parsed.romanUrduVoiceScript) {
        finalResponse = {
          ...finalResponse,
          headline: parsed.headline,
          romanUrduVoiceScript: parsed.romanUrduVoiceScript,
          source: 'gemini',
        };
      }
    } catch (err) {
      logger.warn(
        { uid, err: (err as Error)?.message },
        '[CaptainCoPilot] Gemini enrichment fallback to heuristic',
      );
    }

    adviceCache.set(cacheKey, {
      response: finalResponse,
      cachedAt: Date.now(),
    });
    return finalResponse;
  },
);

function ifAutoAcceptAction(autoAcceptEnabled: boolean): CoPilotActionItem {
  if (!autoAcceptEnabled) {
    return {
      type: 'ENABLE_AUTO_ACCEPT',
      title: 'Enable ±5% AI Auto-Accept',
      subtitle: 'Auto-lock fair rides during rush hour without tapping',
      ctaLabel: 'Enable Now',
    };
  }
  return {
    type: 'ENABLE_SHARED_POOLING',
    title: 'Show Live Demand Hotspots',
    subtitle: 'AI Auto-Accept is active · Keep hotspot rings visible',
    ctaLabel: 'Toggle Map',
  };
}
