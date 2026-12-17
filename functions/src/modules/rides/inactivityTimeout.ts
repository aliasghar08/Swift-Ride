export const DEFAULT_INACTIVITY_TIMEOUT_SEC = 180;
export const HARD_MAX_RIDE_LIFETIME_MS = 15 * 60 * 1000;

export function parseTimestampMillis(raw: unknown): number | null {
  if (raw == null) return null;
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    return raw;
  }
  if (raw instanceof Date) {
    return raw.getTime();
  }
  if (typeof (raw as { toMillis?: () => number }).toMillis === 'function') {
    return (raw as { toMillis: () => number }).toMillis();
  }
  if (typeof raw === 'string') {
    const parsed = Date.parse(raw);
    return Number.isFinite(parsed) ? parsed : null;
  }
  if (typeof raw === 'object' && '_seconds' in (raw as Record<string, unknown>)) {
    const sec = Number((raw as { _seconds?: unknown })._seconds);
    if (Number.isFinite(sec)) return sec * 1000;
  }
  return null;
}

export function computeNextExpiresAtMs(params: {
  nowMs?: number;
  inactivityTimeoutSec?: number;
  maxExpiresAtMs: number;
}): number {
  const nowMs = params.nowMs ?? Date.now();
  const leaseSec =
    params.inactivityTimeoutSec && params.inactivityTimeoutSec > 0
      ? params.inactivityTimeoutSec
      : DEFAULT_INACTIVITY_TIMEOUT_SEC;
  return Math.min(nowMs + leaseSec * 1000, params.maxExpiresAtMs);
}

/**
 * Activity-lease expiration check for REQUESTED rides.
 *
 * - Always expires at [maxExpiresAt] (hard 15-minute ceiling).
 * - Never expires while [hasPendingOffers] is true before [maxExpiresAt].
 * - Otherwise stays alive for [inactivityTimeoutSec] (default 180s) after the
 *   most recent Passenger or Driver activity, or until [expiresAt], whichever is later.
 */
export function shouldExpireRide(
  ride: Record<string, unknown>,
  hasPendingOffers: boolean,
  nowMs: number = Date.now()
): boolean {
  const createdAtMs = parseTimestampMillis(ride.createdAt) ?? nowMs;
  const maxExpiresAtMs =
    parseTimestampMillis(ride.maxExpiresAt) ??
    createdAtMs + HARD_MAX_RIDE_LIFETIME_MS;

  if (nowMs >= maxExpiresAtMs) {
    return true;
  }

  if (hasPendingOffers) {
    return false;
  }

  const rawLeaseSec = Number(ride.inactivityTimeoutSec ?? ride.ttlSeconds);
  const leaseSec =
    Number.isFinite(rawLeaseSec) && rawLeaseSec > 0
      ? rawLeaseSec
      : DEFAULT_INACTIVITY_TIMEOUT_SEC;

  const lastPassengerMs =
    parseTimestampMillis(ride.lastPassengerActivityAt) ?? createdAtMs;
  const lastDriverMs = parseTimestampMillis(ride.lastDriverActivityAt) ?? 0;
  const latestActivityMs = Math.max(lastPassengerMs, lastDriverMs);

  const activityDeadlineMs = latestActivityMs + leaseSec * 1000;
  const explicitExpiresMs = parseTimestampMillis(ride.expiresAt) ?? 0;
  const effectiveDeadlineMs = Math.min(
    Math.max(activityDeadlineMs, explicitExpiresMs),
    maxExpiresAtMs
  );

  return nowMs >= effectiveDeadlineMs;
}
