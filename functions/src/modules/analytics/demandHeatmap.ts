import { onSchedule } from 'firebase-functions/v2/scheduler';
import { onCall } from 'firebase-functions/v2/https';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import * as geofire from 'geofire-common';

export type CompetitionLevel = 'LOW' | 'MODERATE' | 'HIGH';

export interface CompetingDriversByVehicle {
  bike: number;
  rikshaw: number;
  car: number;
  van: number;
}

interface RegionalTransitPrior {
  zoneName: string;
  lat: number;
  lng: number;
  baseScore: number;
  estimatedWaitMin: number;
  avgFarePkr: number;
  peakHours: [number, number][];
}

const REGIONAL_TRANSIT_PRIORS: RegionalTransitPrior[] = [
  // Jhang
  { zoneName: 'Jhang Saddar Chowk & Bazaar', lat: 31.2681, lng: 72.3181, baseScore: 0.72, estimatedWaitMin: 4, avgFarePkr: 260, peakHours: [[8, 11], [17, 22]] },
  { zoneName: 'DHQ Hospital & Medical Hub', lat: 31.2745, lng: 72.3264, baseScore: 0.65, estimatedWaitMin: 5, avgFarePkr: 240, peakHours: [[8, 15], [18, 20]] },
  { zoneName: 'Daewoo & General Bus Stand', lat: 31.2818, lng: 72.3342, baseScore: 0.78, estimatedWaitMin: 3, avgFarePkr: 340, peakHours: [[6, 10], [16, 22]] },
  { zoneName: 'Gojra Road & Fawara Chowk', lat: 31.2792, lng: 72.3395, baseScore: 0.62, estimatedWaitMin: 6, avgFarePkr: 280, peakHours: [[7, 10], [13, 15], [17, 21]] },
  { zoneName: 'District Courts & Kacheri', lat: 31.2655, lng: 72.3112, baseScore: 0.58, estimatedWaitMin: 6, avgFarePkr: 230, peakHours: [[8, 15]] },
  // Lahore
  { zoneName: 'Johar Town / Emporium', lat: 31.4697, lng: 74.2728, baseScore: 0.80, estimatedWaitMin: 4, avgFarePkr: 420, peakHours: [[9, 12], [17, 23]] },
  { zoneName: 'Gulberg / MM Alam', lat: 31.5126, lng: 74.3508, baseScore: 0.84, estimatedWaitMin: 3, avgFarePkr: 460, peakHours: [[10, 14], [18, 23]] },
  { zoneName: 'Thokar / Bahria Corridor', lat: 31.4665, lng: 74.2279, baseScore: 0.74, estimatedWaitMin: 5, avgFarePkr: 540, peakHours: [[7, 11], [16, 21]] },
  // Islamabad / Rawalpindi
  { zoneName: 'F-10 Markaz, Islamabad', lat: 33.6941, lng: 73.0124, baseScore: 0.76, estimatedWaitMin: 4, avgFarePkr: 430, peakHours: [[9, 13], [17, 22]] },
  { zoneName: 'Blue Area, Islamabad', lat: 33.7104, lng: 73.0589, baseScore: 0.79, estimatedWaitMin: 4, avgFarePkr: 450, peakHours: [[8, 11], [16, 20]] },
  { zoneName: 'Saddar / Murree Rd, Rawalpindi', lat: 33.5973, lng: 73.0525, baseScore: 0.75, estimatedWaitMin: 4, avgFarePkr: 360, peakHours: [[8, 12], [17, 22]] },
  // Karachi
  { zoneName: 'Clifton / Teen Talwar, Karachi', lat: 24.8282, lng: 67.0338, baseScore: 0.82, estimatedWaitMin: 4, avgFarePkr: 490, peakHours: [[9, 13], [17, 23]] },
  { zoneName: 'Gulshan-e-Iqbal, Karachi', lat: 24.9204, lng: 67.0906, baseScore: 0.77, estimatedWaitMin: 4, avgFarePkr: 420, peakHours: [[8, 12], [17, 22]] },
];

export function classifyCompetitionLevel(
  demand: number,
  competingDrivers: number
): { opportunityScore: number; competitionLevel: CompetitionLevel } {
  const ratio = Number((demand / Math.max(1, competingDrivers)).toFixed(2));
  let competitionLevel: CompetitionLevel = 'HIGH';
  if (ratio >= 1.5) {
    competitionLevel = 'LOW';
  } else if (ratio >= 0.7) {
    competitionLevel = 'MODERATE';
  }
  return { opportunityScore: ratio, competitionLevel };
}

function normalizeDriverVehicleBucket(rawType: unknown): keyof CompetingDriversByVehicle {
  const t = typeof rawType === 'string' ? rawType.toLowerCase().trim() : '';
  if (t.includes('bike') || t.includes('moto')) return 'bike';
  if (t.includes('rik')) return 'rikshaw';
  if (t.includes('seven') || t.includes('7') || t.includes('van') || t.includes('mpv')) return 'van';
  return 'car';
}

