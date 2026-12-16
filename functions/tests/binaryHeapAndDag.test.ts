import { describe, it, expect } from 'vitest';
import { BinaryHeap } from '../src/utils/binaryHeap';
import { optimizePoolWaypoints } from '../src/utils/poolDpOptimizer';

describe('BinaryHeap & Greedy Pool Fallback', () => {
  it('selects top-K nearest items in ascending order via max-heap eviction', () => {
    const distances = [42, 7, 19, 3, 88, 12, 5, 31, 1, 27];
    const top3 = BinaryHeap.topK(distances, 3, (a, b) => a - b);
    expect(top3).toEqual([1, 3, 5]);
  });

  it('handles k = 0 and k >= length cleanly', () => {
    expect(BinaryHeap.topK([3, 1, 2], 0, (a, b) => a - b)).toEqual([]);
    expect(BinaryHeap.topK([3, 1, 2], 10, (a, b) => a - b)).toEqual([1, 2, 3]);
  });

  it('uses Greedy Nearest-Feasible-Next fallback for > 5 pairs (m > 10) while preserving precedence', () => {
    const pairs = Array.from({ length: 6 }, (_, i) => ({
      rideId: `r${i + 1}`,
      pickup: [31.5 + i * 0.005, 74.3 + i * 0.005] as [number, number],
      dropoff: [31.55 + i * 0.005, 74.35 + i * 0.005] as [number, number],
    }));

    const res = optimizePoolWaypoints([31.49, 74.29], pairs);
    expect(res.orderedWaypoints).toHaveLength(12);
    expect(res.totalDistanceKm).toBeGreaterThan(0);

    const seq = res.orderedWaypoints.map((w) => `${w.rideId}:${w.type}`);
    for (let i = 1; i <= 6; i++) {
      expect(seq.indexOf(`r${i}:pickup`)).toBeLessThan(
        seq.indexOf(`r${i}:dropoff`)
      );
    }
  });
});
