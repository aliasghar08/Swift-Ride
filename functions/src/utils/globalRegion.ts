export interface GeoBoundingBox {
  minLat: number;
  maxLat: number;
  minLng: number;
  maxLng: number;
}

export interface GlobalRegionConfig {
  isoCode: string;
  name: string;
  dialCode: string;
  currencyCode: string;
  currencySymbol: string;
  pkrConversionRate: number;
  fareRoundStep: number;
  boundingBoxes: GeoBoundingBox[];
  timezones: string[];
}

export const FALLBACK_REGION: GlobalRegionConfig = {
  isoCode: 'PK',
  name: 'Pakistan',
  dialCode: '+92',
  currencyCode: 'PKR',
  currencySymbol: 'PKR',
  pkrConversionRate: 1.0,
  fareRoundStep: 10,
  boundingBoxes: [
    { minLat: 23.6, maxLat: 37.1, minLng: 60.8, maxLng: 75.4 },
    { minLat: 34.5, maxLat: 37.1, minLng: 74.0, maxLng: 77.6 },
  ],
  timezones: ['Asia/Karachi'],
};

export const GLOBAL_REGIONS: GlobalRegionConfig[] = [
  FALLBACK_REGION,
  {
    isoCode: 'AE',
    name: 'United Arab Emirates',
    dialCode: '+971',
    currencyCode: 'AED',
    currencySymbol: 'AED',
    pkrConversionRate: 0.0132,
    fareRoundStep: 1,
    boundingBoxes: [{ minLat: 22.6, maxLat: 26.1, minLng: 51.5, maxLng: 56.4 }],
    timezones: ['Asia/Dubai'],
  },
  {
    isoCode: 'SA',
    name: 'Saudi Arabia',
    dialCode: '+966',
    currencyCode: 'SAR',
    currencySymbol: 'SAR',
    pkrConversionRate: 0.0135,
    fareRoundStep: 1,
    boundingBoxes: [{ minLat: 16.3, maxLat: 32.2, minLng: 34.5, maxLng: 55.7 }],
    timezones: ['Asia/Riyadh'],
  },
  {
    isoCode: 'GB',
    name: 'United Kingdom',
    dialCode: '+44',
    currencyCode: 'GBP',
    currencySymbol: '£',
    pkrConversionRate: 0.00285,
    fareRoundStep: 1,
    boundingBoxes: [{ minLat: 49.9, maxLat: 60.9, minLng: -8.6, maxLng: 1.8 }],
    timezones: ['Europe/London'],
  },
  {
    isoCode: 'US',
    name: 'United States',
    dialCode: '+1',
    currencyCode: 'USD',
    currencySymbol: '$',
    pkrConversionRate: 0.0036,
    fareRoundStep: 1,
    boundingBoxes: [{ minLat: 24.5, maxLat: 49.4, minLng: -125.0, maxLng: -66.9 }],
    timezones: [
      'America/New_York',
      'America/Chicago',
      'America/Denver',
      'America/Los_Angeles',
    ],
  },
  {
    isoCode: 'IN',
    name: 'India',
    dialCode: '+91',
    currencyCode: 'INR',
    currencySymbol: '₹',
    pkrConversionRate: 0.30,
    fareRoundStep: 5,
    boundingBoxes: [{ minLat: 6.7, maxLat: 35.5, minLng: 68.1, maxLng: 97.4 }],
    timezones: ['Asia/Kolkata', 'Asia/Calcutta'],
  },
];

export function resolveRegionFromCoordinates(
  lat: number,
  lng: number
): GlobalRegionConfig {
  if (!Number.isFinite(lat) || !Number.isFinite(lng) || (lat === 0 && lng === 0)) {
    return FALLBACK_REGION;
  }
  for (const region of GLOBAL_REGIONS) {
    for (const box of region.boundingBoxes) {
      if (
        lat >= box.minLat &&
        lat <= box.maxLat &&
        lng >= box.minLng &&
        lng <= box.maxLng
      ) {
        return region;
      }
    }
  }
  return FALLBACK_REGION;
}

export function resolveRegionFromIso(iso?: string | null): GlobalRegionConfig | null {
  const clean = iso?.trim().toUpperCase();
  if (!clean) return null;
  return GLOBAL_REGIONS.find((r) => r.isoCode === clean) ?? null;
}

export function isPakistanCoordinates(lat: number, lng: number): boolean {
  return resolveRegionFromCoordinates(lat, lng).isoCode === 'PK';
}
