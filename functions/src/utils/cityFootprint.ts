import * as geofire from 'geofire-common';

export interface CityFootprint {
  name: string;
  centerLat: number;
  centerLng: number;
  radarRadiusKm: number;
  dispatchTier1Km: number;
  dispatchTier2Km: number;
}

export const PAKISTAN_CITY_FOOTPRINTS: CityFootprint[] = [
  { name: 'Lahore', centerLat: 31.5204, centerLng: 74.3587, radarRadiusKm: 26, dispatchTier1Km: 5.0, dispatchTier2Km: 8.5 },
  { name: 'Karachi', centerLat: 24.8607, centerLng: 67.0011, radarRadiusKm: 32, dispatchTier1Km: 5.0, dispatchTier2Km: 8.5 },
  { name: 'Islamabad', centerLat: 33.6844, centerLng: 73.0479, radarRadiusKm: 22, dispatchTier1Km: 5.0, dispatchTier2Km: 8.0 },
  { name: 'Rawalpindi', centerLat: 33.5651, centerLng: 73.0169, radarRadiusKm: 16, dispatchTier1Km: 5.0, dispatchTier2Km: 7.0 },
  { name: 'Faisalabad', centerLat: 31.4504, centerLng: 73.1350, radarRadiusKm: 16, dispatchTier1Km: 5.0, dispatchTier2Km: 7.0 },
  { name: 'Multan', centerLat: 30.1575, centerLng: 71.5249, radarRadiusKm: 16, dispatchTier1Km: 5.0, dispatchTier2Km: 7.0 },
  { name: 'Peshawar', centerLat: 34.0151, centerLng: 71.5249, radarRadiusKm: 16, dispatchTier1Km: 5.0, dispatchTier2Km: 7.0 },
  { name: 'Gujranwala', centerLat: 32.1877, centerLng: 74.1945, radarRadiusKm: 16, dispatchTier1Km: 5.0, dispatchTier2Km: 7.0 },
  { name: 'Jhang', centerLat: 31.2681, centerLng: 72.3181, radarRadiusKm: 8, dispatchTier1Km: 4.0, dispatchTier2Km: 6.0 },
  { name: 'Sargodha', centerLat: 32.0740, centerLng: 72.6861, radarRadiusKm: 8, dispatchTier1Km: 4.0, dispatchTier2Km: 6.0 },
  { name: 'Sialkot', centerLat: 32.4945, centerLng: 74.5229, radarRadiusKm: 8, dispatchTier1Km: 4.0, dispatchTier2Km: 6.0 },
  { name: 'Bahawalpur', centerLat: 29.3544, centerLng: 71.6911, radarRadiusKm: 8, dispatchTier1Km: 4.0, dispatchTier2Km: 6.0 },
  { name: 'Toba Tek Singh', centerLat: 30.9709, centerLng: 72.4826, radarRadiusKm: 8, dispatchTier1Km: 4.0, dispatchTier2Km: 6.0 },
  { name: 'Chiniot', centerLat: 31.7200, centerLng: 72.9789, radarRadiusKm: 8, dispatchTier1Km: 4.0, dispatchTier2Km: 6.0 },
];

export const DEFAULT_CITY_FOOTPRINT: CityFootprint = {
  name: 'Regional Area',
  centerLat: 31.2681,
  centerLng: 72.3181,
  radarRadiusKm: 10,
  dispatchTier1Km: 5.0,
  dispatchTier2Km: 7.5,
};

/**
 * Resolves the active CityFootprint from live GPS coordinates.
 * Preserves calibrated Pakistani city footprints and falls back to Jhang when
 * coordinates are invalid/zero, while building a standard 5km -> 8km metro
 * dispatch footprint around any coordinate worldwide.
 */
export function resolveCityFootprint(lat: number, lng: number, cityName?: string): CityFootprint {
  if (!Number.isFinite(lat) || !Number.isFinite(lng) || (lat === 0 && lng === 0)) {
    return DEFAULT_CITY_FOOTPRINT;
  }

  let bestCity: CityFootprint | null = null;
  let bestDistKm = Infinity;

  for (const city of PAKISTAN_CITY_FOOTPRINTS) {
    const distKm = geofire.distanceBetween([lat, lng], [city.centerLat, city.centerLng]);
    const matchThresholdKm = Math.max(city.radarRadiusKm, 12);
    if (distKm <= matchThresholdKm && distKm < bestDistKm) {
      bestDistKm = distKm;
      bestCity = city;
    }
  }

  if (bestCity) return bestCity;

  return {
    name: cityName?.trim() || 'Metro Area',
    centerLat: lat,
    centerLng: lng,
    radarRadiusKm: 15.0,
    dispatchTier1Km: 5.0,
    dispatchTier2Km: 8.0,
  };
}
