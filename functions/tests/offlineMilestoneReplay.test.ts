import { describe, it, expect } from 'vitest';
import { checkMilestoneIdempotency } from '../src/modules/rides/updateRideStatus';

describe('Offline Milestone Idempotent Replay', () => {
  it('returns alreadySynced when operationId was already processed', () => {
    const res = checkMilestoneIdempotency({
      currentStatus: 'IN_PROGRESS',
      targetAction: 'IN_PROGRESS',
      operationId: 'ride1_IN_PROGRESS_-1',
      processedOperationIds: ['ride1_DRIVER_ARRIVED_-1', 'ride1_IN_PROGRESS_-1'],
      pin: '4829',
      ridePin: '4829',
    });
    expect(res.alreadySynced).toBe(true);
  });

  it('treats replayed DRIVER_ARRIVED as alreadySynced when ride is already IN_PROGRESS', () => {
    const res = checkMilestoneIdempotency({
      currentStatus: 'IN_PROGRESS',
      targetAction: 'DRIVER_ARRIVED',
      operationId: 'ride1_DRIVER_ARRIVED_-1',
      processedOperationIds: [],
    });
    expect(res.alreadySynced).toBe(true);
  });

  it('does not bypass IN_PROGRESS when PIN is wrong', () => {
    const res = checkMilestoneIdempotency({
      currentStatus: 'IN_PROGRESS',
      targetAction: 'IN_PROGRESS',
      pin: '0000',
      ridePin: '4829',
      processedOperationIds: [],
    });
    expect(res.alreadySynced).toBe(false);
  });
});
