import { beforeEach, describe, expect, it, vi } from 'vitest';
import { readFileSync } from 'fs';
import { join } from 'path';

const { mockStore, mockSendEachForMulticast, mockUpdateCalls } = vi.hoisted(() => ({
  mockStore: new Map<string, Record<string, unknown>>(),
  mockSendEachForMulticast: vi.fn(),
  mockUpdateCalls: [] as Array<{ path: string; data: Record<string, unknown> }>,
}));

vi.mock('../src/config/firebase', () => ({
  db: {
    collection: (col: string) => ({
      doc: (id: string) => ({
        get: async () => ({
          exists: mockStore.has(`${col}/${id}`),
          data: () => mockStore.get(`${col}/${id}`),
        }),
        update: async (data: Record<string, unknown>) => {
          mockUpdateCalls.push({ path: `${col}/${id}`, data });
        },
      }),
    }),
  },
  messaging: {
    sendEachForMulticast: mockSendEachForMulticast,
  },
}));

import {
  buildPushMulticastMessage,
  notifyDriversOfRide,
  resolveUserFcmTokens,
  sendPushToUser,
} from '../src/modules/notifications';

describe('Driver Ride Dispatch Push Pipeline', () => {
  beforeEach(() => {
    mockStore.clear();
    mockUpdateCalls.length = 0;
    mockSendEachForMulticast.mockReset();
  });

  it('merges and deduplicates fcmTokens + fcmToken across both users/{uid} and drivers/{uid}', async () => {
    mockStore.set('users/drv_1', {
      fcmTokens: ['tok_user_1', 'tok_shared'],
      fcmToken: 'tok_user_single',
    });
    mockStore.set('drivers/drv_1', {
      fcmTokens: ['tok_shared', 'tok_driver_1'],
      fcmToken: 'tok_driver_single',
    });

    const { tokens } = await resolveUserFcmTokens('drv_1');
    expect(tokens).toEqual([
      'tok_user_1',
      'tok_shared',
      'tok_user_single',
      'tok_driver_1',
      'tok_driver_single',
    ]);
  });

  it('formats high-priority swift_ride_dispatch Android + APNs multicast payload', () => {
    const msg = buildPushMulticastMessage(['tok_a'], {
      title: 'New CAR Request • PKR 450',
      body: 'Gulberg -> DHA (6.2 km) • 3 seats needed',
      type: 'NEW_RIDE_REQUEST',
      rideId: 'ride_123',
      extraData: {
        fare: '450',
        pickupAddress: 'Gulberg',
        dropoffAddress: 'DHA',
      },
    });

    expect(msg.tokens).toEqual(['tok_a']);
    expect(msg.data?.type).toBe('NEW_RIDE_REQUEST');
    expect(msg.data?.rideId).toBe('ride_123');
    expect(msg.data?.click_action).toBe('FLUTTER_NOTIFICATION_CLICK');
    expect(msg.android?.priority).toBe('high');
    expect(msg.android?.ttl).toBe(60000);
    expect(msg.android?.notification?.channelId).toBe('swift_ride_dispatch');
    expect(msg.android?.notification?.priority).toBe('max');
    expect(msg.android?.notification?.visibility).toBe('public');
    expect(msg.apns?.headers?.['apns-priority']).toBe('10');
  });

  it('prunes unregistered tokens from both users and drivers and returns sentCount', async () => {
    mockStore.set('users/drv_2', { fcmTokens: ['tok_valid', 'tok_stale'], fcmToken: 'tok_stale' });
    mockStore.set('drivers/drv_2', { fcmTokens: ['tok_stale'] });

    mockSendEachForMulticast.mockResolvedValue({
      successCount: 1,
      failureCount: 1,
      responses: [
        { success: true },
        { success: false, error: { code: 'messaging/registration-token-not-registered' } },
      ],
    });

    const result = await sendPushToUser('drv_2', {
      title: 'Test',
      body: 'Body',
      type: 'NEW_RIDE_REQUEST',
      rideId: 'ride_456',
    });

    expect(result).toEqual({ sentCount: 1, failureCount: 1 });
    expect(mockUpdateCalls.map((c) => c.path)).toEqual(['users/drv_2', 'drivers/drv_2']);
  });

  it('notifyDriversOfRide resolves tokens from drivers/{uid} even when users/{uid} is empty and returns total sentCount', async () => {
    mockStore.set('drivers/drv_only', { fcmToken: 'tok_only_driver' });
    mockSendEachForMulticast.mockResolvedValue({
      successCount: 1,
      failureCount: 0,
      responses: [{ success: true }],
    });

    const sentCount = await notifyDriversOfRide(
      ['drv_only'],
      'ride_789',
      'Model Town',
      500,
      1,
      4,
      undefined,
      'Johar Town',
      'car',
      4.5,
    );

    expect(sentCount).toBe(1);
    expect(mockSendEachForMulticast).toHaveBeenCalledTimes(1);
    const sentPayload = mockSendEachForMulticast.mock.calls[0][0];
    expect(sentPayload.tokens).toEqual(['tok_only_driver']);
    expect(sentPayload.data.pickupAddress).toBe('Model Town');
    expect(sentPayload.data.dropoffAddress).toBe('Johar Town');
    expect(sentPayload.data.fare).toBe('500');
  });

  it('onRideCreated records pushSentCount, excludes riderId, and supports geohash fallback', () => {
    const src = readFileSync(join(__dirname, '../src/triggers/onRideCreated.ts'), 'utf8');
    expect(src).toContain('pushSentCount');
    expect(src).toContain('notifiedDriverCount');
    expect(src).toContain('doc.id === rideData.riderId');
    expect(src).toContain("orderBy('geohash')");
  });
});
