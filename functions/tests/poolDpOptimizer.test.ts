import { describe, it, expect } from 'vitest';
import {
  computePoolLowerBoundKm,
  optimizePoolWaypoints,
} from '../src/utils/poolDpOptimizer';

describe('Pool DP Optimizer & Greedy Lower Bound', () => {
  it('prunes candidates whose triangular-inequality lower bound exceeds detour cap', () => {
    const lb = computePoolLowerBoundKm(
      [31.50, 74.30],
      [31.65, 74.45], // ~22 km detour
      [31.70, 74.50],
      [31.55, 74.35]
    );
    expect(lb).toBeGreaterThan(1.5);
  });

  it('enforces pickup-before-dropoff precedence and finds minimum distance order', () => {
    const res = optimizePoolWaypoints([31.50, 74.30], [
      {
        rideId: 'r1',
        pickup: [31.51, 74.31],
        dropoff: [31.56, 74.36],
      },
      {
        rideId: 'r2',
        pickup: [31.52, 74.32],
        dropoff: [31.58, 74.38],
      },
    ]);

    const seq = res.orderedWaypoints.map((w) => `${w.rideId}:${w.type}`);
    expect(seq.indexOf('r1:pickup')).toBeLessThan(seq.indexOf('r1:dropoff'));
    expect(seq.indexOf('r2:pickup')).toBeLessThan(seq.indexOf('r2:dropoff'));
    expect(seq).toEqual(['r1:pickup', 'r2:pickup', 'r1:dropoff', 'r2:dropoff']);
  });
});
