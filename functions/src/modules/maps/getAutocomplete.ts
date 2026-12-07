import { onCall } from 'firebase-functions/v2/https';
import { defineSecret } from 'firebase-functions/params';
import { APP_CONSTANTS } from '../../config/constants';
import { assertHasToken } from '../../middleware/auth';
import { validateInput, LatLngSchema } from '../../middleware/validation';
import { buildPrecisePropertyAddress } from './reverseGeocode';
import { z } from 'zod';

const mapsKey = defineSecret('GOOGLE_MAPS_SERVER_KEY');

const AutocompleteSchema = z.object({
  query: z.string().min(1).max(100),
  location: LatLngSchema.optional(),
  sessionToken: z.string().min(8).max(64).optional(),
  currentCity: z.string().max(50).optional(),
  currentArea: z.string().max(80).optional(),
});

// Major Pakistani cities with center coordinates
const PAKISTAN_CITIES: Record<string, { lat: number; lng: number }> = {
  'toba tek singh': { lat: 30.9747, lng: 72.4828 },
  jhang: { lat: 31.2681, lng: 72.3181 },
  sargodha: { lat: 32.0836, lng: 72.6711 },
  faisalabad: { lat: 31.4504, lng: 73.1350 },
  lahore: { lat: 31.5497, lng: 74.3436 },
  islamabad: { lat: 33.6844, lng: 73.0479 },
  rawalpindi: { lat: 33.5651, lng: 73.0169 },
  karachi: { lat: 24.8607, lng: 67.0011 },
  multan: { lat: 30.1575, lng: 71.5249 },
  peshawar: { lat: 34.0151, lng: 71.5249 },
  quetta: { lat: 30.1798, lng: 66.9750 },
  gujranwala: { lat: 32.1877, lng: 74.1945 },
  sialkot: { lat: 32.4945, lng: 74.5229 },
  bahawalpur: { lat: 29.3544, lng: 71.6911 },
  sukkur: { lat: 27.7052, lng: 68.8574 },
  hyderabad: { lat: 25.3960, lng: 68.3578 },
  chiniot: { lat: 31.7200, lng: 72.9789 },
  bhakkar: { lat: 31.6253, lng: 71.0657 },
  mianwali: { lat: 32.5839, lng: 71.5370 },
  khushab: { lat: 32.2955, lng: 72.3503 },
  rajanpur: { lat: 29.1035, lng: 70.3250 },
  okara: { lat: 30.8080, lng: 73.4458 },
  sahiwal: { lat: 30.6682, lng: 73.1114 },
  sheikhupura: { lat: 31.7131, lng: 73.9783 },
  kasur: { lat: 31.1179, lng: 74.4461 },
  jhelum: { lat: 32.9405, lng: 73.7276 },
  attock: { lat: 33.7660, lng: 72.3609 },
  chakwal: { lat: 32.9328, lng: 72.8630 },
  mardan: { lat: 34.1989, lng: 72.0404 },
  abbottabad: { lat: 34.1688, lng: 73.2215 },
  murree: { lat: 33.9070, lng: 73.3943 },
  gilgit: { lat: 35.9221, lng: 74.3087 },
  skardu: { lat: 35.2971, lng: 75.6333 },
};

function cleanDisplayAddress(text: string): string {
  if (!text) return '';
  let cleaned = text;
  // 1. Strip leading Plus Code tokens (e.g. ^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,4},?\s*)
  cleaned = cleaned.replace(/^[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,4},?\s*/i, '');
  // 2. Collapse Satellite Town Block <X> Satellite Town
  cleaned = cleaned.replace(/Satellite Town\s+Block\s+([A-Za-z0-9]+)\s+Satellite Town/gi, 'Satellite Town Block $1');
  cleaned = cleaned.replace(/Satellite\s+Block\s+([A-Za-z0-9]+)\s+Town/gi, 'Satellite Town Block $1');
  // 3. Inverted or repeated block patterns like "W Block Block W" -> "Block W"
  cleaned = cleaned.replace(/\b([A-Za-z0-9]+)\s+Block\s+Block\s+\1\b/gi, 'Block $1');
  // 4. Repeated block e.g. Block W Block W -> Block W
  cleaned = cleaned.replace(/\bBlock\s+([A-Za-z0-9]+)\s+Block\s+\1\b/gi, 'Block $1');
  // 5. Collapse generic [Area] Block <X> [Area] (e.g. "Gulberg Block A Gulberg" -> "Gulberg Block A")
  cleaned = cleaned.replace(/\b(?!Block\b)([A-Za-z\s]+?)\s+Block\s+(?!Block\b)([A-Za-z0-9]{1,3})\s+\1\b/gi, '$1 Block $2');
  return cleaned.trim();
}

