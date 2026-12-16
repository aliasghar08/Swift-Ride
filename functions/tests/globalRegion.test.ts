import { describe, expect, it } from 'vitest';
import {
  FALLBACK_REGION,
  resolveRegionFromCoordinates,
  resolveRegionFromIso,
} from '../src/utils/globalRegion';
import { resolveCityFootprint } from '../src/utils/cityFootprint';

describe('globalRegion & global cityFootprint', () => {
  it('resolves PK, AE, SA, GB, US, IN from coordinates and falls back to PK', () => {
    expect(resolveRegionFromCoordinates(31.2785, 72.3317).isoCode).toBe('PK');
    expect(resolveRegionFromCoordinates(25.2048, 55.2708).isoCode).toBe('AE');
    expect(resolveRegionFromCoordinates(24.7136, 46.6753).isoCode).toBe('SA');
    expect(resolveRegionFromCoordinates(51.5074, -0.1278).isoCode).toBe('GB');
    expect(resolveRegionFromCoordinates(40.7128, -74.0060).isoCode).toBe('US');
    expect(resolveRegionFromCoordinates(28.6139, 77.2090).isoCode).toBe('IN');

    // Invalid / mid-ocean coordinates fall back to Pakistan
    expect(resolveRegionFromCoordinates(0, 0).isoCode).toBe(FALLBACK_REGION.isoCode);
    expect(resolveRegionFromIso('pk')?.currencyCode).toBe('PKR');
  });

  it('preserves Pakistani footprints and builds 5km -> 8km metro footprint globally', () => {
    const lahore = resolveCityFootprint(31.5204, 74.3587);
    expect(lahore.name, 'Lahore');

    const dubai = resolveCityFootprint(25.2048, 55.2708, 'Dubai');
    expect(dubai.name, 'Dubai');
    expect(dubai.dispatchTier1Km).toBe(5.0);
    expect(dubai.dispatchTier2Km).toBe(8.0);
    expect(dubai.radarRadiusKm).toBe(15.0);

    const zeroFallback = resolveCityFootprint(0, 0);
    expect(zeroFallback.centerLat).toBe(31.2681);
  });
});
