import { describe, it, expect } from 'vitest';
import {
  DEFAULT_INACTIVITY_TIMEOUT_SEC,
  HARD_MAX_RIDE_LIFETIME_MS,
  computeNextExpiresAtMs,
  shouldExpireRide,
} from '../src/modules/rides/inactivityTimeout';

describe('inactivityTimeout (180s lease / 15m hard ceiling)', () => {
  const t0 = 1_700_000_000_000;

  it('stays alive while either passenger or driver was active within 180s', () => {
    const ride = {
      createdAt: t0,
      inactivityTimeoutSec: DEFAULT_INACTIVITY_TIMEOUT_SEC,
      lastPassengerActivityAt: t0,
      lastDriverActivityAt: t0 + 120_000,
      expiresAt: t0 + 180_000,
      maxExpiresAt: t0 + HARD_MAX_RIDE_LIFETIME_MS,
    };

    // 250s after creation, but only 130s after driver activity (< 180s)
    expect(shouldExpireRide(ride, false, t0 + 250_000)).toBe(false);
  });

  it('stays alive when pending offers exist before 15m hard ceiling', () => {
    const ride = {
      createdAt: t0,
      inactivityTimeoutSec: 180,
      lastPassengerActivityAt: t0,
      lastDriverActivityAt: t0,
      expiresAt: t0 + 180_000,
      maxExpiresAt: t0 + HARD_MAX_RIDE_LIFETIME_MS,
    };

    expect(shouldExpireRide(ride, true, t0 + 600_000)).toBe(false);
  });

  it('expires when both sides are inactive past 180s with no pending offers', () => {
    const ride = {
      createdAt: t0,
      inactivityTimeoutSec: 180,
      lastPassengerActivityAt: t0,
      lastDriverActivityAt: t0 + 30_000,
      expiresAt: t0 + 180_000,
      maxExpiresAt: t0 + HARD_MAX_RIDE_LIFETIME_MS,
    };

    expect(shouldExpireRide(ride, false, t0 + 220_000)).toBe(true);
  });

  it('always expires at maxExpiresAt (15 min) even with pending offers', () => {
    const ride = {
      createdAt: t0,
      inactivityTimeoutSec: 180,
      lastPassengerActivityAt: t0 + 850_000,
      maxExpiresAt: t0 + HARD_MAX_RIDE_LIFETIME_MS,
    };

    expect(shouldExpireRide(ride, true, t0 + HARD_MAX_RIDE_LIFETIME_MS)).toBe(true);
  });

  it('clamps computeNextExpiresAtMs to maxExpiresAtMs', () => {
    const maxExpiresAtMs = t0 + 900_000;
    expect(
      computeNextExpiresAtMs({
        nowMs: t0 + 850_000,
        inactivityTimeoutSec: 180,
        maxExpiresAtMs,
      })
    ).toBe(maxExpiresAtMs);
  });
});
