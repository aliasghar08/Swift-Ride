import { describe, it, expect, vi, afterEach } from 'vitest';

const { mockDb } = vi.hoisted(() => {
  const mockDb = {
    collection: vi.fn((name: string) => {
      if (name === 'users') {
        return {
          doc: vi.fn(() => ({
            get: vi.fn(async () => ({
              exists: true,
              data: () => ({ gender: 'male' }),
            })),
          })),
        };
      }
      if (name === 'rides') {
        return {
          doc: vi.fn(() => ({
            id: 'ride_fast_1',
            set: vi.fn(async () => {}),
          })),
        };
      }
      return {};
    }),
  };
  return { mockDb };
});

vi.mock('firebase-admin/firestore', () => ({
  FieldValue: { serverTimestamp: vi.fn(() => 'SERVER_TS') },
  Timestamp: {
    fromMillis: vi.fn((ms: number) => ({ toMillis: () => ms })),
    fromDate: vi.fn((d: Date) => ({ toMillis: () => d.getTime() })),
  },
}));

vi.mock('../src/config/firebase', () => ({
  db: mockDb,
}));

vi.mock('../src/middleware/auth', () => ({
  assertAuthenticated: vi.fn(async () => ({ uid: 'rider_1' })),
}));

vi.mock('firebase-functions/v2/https', () => {
  class HttpsError extends Error {
    code: string;
    constructor(code: string, message: string) {
      super(message);
      this.code = code;
    }
  }
  return {
    HttpsError,
    onCall: (_opts: unknown, handler: (req: unknown) => Promise<unknown>) => ({
      run: handler,
    }),
  };
});

vi.mock('firebase-functions/v2', () => ({
  logger: { info: vi.fn(), warn: vi.fn(), error: vi.fn() },
}));

import { requestRide } from '../src/modules/rides/requestRide';

describe('requestRide critical path (no blocking RTDB write)', () => {
  afterEach(() => {
    vi.clearAllMocks();
  });

  it('creates ride and returns trackingToken immediately without RTDB calls', async () => {
    const handler = (
      requestRide as unknown as {
        run: (req: unknown) => Promise<Record<string, unknown>>;
      }
    ).run;

    const result = await handler({
      auth: { uid: 'rider_1' },
      data: {
        pickup: {
          geopoint: { latitude: 31.2785, longitude: 72.3317 },
          geohash: 'tt75j6',
          address: 'Pickup',
        },
        dropoff: {
          geopoint: { latitude: 31.2985, longitude: 72.3517 },
          geohash: 'tt75j9',
          address: 'Dropoff',
        },
        offeredFare: 120,
        distanceKm: 3.5,
        durationMin: 10,
        vehicleType: 'bike',
      },
    });

    expect(result.success).toBe(true);
    expect(result.rideId).toBe('ride_fast_1');
    expect(typeof result.trackingToken).toBe('string');
  });
});