export const getAutocomplete = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false, cors: true, secrets: [mapsKey] },
  async (request) => {
    assertHasToken(request);
    const data = validateInput(AutocompleteSchema, request.data);

    const apiKey = mapsKey.value();
    if (!apiKey) {
      console.warn('[getAutocomplete] Google Maps server key is empty');
      return { predictions: [], available: false };
    }

    // 1. Context Scoping & Query Intent Detection
    const effectiveCity = data.currentCity?.trim() || 'Jhang';
    const effectiveArea = data.currentArea?.trim() || '';
    const lowerQuery = data.query.toLowerCase().trim();

    // Check if user explicitly mentioned a known Pakistani city or alias
    let detectedExternalCity: string | null = null;
    let targetCenter: { lat: number; lng: number } | null = null;
    let targetRadiusMeters = 15000;

    // Check if the entire query is a local road format with city names (e.g. "Toba Tek Singh Road", "Jhang - Faisalabad Road", "Sargodha Rd Jhang")
    const isAnyRoadPattern = /\b(?:road|rd|bypass|chowk|morr|mor|highway|link)\b/i.test(lowerQuery);

    for (const [cityName, coords] of Object.entries(PAKISTAN_CITIES)) {
      const cityRegex = new RegExp(`\\b${cityName}\\b`, 'i');
      if (cityRegex.test(lowerQuery)) {
        // Disambiguate local roads named after cities (e.g. "Faisalabad Road", "Sargodha Chowk", "Lahore Morr")
        const isLocalRoadOrMorr = new RegExp(
          `\\b${cityName}[\\s\\w-]*?\\s+(?:road|rd|bypass|chowk|morr|mor|highway|link)\\b`,
          'i'
        ).test(lowerQuery);

        const isExplicitDestination = new RegExp(
          `\\b(?:to|in|at)\\s+${cityName}\\b|,\\s*${cityName}\\b|(?:road|rd|street|avenue|mall|bazaar|market|colony|town|phase|block)\\s+${cityName}\\b`,
          'i'
        ).test(lowerQuery);

        if ((isLocalRoadOrMorr || isAnyRoadPattern) && !isExplicitDestination) {
          // Keep anchored in current city
          continue;
        }

        if (cityName.toLowerCase() !== effectiveCity.toLowerCase()) {
          detectedExternalCity = cityName;
          targetCenter = coords;
          targetRadiusMeters = 50000;
          break;
        } else {
          targetCenter = coords;
          targetRadiusMeters = 15000;
        }
      }
    }

    // Check for house/plot/unit pattern and area/sector keywords
    const isHouseOrPlotQuery =
      /^(?:plot|house|h\.?no\.?|house\s*no\.?|h#|p#|p[\s\.-]*|h-|makan|makan\s*no\.?|kothi|quarter|chak|flat|shop|office|gali|st\.?|street)[\s:#-]*[a-z0-9/-]+/i.test(lowerQuery) ||
      /^\d+[a-z0-9/-]*\s+[a-z0-9/-]+/i.test(lowerQuery) ||
      /\b\d{1,4}[-/]?[a-z]\b/i.test(lowerQuery) ||
      /\b(plot|house|h\.?no\.?|h#|p#|p-|h-|makan|kothi|quarter|chak)\s*[-#:]?\s*\d+[a-z0-9/-]*\b/i.test(lowerQuery) ||
      /^\d+[a-z/-]*\b/i.test(lowerQuery);

    const areaLower = effectiveArea.toLowerCase();
    const queryHasCurrentArea = areaLower.length > 0 && lowerQuery.includes(areaLower);

    const otherNeighborhoods = [
      // Jhang neighborhoods:
      'civil lines', 'lines', 'saddar', 'jhang saddar', 'sadar',
      'police lines', 'chenab nagar', 'fareedabad', 'mohalla fareedabad',
      'people colony', 'peoples colony', 'ayub chowk', 'gulshan colony',
      'gojra road', 'faisalabad road', 'sargodha road', 'railway road',
      'rail bazar', 'shaheed road',
      // Lahore major neighborhoods & sectors:
      'dha phase 6', 'dha phase 5', 'dha phase 4', 'dha phase 3', 'dha phase 2', 'dha phase 1', 'dha',
      'gulberg', 'model town', 'johar town', 'faisal town', 'garden town', 'allama iqbal town',
      'bahria town', 'wapda town', 'cantt', 'cavalry ground', 'shadman', 'ichhra', 'anarkali',
      'thokar niaz baig',
      // Islamabad sectors & zones:
      'blue area', 'centaurus', 'pwd', 'soan gardens', 'gulberg greens',
      'e-7', 'e-11', 'f-6', 'f-7', 'f-8', 'f-10', 'f-11', 'g-6', 'g-7', 'g-8', 'g-9', 'g-10', 'g-11',
      'h-8', 'h-9', 'h-11', 'h-12', 'i-8', 'i-9', 'i-10'
    ];

    let hasExplicitOtherArea = false;
    let detectedTargetArea: string | null = null;

    for (const hood of otherNeighborhoods) {
      if (hood !== areaLower && new RegExp(`\\b${hood}\\b`, 'i').test(lowerQuery)) {
        hasExplicitOtherArea = true;
        detectedTargetArea = hood;
        break;
      }
    }

    if (!hasExplicitOtherArea) {
      const townMatch = lowerQuery.match(/\b([a-z]+)\s+(town|colony|mohalla|mohallah|scheme|society|garden)\b/i);
      if (townMatch) {
        const matchedTown = townMatch[0].toLowerCase();
        if (matchedTown !== areaLower && !areaLower.includes(matchedTown)) {
          hasExplicitOtherArea = true;
          detectedTargetArea = townMatch[0];
        }
      }
    }

    let scopedTextQuery = data.query;
    if (!detectedExternalCity) {
      if (isHouseOrPlotQuery) {
        if (queryHasCurrentArea) {
          scopedTextQuery = lowerQuery.includes(effectiveCity.toLowerCase())
            ? data.query
            : `${data.query}, ${effectiveCity}`;
          targetRadiusMeters = 3500;
        } else if (!hasExplicitOtherArea && effectiveArea) {
          scopedTextQuery = `${data.query}, ${effectiveArea}, ${effectiveCity}`;
          targetRadiusMeters = 3500;
        } else {
          scopedTextQuery = lowerQuery.includes(effectiveCity.toLowerCase())
            ? data.query
            : `${data.query}, ${effectiveCity}`;
          targetRadiusMeters = 12000;
        }
      } else {
        scopedTextQuery = lowerQuery.includes(effectiveCity.toLowerCase())
          ? data.query
          : `${data.query}, ${effectiveCity}`;
        targetRadiusMeters = 15000;
      }
    }

    // 2. If no target center determined from cities, use rider location
    if (!targetCenter && data.location) {
      targetCenter = {
        lat: data.location.latitude,
        lng: data.location.longitude,
      };
    } else if (!targetCenter && PAKISTAN_CITIES[effectiveCity.toLowerCase()]) {
      targetCenter = PAKISTAN_CITIES[effectiveCity.toLowerCase()];
    }

    // 2b. Detect Plus Code in query (e.g. "78G5+48 Jhang, Pakistan", "8J3J78G5+48")
    const plusCodeRegex = /\b([23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,4})\b/i;
    const plusMatch = data.query.match(plusCodeRegex);
    const plusPredictions: any[] = [];

    if (plusMatch) {
      try {
        const geoUrl = new URL('https://maps.googleapis.com/maps/api/geocode/json');
        geoUrl.searchParams.set('address', data.query);
        geoUrl.searchParams.set('key', apiKey);
        geoUrl.searchParams.set('components', 'country:pk');

        const geoRes = await fetch(geoUrl.toString());
        const geoJson = await geoRes.json();
        if (geoJson.status === 'OK' && geoJson.results?.length > 0) {
          const first = geoJson.results[0];
          const { address: preciseAddr } = buildPrecisePropertyAddress(geoJson.results);
          const resolvedText = preciseAddr || first.formatted_address;
          plusPredictions.push({
            placeId: `plus:${first.geometry.location.lat},${first.geometry.location.lng}:${resolvedText}`,
            description: resolvedText,
            mainText: resolvedText,
            secondaryText: `Plus Code: ${plusMatch[1].toUpperCase()} · ${first.formatted_address}`,
          });
        }
      } catch (plusErr) {
        console.warn('[getAutocomplete] Geocoding API lookup for Plus Code failed:', plusErr);
      }
    }

    // 3. Try Places API (New) Autocomplete with Pakistan region filter & location bias/restriction
    try {
      const newPlacesBody: Record<string, any> = {
        input: scopedTextQuery,
        includedRegionCodes: ['pk'],
      };

      if (targetCenter) {
        newPlacesBody.locationBias = {
          circle: {
            center: {
              latitude: targetCenter.lat,
              longitude: targetCenter.lng,
            },
            radius: Math.min(targetRadiusMeters, 50000.0),
          },
        };
        newPlacesBody.origin = {
          latitude: targetCenter.lat,
          longitude: targetCenter.lng,
        };
      }

      if (data.sessionToken) {
        newPlacesBody.sessionToken = data.sessionToken;
      }

      const newRes = await fetch('https://places.googleapis.com/v1/places:autocomplete', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'X-Goog-Api-Key': apiKey,
        },
        body: JSON.stringify(newPlacesBody),
      });

      if (newRes.ok) {
        const newJson = await newRes.json();
        const suggestions = newJson.suggestions || [];
        if (suggestions.length > 0) {
          const predictions = suggestions
            .map((s: any) => {
              const p = s.placePrediction;
              if (!p) return null;
              return {
                placeId: p.placeId || (p.place ? p.place.replace(/^places\//, '') : ''),
                description: cleanDisplayAddress(p.text?.text || ''),
                mainText: cleanDisplayAddress(p.structuredFormat?.mainText?.text || p.text?.text || ''),
                secondaryText: cleanDisplayAddress(p.structuredFormat?.secondaryText?.text || ''),
              };
            })
            .filter((p: any) => p && p.placeId);

          if (detectedTargetArea) {
            const targetLower = detectedTargetArea.toLowerCase();
            predictions.sort((a: any, b: any) => {
              const aHas = `${a.mainText} ${a.secondaryText}`.toLowerCase().includes(targetLower);
              const bHas = `${b.mainText} ${b.secondaryText}`.toLowerCase().includes(targetLower);
              if (aHas && !bHas) return -1;
              if (!aHas && bHas) return 1;
              return 0;
            });
          }

          return { available: true, predictions: [...plusPredictions, ...predictions] };
        }
      } else {
        console.warn('[getAutocomplete] Places API (New) returned status', newRes.status, await newRes.text());
      }
    } catch (newErr) {
      console.warn('[getAutocomplete] Places API (New) failed, attempting legacy fallback:', newErr);
    }

    // 4. Legacy Autocomplete fallback
    try {
      const url = new URL('https://maps.googleapis.com/maps/api/place/autocomplete/json');
      url.searchParams.set('input', scopedTextQuery);
      url.searchParams.set('key', apiKey);
      url.searchParams.set('components', 'country:pk');

      if (targetCenter) {
        url.searchParams.set(
          'locationrestriction',
          `circle:${targetRadiusMeters}@${targetCenter.lat},${targetCenter.lng}`
        );
      }
      if (data.sessionToken) {
        url.searchParams.set('sessiontoken', data.sessionToken);
      }

      const res = await fetch(url.toString());
      const json = await res.json();

      if (json.status !== 'OK' && json.status !== 'ZERO_RESULTS') {
        console.warn('[getAutocomplete] Legacy Places Autocomplete returned', json.status, json.error_message);
        return { predictions: plusPredictions, available: plusPredictions.length > 0 };
      }

      const legacyPreds = (json.predictions || []).map((p: any) => ({
        placeId: p.place_id,
        description: cleanDisplayAddress(p.description || ''),
        mainText: cleanDisplayAddress(p.structured_formatting?.main_text || p.description || ''),
        secondaryText: cleanDisplayAddress(p.structured_formatting?.secondary_text || ''),
      }));

      if (detectedTargetArea) {
        const targetLower = detectedTargetArea.toLowerCase();
        legacyPreds.sort((a: any, b: any) => {
          const aHas = `${a.mainText} ${a.secondaryText}`.toLowerCase().includes(targetLower);
          const bHas = `${b.mainText} ${b.secondaryText}`.toLowerCase().includes(targetLower);
          if (aHas && !bHas) return -1;
          if (!aHas && bHas) return 1;
          return 0;
        });
      }

      return {
        available: true,
        predictions: [...plusPredictions, ...legacyPreds],
      };
    } catch (err) {
      console.warn('[getAutocomplete] Places Autocomplete failed completely', err);
      return { predictions: plusPredictions, available: plusPredictions.length > 0 };
    }
  }
);