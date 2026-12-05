import { onSchedule } from 'firebase-functions/v2/scheduler';
import { onCall } from 'firebase-functions/v2/https';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import * as geofire from 'geofire-common';

interface RegionalTransitPrior {
  zoneName: string;
  lat: number;
  lng: number;
  baseScore: number;
  estimatedWaitMin: number;
  avgFarePkr: number;
  peakHours: [number, number][]; // [startHour24, endHour24] in PKT (UTC+5)
}

const REGIONAL_TRANSIT_PRIORS: RegionalTransitPrior[] = [
  {
    zoneName: 'Jhang Saddar Chowk & Bazaar',
    lat: 31.2681,
    lng: 72.3181,
    baseScore: 0.72,
    estimatedWaitMin: 4,
    avgFarePkr: 260,
    peakHours: [[8, 11], [17, 22]],
  },
  {
    zoneName: 'DHQ Hospital & Medical Hub',
    lat: 31.2745,
    lng: 72.3264,
    baseScore: 0.65,
    estimatedWaitMin: 5,
    avgFarePkr: 240,
    peakHours: [[8, 15], [18, 20]],
  },
  {
    zoneName: 'Daewoo & General Bus Stand',
    lat: 31.2818,
    lng: 72.3342,
    baseScore: 0.78,
    estimatedWaitMin: 3,
    avgFarePkr: 340,
    peakHours: [[6, 10], [16, 22]],
  },
  {
    zoneName: 'Gojra Road & Fawara Chowk',
    lat: 31.2792,
    lng: 72.3395,
    baseScore: 0.62,
    estimatedWaitMin: 6,
    avgFarePkr: 280,
    peakHours: [[7, 10], [13, 15], [17, 21]],
  },
  {
    zoneName: 'District Courts & Kacheri',
    lat: 31.2655,
    lng: 72.3112,
    baseScore: 0.58,
    estimatedWaitMin: 6,
    avgFarePkr: 230,
    peakHours: [[8, 15]],
  },
];

function getPktHour(): number {
  const now = new Date();
  return (now.getUTCHours() + 5) % 24;
}

export async function computeAndUpsertDemandHotspots(): Promise<{ updatedCells: number; prunedCells: number }> {
  const now = Date.now();
  const windowMs = 45 * 60 * 1000; // 45-minute moving window
  const sinceDate = new Date(now - windowMs);
  const expiryDate = new Date(now + 10 * 60 * 1000); // 10-minute validity

  // 0. Check if any drivers are online before scanning /rides
  const onlineDriverCheck = await db
    .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
    .where('isOnline', '==', true)
    .limit(1)
    .get();

  const hasOnlineDrivers = !onlineDriverCheck.empty;

  // 1. Fetch recent rides only when drivers are online
  let ridesSnap: FirebaseFirestore.QuerySnapshot | null = null;
  if (hasOnlineDrivers) {
    try {
      ridesSnap = await db
        .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
        .where('createdAt', '>=', Timestamp.fromDate(sinceDate))
        .limit(300)
        .get();
    } catch (err) {
      console.warn('[DemandHeatmap] Firestore timestamp query fallback:', err);
      ridesSnap = await db
        .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
        .limit(100)
        .get();
    }
  }

  // 2. Fetch online drivers to compute supply density
  const driversSnap = hasOnlineDrivers
    ? await db
        .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
        .where('isOnline', '==', true)
        .limit(500)
        .get()
    : null;

  const driverCountsByGeohash6: Record<string, number> = {};
  if (driversSnap) {
    for (const dDoc of driversSnap.docs) {
      const dData = dDoc.data();
      const gh = dData.currentLocation?.geohash;
      if (typeof gh === 'string' && gh.length >= 6) {
        const g6 = gh.slice(0, 6);
        driverCountsByGeohash6[g6] = (driverCountsByGeohash6[g6] || 0) + 1;
      }
    }
  }

  // 3. Cluster live ride requests into geohash6 cells
  interface CellCluster {
    count: number;
    openRequests: number;
    sumLat: number;
    sumLng: number;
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
        clusters[g6] = { count: 0, openRequests: 0, sumLat: 0, sumLng: 0 };
      }

      clusters[g6].count += 1;
      if (rData.status === 'REQUESTED' || rData.status === 'SEARCHING') {
        clusters[g6].openRequests += 1;
      }
      clusters[g6].sumLat += lat;
      clusters[g6].sumLng += lng;
    }
  }

  // 4. Batch upsert live + time-of-day predictive hotspot cells
  const batch = db.batch();
  let updatedCount = 0;
  const liveCellIds = new Set<string>();

  for (const [cellId, cluster] of Object.entries(clusters)) {
    const centerLat = cluster.sumLat / cluster.count;
    const centerLng = cluster.sumLng / cluster.count;
    const driversInCell = driverCountsByGeohash6[cellId] || 0;

    const rawRatio = (cluster.openRequests * 1.5 + cluster.count * 0.5) / Math.max(1, driversInCell);
    const demandScore = Math.min(1.0, Math.round(rawRatio * 100) / 100);

    let surgeMultiplier = 1.0;
    if (demandScore >= 0.70) {
      surgeMultiplier = Math.min(2.5, Math.round((1.0 + (demandScore - 0.4) * 2.0) * 10) / 10);
    } else if (demandScore >= 0.40) {
      surgeMultiplier = Math.min(1.5, Math.round((1.0 + (demandScore - 0.3) * 1.2) * 10) / 10);
    }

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
          avgFarePkr: 280,
          source: 'live',
          requestCount: cluster.count,
          driverCount: driversInCell,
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
    const demandScore = isPeak ? prior.baseScore : Math.max(0.38, Math.round((prior.baseScore * 0.65) * 100) / 100);
    const driversInCell = driverCountsByGeohash6[g6] || 0;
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
        requestCount: 0,
        driverCount: driversInCell,
        radiusM: 650.0,
        updatedAt: FieldValue.serverTimestamp(),
        expiresAt: Timestamp.fromDate(expiryDate),
      },
      { merge: true }
    );
    updatedCount++;
  }

  // 5. Prune expired hotspots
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

// Scheduled trigger running every 5 minutes
export const updateDemandHotspots = onSchedule(
  {
    schedule: 'every 5 minutes',
    region: APP_CONSTANTS.REGION,
  },
  async () => {
    await computeAndUpsertDemandHotspots();
  }
);

// Callable function for on-demand driver cockpit refresh
export const refreshDemandHotspots = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async () => {
    return await computeAndUpsertDemandHotspots();
  }
);