function getPktHour(): number {
  const now = new Date();
  return (now.getUTCHours() + 5) % 24;
}

interface OnlineDriverCoord {
  lat: number;
  lng: number;
  bucket: keyof CompetingDriversByVehicle;
}

function countCompetingDriversWithinRadius(
  centerLat: number,
  centerLng: number,
  onlineDrivers: OnlineDriverCoord[],
  radiusKm = 1.5
): { total: number; byVehicle: CompetingDriversByVehicle } {
  const byVehicle: CompetingDriversByVehicle = { bike: 0, rikshaw: 0, car: 0, van: 0 };
  let total = 0;

  for (const d of onlineDrivers) {
    const distKm = geofire.distanceBetween([centerLat, centerLng], [d.lat, d.lng]);
    if (distKm <= radiusKm) {
      total++;
      byVehicle[d.bucket]++;
    }
  }
  return { total, byVehicle };
}

export async function computeAndUpsertDemandHotspots(): Promise<{ updatedCells: number; prunedCells: number }> {
  const now = Date.now();
  const windowMs = 45 * 60 * 1000;
  const sinceDate = new Date(now - windowMs);
  const expiryDate = new Date(now + 10 * 60 * 1000);

  // Idle-aware early exit: avoid 24/7 Firestore reads/writes when zero drivers
  // are online AND zero recent REQUESTED rides exist.
  const [anyOnlineSnap, anyRequestedSnap] = await Promise.all([
    db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).where('isOnline', '==', true).limit(1).get(),
    db
      .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
      .where('status', '==', 'REQUESTED')
      .where('createdAt', '>=', sinceDate)
      .limit(1)
      .get(),
  ]);
  if (anyOnlineSnap.empty && anyRequestedSnap.empty) {
    return { updatedCells: 0, prunedCells: 0 };
  }

  // 1. Fetch online drivers for live supply competition
  const driversSnap = await db
    .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
    .where('isOnline', '==', true)
    .limit(500)
    .get();

  const onlineDrivers: OnlineDriverCoord[] = [];
  for (const dDoc of driversSnap.docs) {
    const dData = dDoc.data();
    const lat = dData.currentLocation?.lat ?? dData.currentLocation?.geopoint?.latitude;
    const lng = dData.currentLocation?.lng ?? dData.currentLocation?.geopoint?.longitude;
    if (typeof lat === 'number' && typeof lng === 'number') {
      onlineDrivers.push({
        lat,
        lng,
        bucket: normalizeDriverVehicleBucket(dData.vehicleType || dData.vehicle?.type),
      });
    }
  }

  // 2. Fetch recent rides (last 45 minutes)
  let ridesSnap: FirebaseFirestore.QuerySnapshot | null = null;
  try {
    ridesSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
      .where('createdAt', '>=', Timestamp.fromDate(sinceDate))
      .limit(300)
      .get();
  } catch (err) {
    console.warn('[DemandHeatmap] Firestore timestamp query fallback:', err);
    ridesSnap = await db.collection(APP_CONSTANTS.COLLECTIONS.RIDES).limit(100).get();
  }

  interface CellCluster {
    count: number;
    openRequests: number;
    sumLat: number;
    sumLng: number;
    sumFare: number;
    fareSamples: number;
  }

  const clusters: Record<string, CellCluster> = {};
  if (ridesSnap) {
    for (const rDoc of ridesSnap.docs) {
      const rData = rDoc.data();
      const pGeo = rData.pickup?.geopoint;
      if (!pGeo) continue;

      const lat = pGeo.latitude;
      const lng = pGeo.longitude;
      const g6 = geofire.geohashForLocation([lat, lng], 6);

      if (!clusters[g6]) {
        clusters[g6] = { count: 0, openRequests: 0, sumLat: 0, sumLng: 0, sumFare: 0, fareSamples: 0 };
      }

      clusters[g6].count += 1;
      if (rData.status === 'REQUESTED' || rData.status === 'SEARCHING') {
        clusters[g6].openRequests += 1;
      }
      if (typeof rData.offeredFare === 'number' && rData.offeredFare > 0) {
        clusters[g6].sumFare += rData.offeredFare;
        clusters[g6].fareSamples += 1;
      }
      clusters[g6].sumLat += lat;
      clusters[g6].sumLng += lng;
    }
  }

  const batch = db.batch();
  let updatedCount = 0;
  const liveCellIds = new Set<string>();

  for (const [cellId, cluster] of Object.entries(clusters)) {
    const centerLat = cluster.sumLat / cluster.count;
    const centerLng = cluster.sumLng / cluster.count;
    const { total: competingDriversTotal, byVehicle: competingDriversByVehicle } =
      countCompetingDriversWithinRadius(centerLat, centerLng, onlineDrivers, 1.5);

    const effectiveDemand = Math.max(cluster.openRequests, cluster.count * 0.6);
    const { opportunityScore, competitionLevel } = classifyCompetitionLevel(
      effectiveDemand,
      competingDriversTotal
    );

    const demandScore = Math.min(1.0, Math.round(((cluster.openRequests * 1.5 + cluster.count * 0.5) / Math.max(1, competingDriversTotal)) * 100) / 100);
    let surgeMultiplier = 1.0;
    if (demandScore >= 0.7) {
      surgeMultiplier = Math.min(2.5, Math.round((1.0 + (demandScore - 0.4) * 2.0) * 10) / 10);
    } else if (demandScore >= 0.4) {
      surgeMultiplier = Math.min(1.5, Math.round((1.0 + (demandScore - 0.3) * 1.2) * 10) / 10);
    }

    const avgFarePkr = cluster.fareSamples > 0 ? Math.round(cluster.sumFare / cluster.fareSamples) : 280;

    if (demandScore >= 0.35 || cluster.openRequests > 0) {
      liveCellIds.add(cellId);
      const cellRef = db.collection(APP_CONSTANTS.COLLECTIONS.DEMAND_HOTSPOTS).doc(cellId);
      batch.set(
        cellRef,
        {
          cellId,
          zoneName: 'Active Pickup Zone',
          lat: centerLat,
          lng: centerLng,
          demandScore,
          surgeMultiplier,
          estimatedWaitMin: Math.max(2, Math.round(8 - demandScore * 5)),
          avgFarePkr,
          source: 'live',
          activeRequests: cluster.openRequests,
          requestCount: cluster.count,
          driverCount: competingDriversTotal,
          competingDriversTotal,
          competingDriversByVehicle,
          opportunityScore,
          competitionLevel,
          radiusM: 650.0,
          updatedAt: FieldValue.serverTimestamp(),
          expiresAt: Timestamp.fromDate(expiryDate),
        },
        { merge: true }
      );
      updatedCount++;
    }
  }

  // 4b. Seed time-of-day regional transit priors for cells without live activity
  const pktHour = getPktHour();
  for (const prior of REGIONAL_TRANSIT_PRIORS) {
    const g6 = geofire.geohashForLocation([prior.lat, prior.lng], 6);
    if (liveCellIds.has(g6)) continue;

    const isPeak = prior.peakHours.some(([start, end]) => pktHour >= start && pktHour < end);
    const demandScore = isPeak ? prior.baseScore : Math.max(0.38, Math.round(prior.baseScore * 0.65 * 100) / 100);
    const { total: competingDriversTotal, byVehicle: competingDriversByVehicle } =
      countCompetingDriversWithinRadius(prior.lat, prior.lng, onlineDrivers, 1.5);
    const priorDemandCount = isPeak ? 4 : 2;
    const { opportunityScore, competitionLevel } = classifyCompetitionLevel(
      priorDemandCount,
      competingDriversTotal
    );

    const cellRef = db.collection(APP_CONSTANTS.COLLECTIONS.DEMAND_HOTSPOTS).doc(g6);
    batch.set(
      cellRef,
      {
        cellId: g6,
        zoneName: prior.zoneName,
        lat: prior.lat,
        lng: prior.lng,
        demandScore,
        surgeMultiplier: demandScore >= 0.7 ? 1.2 : 1.0,
        estimatedWaitMin: isPeak ? prior.estimatedWaitMin : prior.estimatedWaitMin + 3,
        avgFarePkr: prior.avgFarePkr,
        source: 'predicted',
        activeRequests: priorDemandCount,
        requestCount: priorDemandCount,
        driverCount: competingDriversTotal,
        competingDriversTotal,
        competingDriversByVehicle,
        opportunityScore,
        competitionLevel,
        radiusM: 650.0,
        updatedAt: FieldValue.serverTimestamp(),
        expiresAt: Timestamp.fromDate(expiryDate),
      },
      { merge: true }
    );
    updatedCount++;
  }

  let prunedCount = 0;
  try {
    const expiredSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.DEMAND_HOTSPOTS)
      .where('expiresAt', '<=', Timestamp.fromDate(new Date(now)))
      .limit(100)
      .get();

    for (const expDoc of expiredSnap.docs) {
      batch.delete(expDoc.ref);
      prunedCount++;
    }
  } catch (err) {
    console.warn('[DemandHeatmap] Expired prune query note:', err);
  }

  await batch.commit();
  console.log(`[DemandHeatmap] Updated ${updatedCount} hotspots, pruned ${prunedCount} expired cells.`);
  return { updatedCells: updatedCount, prunedCells: prunedCount };
}

export const updateDemandHotspots = onSchedule(
  {
    schedule: 'every 5 minutes',
    region: APP_CONSTANTS.REGION,
  },
  async () => {
    await computeAndUpsertDemandHotspots();
  }
);

export const refreshDemandHotspots = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async () => {
    return await computeAndUpsertDemandHotspots();
  }
);
