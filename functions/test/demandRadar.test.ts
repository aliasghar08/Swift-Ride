import { describe, it, expect } from 'vitest';
import { resolveCityFootprint } from '../src/utils/cityFootprint';
import { classifyCompetitionLevel } from '../src/modules/analytics/demandHeatmap';

describe('Position Radar CityFootprint & Competition', () => {
  it('resolves Lahore (26km), Islamabad (22km), and Jhang (8km)', () => {
    expect(resolveCityFootprint(31.5204, 74.3587).radarRadiusKm).toBe(26);
    expect(resolveCityFootprint(33.6844, 73.0479).radarRadiusKm).toBe(22);
    expect(resolveCityFootprint(31.2681, 72.3181).radarRadiusKm).toBe(8);
  });

  it('classifies competition levels LOW, MODERATE, and HIGH', () => {
    expect(classifyCompetitionLevel(9, 2).competitionLevel).toBe('LOW');
    expect(classifyCompetitionLevel(4, 4).competitionLevel).toBe('MODERATE');
    expect(classifyCompetitionLevel(2, 10).competitionLevel).toBe('HIGH');
  });
});
