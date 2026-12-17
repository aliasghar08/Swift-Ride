import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';

const { mockState, mockDb, mockRtdb } = vi.hoisted(() => {
  const mockState = {
    rideData: {} as Record<string, unknown>,
    driverData: {} as Record<string, unknown>,
    existingOffers: [] as Array<{ id: string; ref: unknown; data: () => Record<string, unknown> }>,
    rtdbHang: false,
    pushHang: false,
  };

  const mockRunTransaction = vi.fn(async (fn: (tx: unknown) => Promise<void>) => {
    const tx = {
      get: vi.fn(async () => ({
        exists: true,
        data: () => mockState.rideData,
      })),
      update: vi.fn((_ref: unknown, patch: Record<string, unknown>) => {
        mockState.rideData = { ...mockState.rideData, ...patch };
      }),
      set: vi.fn(),
    };
    await fn(tx);
  });

  const mockBatch = {
    update: vi.fn(),
    commit: vi.fn(async () => {}),
  };

  const mockDb = {
    collection: vi.fn((name: string) => {
      if (name === 'rides') {
        return {
          doc: vi.fn((id: string) => ({
            id,
            get: vi.fn(async () => ({
              exists: true,
              data: () => mockState.rideData,
            })),
          })),
        };
      }
      if (name === 'drivers') {
        return {
          doc: vi.fn((id: string) => ({
            id,
            get: vi.fn(async () => ({
              exists: true,
              data: () => mockState.driverData,
            })),
          })),
        };
      }
      if (name === 'ride_offers') {
        return {
          doc: vi.fn(() => ({ id: 'offer_new_1' })),
          where: vi.fn(() => ({
            where: vi.fn(() => ({
              where: vi.fn(() => ({
                limit: vi.fn(() => ({
                  get: vi.fn(async () => ({
                    empty: mockState.existingOffers.length === 0,
                    docs: mockState.existingOffers,
                  })),
                })),
              })),
              get: vi.fn(async () => ({ empty: true, forEach: vi.fn() })),
            })),
          })),
        };
      }
      return {};
    }),
    runTransaction: mockRunTransaction,
    batch: vi.fn(() => mockBatch),
  };

  const mockRtdb = {
    ref: vi.fn(() => ({
      set: vi.fn(() => (mockState.rtdbHang ? new Promise(() => {}) : Promise.resolve())),
      update: vi.fn(() => (mockState.rtdbHang ? new Promise(() => {}) : Promise.resolve())),
    })),
  };

  return { mockState, mockDb, mockRtdb };
});

vi.mock('firebase-admin/firestore', () => ({
  FieldValue: {
    serverTimestamp: vi.fn(() => 'SERVER_TS'),
  },
}));

vi.mock('../src/config/firebase', () => ({
  db: mockDb,
  rtdb: mockRtdb,
}));

vi.mock('../src/middleware/auth', () => ({
  assertRole: vi.fn(async () => ({ uid: 'driver_1', role: 'driver' })),
}));

vi.mock('../src/modules/drivers/activeVehicleHelper', () => ({
  resolveOrMigrateActiveVehicle: vi.fn(async () => ({
    vehicleId: 'legacy_JGB292',
    driverRootFields: {
      activeVehicleId: 'legacy_JGB292',
      vehicleMake: 'Honda',
      vehicleModel: 'CD 70',
      vehiclePlate: 'JGB-292',
      vehicleColor: 'Red',
    },
  })),
}));

vi.mock('../src/modules/notifications', () => ({
  sendPushToUser: vi.fn(() =>
    mockState.pushHang ? new Promise(() => {}) : Promise.resolve()
  ),
}));

vi.mock('firebase-functions/v2/https', () => {
  class HttpsError extends Error {
    code: string;
    details?: unknown;
    constructor(code: string, message: string, details?: unknown) {
      super(message);
      this.code = code;
      this.details = details;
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
  logger: {
    info: vi.fn(),
    warn: vi.fn(),
    error: vi.fn(),
  },
}));

import { submitOffer } from '../src/modules/rides/submitOffer';

describe('submitOffer timeout & idempotency resilience', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    mockState.rtdbHang = false;
    mockState.pushHang = false;
    mockState.existingOffers = [];
    mockState.driverData = {
      name: 'Captain Test',
      cnicVerified: true,
      cnicStatus: 'verified',
      verificationStatus: 'verified',
      isVerified: true,
      activeVehicleId: 'legacy_JGB292',
      vehicleMake: 'Honda',
      vehicleModel: 'CD 70',
      vehiclePlate: 'JGB-292',
      rating: 4.9,
    };
    mockState.rideData = {
      status: 'REQUESTED',
      riderId: 'rider_1',
      offeredFare: 110,
      driverId: null,
    };
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
  });

  it('completes ACCEPTED even when RTDB and FCM hang indefinitely (bounded 3.5s)', async () => {
    mockState.rtdbHang = true;
    mockState.pushHang = true;

    const handler = (submitOffer as unknown as { run: (req: unknown) => Promise<Record<string, unknown>> }).run;
    const promise = handler({
      auth: { uid: 'driver_1', token: { role: 'driver' } },
      data: { rideId: 'ride_hang_1', counterFare: 110, offeredFare: 110 },
    });

    await vi.advanceTimersByTimeAsync(4000);
    const result = await promise;

    expect(result.success).toBe(true);
    expect(result.status).toBe('ACCEPTED');
    expect(result.rideId).toBe('ride_hang_1');
  });

  it('returns idempotent ACCEPTED when ride is already ACCEPTED by the same driver', async () => {
    mockState.rideData = {
      status: 'ACCEPTED',
      riderId: 'rider_1',
      offeredFare: 110,
      acceptedFare: 110,
      driverId: 'driver_1',
    };

    const handler = (submitOffer as unknown as { run: (req: unknown) => Promise<Record<string, unknown>> }).run;
    const result = await handler({
      auth: { uid: 'driver_1', token: { role: 'driver' } },
      data: { rideId: 'ride_retry_1', counterFare: 110, offeredFare: 110 },
    });

    expect(result.success).toBe(true);
    expect(result.status).toBe('ACCEPTED');
    expect(result.idempotentRetry).toBe(true);
    expect(result.acceptedFare).toBe(110);
  });
});
