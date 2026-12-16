import * as geofire from 'geofire-common';

export interface PoolWaypointPair {
  rideId: string;
  pickup?: [number, number];
  dropoff: [number, number];
  pickupCompleted?: boolean;
}

export interface PoolWaypointNode {
  rideId: string;
  type: 'pickup' | 'dropoff';
  lat: number;
  lng: number;
}

export interface PoolDpResult {
  orderedWaypoints: PoolWaypointNode[];
  totalDistanceKm: number;
}

/**
 * O(1) triangular-inequality lower bound for en-route shared pooling.
 * Because road distance >= straight-line Haversine distance, if this lower
 * bound exceeds `maxDetourKm`, the candidate can be pruned immediately.
 */
export function computePoolLowerBoundKm(
  driverCoord: [number, number],
  newPickup: [number, number],
  newDropoff: [number, number],
  existingDropoff: [number, number]
): number {
  const distDriverToPickup = geofire.distanceBetween(driverCoord, newPickup);
  const distPickupToDrop = geofire.distanceBetween(newPickup, newDropoff);
  const distDirect = geofire.distanceBetween(driverCoord, existingDropoff);
  return Math.max(0, distDriverToPickup + distPickupToDrop - distDirect);
}

/**
 * Precedence-constrained Bitmask Dynamic Programming (`dp[mask][last]`) for
 * optimal shared-pool waypoint sequencing. Strictly enforces visiting each
 * co-rider's `pickup` before their `dropoff`.
 */
export function optimizePoolWaypoints(
  driverCoord: [number, number],
  pairs: PoolWaypointPair[]
): PoolDpResult {
  const nodes: PoolWaypointNode[] = [];
  const pickupIdxForDropoff = new Map<number, number>();

  for (const pair of pairs) {
    let pickupIdx: number | undefined;
    if (!pair.pickupCompleted && pair.pickup) {
      pickupIdx = nodes.length;
      nodes.push({
        rideId: pair.rideId,
        type: 'pickup',
        lat: pair.pickup[0],
        lng: pair.pickup[1],
      });
    }
    const dropIdx = nodes.length;
    nodes.push({
      rideId: pair.rideId,
      type: 'dropoff',
      lat: pair.dropoff[0],
      lng: pair.dropoff[1],
    });
    if (pickupIdx !== undefined) {
      pickupIdxForDropoff.set(dropIdx, pickupIdx);
    }
  }

  const m = nodes.length;
  if (m === 0) {
    return { orderedWaypoints: [], totalDistanceKm: 0 };
  }

  // For > 5 pickup/dropoff pairs (m > 10), fall back to O(m^2) Greedy
  // Nearest-Feasible-Next while strictly enforcing pickup-before-dropoff.
  if (m > 10) {
    const visited = Array<boolean>(m).fill(false);
    const ordered: PoolWaypointNode[] = [];
    let totalDistanceKm = 0;
    let curCoord: [number, number] = driverCoord;

    for (let step = 0; step < m; step++) {
      let bestIdx = -1;
      let bestDist = Number.POSITIVE_INFINITY;
      for (let j = 0; j < m; j++) {
        if (visited[j]) continue;
        const reqPickup = pickupIdxForDropoff.get(j);
        if (reqPickup !== undefined && !visited[reqPickup]) continue;
        const d = geofire.distanceBetween(curCoord, [nodes[j].lat, nodes[j].lng]);
        if (d < bestDist) {
          bestDist = d;
          bestIdx = j;
        }
      }
      if (bestIdx === -1) break;
      visited[bestIdx] = true;
      ordered.push(nodes[bestIdx]);
      totalDistanceKm += bestDist;
      curCoord = [nodes[bestIdx].lat, nodes[bestIdx].lng];
    }

    return { orderedWaypoints: ordered, totalDistanceKm };
  }

  const fromDriver = nodes.map((n) =>
    geofire.distanceBetween(driverCoord, [n.lat, n.lng])
  );
  const dist: number[][] = Array.from({ length: m }, (_, i) =>
    Array.from({ length: m }, (__, j) =>
      i === j
        ? 0
        : geofire.distanceBetween(
            [nodes[i].lat, nodes[i].lng],
            [nodes[j].lat, nodes[j].lng]
          )
    )
  );

  const fullMask = (1 << m) - 1;
  const dp: number[][] = Array.from({ length: 1 << m }, () =>
    Array(m).fill(Number.POSITIVE_INFINITY)
  );
  const parent: number[][] = Array.from({ length: 1 << m }, () =>
    Array(m).fill(-1)
  );

  for (let j = 0; j < m; j++) {
    if (pickupIdxForDropoff.has(j)) continue;
    dp[1 << j][j] = fromDriver[j];
  }

  for (let mask = 1; mask <= fullMask; mask++) {
    for (let last = 0; last < m; last++) {
      if ((mask & (1 << last)) === 0) continue;
      const curCost = dp[mask][last];
      if (!Number.isFinite(curCost)) continue;

      for (let next = 0; next < m; next++) {
        if ((mask & (1 << next)) !== 0) continue;
        const reqPickup = pickupIdxForDropoff.get(next);
        if (reqPickup !== undefined && (mask & (1 << reqPickup)) === 0) {
          continue;
        }
        const nextMask = mask | (1 << next);
        const candidate = curCost + dist[last][next];
        if (candidate < dp[nextMask][next]) {
          dp[nextMask][next] = candidate;
          parent[nextMask][next] = last;
        }
      }
    }
  }

  let bestTotal = Number.POSITIVE_INFINITY;
  let bestLast = 0;
  for (let last = 0; last < m; last++) {
    if (dp[fullMask][last] < bestTotal) {
      bestTotal = dp[fullMask][last];
      bestLast = last;
    }
  }

  const indices: number[] = [];
  let curMask = fullMask;
  let cur = bestLast;
  while (cur !== -1) {
    indices.push(cur);
    const prev = parent[curMask][cur];
    curMask &= ~(1 << cur);
    cur = prev;
  }

  return {
    orderedWaypoints: indices.reverse().map((i) => nodes[i]),
    totalDistanceKm: bestTotal,
  };
}
