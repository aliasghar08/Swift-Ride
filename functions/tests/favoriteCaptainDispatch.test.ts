import { describe, expect, it } from 'vitest';
import { partitionPriorityFavoriteDrivers } from '../src/triggers/onRideCreated';

describe('Favorite Captain Priority Dispatch', () => {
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
});
