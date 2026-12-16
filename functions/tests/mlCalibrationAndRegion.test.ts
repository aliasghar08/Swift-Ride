import { describe, it, expect } from 'vitest';
import { computeCalibrationMultiplier } from '../src/scheduled/calibratePricingModel';

describe('Weekly ML Calibration Multiplier', () => {
  it('returns 1.0 when fewer than 25 samples exist', () => {
    expect(computeCalibrationMultiplier([1.1, 1.1, 1.1])).toBe(1.0);
  });

  it('computes trimmed median and clamps to [0.90, 1.12]', () => {
    const highRatios = Array.from({ length: 30 }, () => 1.35);
    expect(computeCalibrationMultiplier(highRatios)).toBe(1.12);

    const lowRatios = Array.from({ length: 30 }, () => 0.72);
    expect(computeCalibrationMultiplier(lowRatios)).toBe(0.90);

    const balanced = Array.from({ length: 30 }, () => 1.04);
    expect(computeCalibrationMultiplier(balanced)).toBe(1.04);
  });
});
