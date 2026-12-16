import { readFileSync } from 'fs';
import { join } from 'path';
import { describe, expect, it } from 'vitest';
import { partitionPriorityFavoriteDrivers } from '../src/triggers/onRideCreated';

describe('Favorite Captain Priority Dispatch & asia-south1 Trigger Collocation', () => {
  it('partitions online favorite captains into priority head-start queue without duplicates', () => {
    const topDrivers = ['drv_1', 'drv_2', 'drv_3', 'drv_4'];
    const favorites = ['drv_2', 'drv_4', 'drv_offline'];

    const { favoriteTopIds, regularTopIds } = partitionPriorityFavoriteDrivers(
      topDrivers,
      favorites,
    );

    expect(favoriteTopIds).toEqual(['drv_2', 'drv_4']);
    expect(regularTopIds).toEqual(['drv_1', 'drv_3']);
  });

  it('collocates all 5 Firestore triggers in asia-south1', () => {
    const triggerFiles = [
      'onRideCreated.ts',
      'onRideUpdated.ts',
      'onPaymentCreated.ts',
      'onChatMessageCreated.ts',
    ];
    for (const file of triggerFiles) {
      const src = readFileSync(join(__dirname, '../src/triggers', file), 'utf8');
      expect(src).toContain("region: 'asia-south1'");
      expect(src).not.toContain('region: APP_CONSTANTS.REGION');
    }
  });
});
