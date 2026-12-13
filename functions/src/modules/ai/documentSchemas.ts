import { SchemaType, type ResponseSchema } from '@google/generative-ai';

export type CanonicalDocType =
  | 'cnic_front'
  | 'cnic_back'
  | 'driving_license'
  | 'vehicle_registration'
  | 'vehicle_front'
  | 'vehicle_interior';

export type FirestoreDocId =
  | 'CNIC_FRONT'
  | 'CNIC_BACK'
  | 'DRIVING_LICENSE'
  | 'VEHICLE_REGISTRATION'
  | 'VEHICLE_FRONT'
  | 'VEHICLE_INTERIOR';

const DOC_TYPE_TO_CANONICAL: Record<string, CanonicalDocType> = {
  cnic: 'cnic_front',
  cnic_front: 'cnic_front',
  CNIC_FRONT: 'cnic_front',
  cnic_back: 'cnic_back',
  CNIC_BACK: 'cnic_back',
  driving_license: 'driving_license',
  DRIVING_LICENSE: 'driving_license',
  vehicle_registration: 'vehicle_registration',
  VEHICLE_REGISTRATION: 'vehicle_registration',
  vehicle_front: 'vehicle_front',
  VEHICLE_FRONT: 'vehicle_front',
  vehicle_interior: 'vehicle_interior',
  VEHICLE_INTERIOR: 'vehicle_interior',
};

const CANONICAL_TO_FIRESTORE_ID: Record<CanonicalDocType, FirestoreDocId> = {
  cnic_front: 'CNIC_FRONT',
  cnic_back: 'CNIC_BACK',
  driving_license: 'DRIVING_LICENSE',
  vehicle_registration: 'VEHICLE_REGISTRATION',
  vehicle_front: 'VEHICLE_FRONT',
  vehicle_interior: 'VEHICLE_INTERIOR',
};

export function normalizeDocType(raw: string): CanonicalDocType {
  const key = raw.trim();
  return DOC_TYPE_TO_CANONICAL[key] ?? DOC_TYPE_TO_CANONICAL[key.toLowerCase()] ?? 'cnic_front';
}

export function toFirestoreDocId(canonical: CanonicalDocType): FirestoreDocId {
  return CANONICAL_TO_FIRESTORE_ID[canonical];
}

const DUMMY_CNICS = new Set([
  '00000-0000000-0',
  '11111-1111111-1',
  '12345-1234567-1',
  '99999-9999999-9',
]);

export interface NadraCnicValidationResult {
  valid: boolean;
  normalized: string | null;
  gender: 'male' | 'female' | null;
  provinceCode: string | null;
  reason?: string;
}

const NADRA_CNIC_REGEX = /^[1-7][0-9]{4}-[0-9]{7}-[0-9]$/;

const URDU_DIGITS_MAP: Record<string, string> = {
  '۰': '0',
  '۱': '1',
  '۲': '2',
  '۳': '3',
  '۴': '4',
  '۵': '5',
  '۶': '6',
  '۷': '7',
  '۸': '8',
  '۹': '9',
  '٠': '0',
  '١': '1',
  '٢': '2',
  '٣': '3',
  '٤': '4',
  '٥': '5',
  '٦': '6',
  '٧': '7',
  '٨': '8',
  '٩': '9',
};

/**
 * Converts Extended Arabic-Indic (`۰–۹`) and Arabic-Indic (`٠–٩`) digits
 * to standard ASCII digits `0–9`.
 */
export function normalizeUrduDigits(raw: string): string {
  return raw.replace(/[۰-۹٠-٩]/g, (ch) => URDU_DIGITS_MAP[ch] ?? ch);
}

/**
 * Validates a Pakistani NADRA 13-digit CNIC structure:
 * - Normalizes Urdu/Arabic-Indic digits (`۰–۹` / `٠–٩`) to ASCII `0–9`
 * - Format `XXXXX-XXXXXXX-X` with province/region prefix `1`–`7`
 * - Rejects dummy/repeated sequences
 * - Derives gender from the 13th digit (odd = male, even = female)
 */
export function validatePakistaniCnicStructure(
  raw: string | null | undefined
): NadraCnicValidationResult {
  if (!raw) {
    return {
      valid: false,
      normalized: null,
      gender: null,
      provinceCode: null,
      reason: 'CNIC number is empty.',
    };
  }

  const fixed = normalizeUrduDigits(raw)
    .trim()
    .toUpperCase()
    .replace(/[OQ]/g, '0')
    .replace(/[IL|]/g, '1')
    .replace(/S/g, '5')
    .replace(/B/g, '8')
    .replace(/\D/g, '');

  if (fixed.length !== 13) {
    return {
      valid: false,
      normalized: null,
      gender: null,
      provinceCode: null,
      reason: 'CNIC must contain exactly 13 digits.',
    };
  }

  const formatted = `${fixed.slice(0, 5)}-${fixed.slice(5, 12)}-${fixed.slice(12)}`;
  if (DUMMY_CNICS.has(formatted) || /^(\d)\1{12}$/.test(fixed)) {
    return {
      valid: false,
      normalized: null,
      gender: null,
      provinceCode: null,
      reason: 'Dummy or repeated CNIC sequences are not allowed.',
    };
  }

  if (!NADRA_CNIC_REGEX.test(formatted)) {
    return {
      valid: false,
      normalized: null,
      gender: null,
      provinceCode: fixed[0] || null,
      reason: 'Invalid Pakistani NADRA province/territory code (must start with 1–7).',
    };
  }

  const lastDigit = parseInt(fixed.slice(-1), 10);
  const gender: 'male' | 'female' = lastDigit % 2 === 0 ? 'female' : 'male';

  return {
    valid: true,
    normalized: formatted,
    gender,
    provinceCode: fixed[0],
  };
}

/**
 * Normalizes a Pakistani 13-digit CNIC into `XXXXX-XXXXXXX-X`, fixing common
 * OCR character slips and rejecting dummy/repeated numbers and invalid province codes.
 * Returns `null` if invalid or dummy.
 */
export function normalizePakistaniCnic(raw: string | null | undefined): string | null {
  const res = validatePakistaniCnicStructure(raw);
  return res.valid ? res.normalized : null;
}

const DUMMY_PLATES = new Set([
  'SWIFT-101',
  'ABC-1234',
  'AAA-0000',
  'XXX-1234',
  'ABC-1111',
  '000-0000',
  'TEST-123',
]);

export const PAKISTANI_PLATE_REGEX = /^[A-Z]{2,4}-[0-9]{1,4}(-[A-Z0-9]{1,4})?$/;

/**
 * Normalizes a Pakistani vehicle registration plate into uppercase
 * `PREFIX-DIGITS(-SUFFIX)` format (e.g. `lea 2021` -> `LEA-2021`) and
 * rejects dummy/invalid plates.
 */
export function normalizePakistaniPlate(raw: string | null | undefined): string | null {
  if (!raw) return null;
  let cleaned = raw
    .trim()
    .toUpperCase()
    .replace(/[_\s]+/g, '-')
    .replace(/[^A-Z0-9-]/g, '')
    .replace(/-+/g, '-')
    .replace(/^-|-$/g, '');

  // Insert hyphen between leading letters and digits if omitted (e.g. LEA2021 -> LEA-2021)
  if (!cleaned.includes('-')) {
    const match = cleaned.match(/^([A-Z]{2,4})([0-9]{1,4})([A-Z0-9]{1,4})?$/);
    if (match) {
      cleaned = match[3] ? `${match[1]}-${match[2]}-${match[3]}` : `${match[1]}-${match[2]}`;
    }
  }

  if (!PAKISTANI_PLATE_REGEX.test(cleaned)) return null;
  if (DUMMY_PLATES.has(cleaned)) return null;
  return cleaned;
}

/**
 * Validates and normalizes a Pakistani driving license number.
 * Rejects gibberish strings (e.g. `UFJFJFJ`) by requiring >= 6 chars, at least
 * 2 digits, and no all-letter or repeated-character dummy values.
 */
export function normalizePakistaniLicense(raw: string | null | undefined): string | null {
  if (!raw) return null;
  const cleaned = raw
    .trim()
    .toUpperCase()
    .replace(/\s+/g, '-')
    .replace(/[^A-Z0-9-]/g, '');

  if (cleaned.length < 6 || cleaned.length > 24) return null;
  const digitCount = (cleaned.match(/\d/g) || []).length;
  if (digitCount < 2) return null;
  if (/^(.)\1+$/.test(cleaned.replace(/-/g, ''))) return null;
  return cleaned;
}

/**
 * Parses `YYYY-MM-DD`, `DD/MM/YYYY`, or `DD-MM-YYYY` and returns true if expired
 * against server UTC date.
 */
export function isExpiredDate(dateStr: string | null | undefined, isLifetime?: boolean | null): boolean {
  if (isLifetime === true) return false;
  if (!dateStr) return false;
  const trimmed = dateStr.trim();
  if (!trimmed || /lifetime/i.test(trimmed)) return false;

  let parsed: Date | null = null;
  const isoMatch = trimmed.match(/^(\d{4})[-/](\d{1,2})[-/](\d{1,2})$/);
  const dmyMatch = trimmed.match(/^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$/);

  if (isoMatch) {
    parsed = new Date(Date.UTC(Number(isoMatch[1]), Number(isoMatch[2]) - 1, Number(isoMatch[3])));
  } else if (dmyMatch) {
    parsed = new Date(Date.UTC(Number(dmyMatch[3]), Number(dmyMatch[2]) - 1, Number(dmyMatch[1])));
  }

  if (!parsed || Number.isNaN(parsed.getTime())) return false;
  const now = new Date();
  const todayUtc = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate());
  return parsed.getTime() < todayUtc;
}

export const DOCUMENT_RESPONSE_SCHEMAS: Record<CanonicalDocType, ResponseSchema> = {
  cnic_front: {
    type: SchemaType.OBJECT,
    properties: {
      isPakistaniCnic: { type: SchemaType.BOOLEAN },
      detectedSide: { type: SchemaType.STRING },
      cardGeneration: { type: SchemaType.STRING },
      hasNadraEmblemOrQr: { type: SchemaType.BOOLEAN },
      cnicNumber: { type: SchemaType.STRING, nullable: true },
      fullName: { type: SchemaType.STRING, nullable: true },
      fatherName: { type: SchemaType.STRING, nullable: true },
      gender: { type: SchemaType.STRING, nullable: true },
      dateOfBirth: { type: SchemaType.STRING, nullable: true },
      issueDate: { type: SchemaType.STRING, nullable: true },
      expiryDate: { type: SchemaType.STRING, nullable: true },
      isLifetime: { type: SchemaType.BOOLEAN },
      isExpired: { type: SchemaType.BOOLEAN },
      isPhysicalCard: { type: SchemaType.BOOLEAN },
      glareOrBlurDetected: { type: SchemaType.BOOLEAN },
      confidence: { type: SchemaType.NUMBER },
      fieldConfidence: {
        type: SchemaType.OBJECT,
        properties: {
          cnicNumber: { type: SchemaType.NUMBER },
          fullName: { type: SchemaType.NUMBER },
          expiryDate: { type: SchemaType.NUMBER },
        },
        required: ['cnicNumber', 'fullName', 'expiryDate'],
      },
    },
    required: [
      'isPakistaniCnic',
      'detectedSide',
      'hasNadraEmblemOrQr',
      'isLifetime',
      'isExpired',
      'isPhysicalCard',
      'glareOrBlurDetected',
      'confidence',
      'fieldConfidence',
    ],
  },
  cnic_back: {
    type: SchemaType.OBJECT,
    properties: {
      isPakistaniCnic: { type: SchemaType.BOOLEAN },
      detectedSide: { type: SchemaType.STRING },
      cardGeneration: { type: SchemaType.STRING },
      hasNadraEmblemOrQr: { type: SchemaType.BOOLEAN },
      cnicNumber: { type: SchemaType.STRING, nullable: true },
      presentAddress: { type: SchemaType.STRING, nullable: true },
      permanentAddress: { type: SchemaType.STRING, nullable: true },
      issueDate: { type: SchemaType.STRING, nullable: true },
      expiryDate: { type: SchemaType.STRING, nullable: true },
      isLifetime: { type: SchemaType.BOOLEAN },
      hasQrOrBarcode: { type: SchemaType.BOOLEAN },
      isPhysicalCard: { type: SchemaType.BOOLEAN },
      glareOrBlurDetected: { type: SchemaType.BOOLEAN },
      confidence: { type: SchemaType.NUMBER },
    },
    required: [
      'isPakistaniCnic',
      'detectedSide',
      'hasNadraEmblemOrQr',
      'hasQrOrBarcode',
      'isPhysicalCard',
      'glareOrBlurDetected',
      'confidence',
    ],
  },
  driving_license: {
    type: SchemaType.OBJECT,
    properties: {
      licenseNumber: { type: SchemaType.STRING, nullable: true },
      holderName: { type: SchemaType.STRING, nullable: true },
      cnicNumber: { type: SchemaType.STRING, nullable: true },
      categories: { type: SchemaType.ARRAY, items: { type: SchemaType.STRING } },
      issueDate: { type: SchemaType.STRING, nullable: true },
      expiryDate: { type: SchemaType.STRING, nullable: true },
      isExpired: { type: SchemaType.BOOLEAN },
      isPhysicalCard: { type: SchemaType.BOOLEAN },
      glareOrBlurDetected: { type: SchemaType.BOOLEAN },
      confidence: { type: SchemaType.NUMBER },
    },
    required: ['categories', 'isExpired', 'isPhysicalCard', 'glareOrBlurDetected', 'confidence'],
  },
  vehicle_registration: {
    type: SchemaType.OBJECT,
    properties: {
      plateNumber: { type: SchemaType.STRING, nullable: true },
      chassisNumber: { type: SchemaType.STRING, nullable: true },
      engineNumber: { type: SchemaType.STRING, nullable: true },
      makeModel: { type: SchemaType.STRING, nullable: true },
      vehicleCategory: { type: SchemaType.STRING, nullable: true },
      modelYear: { type: SchemaType.INTEGER, nullable: true },
      color: { type: SchemaType.STRING, nullable: true },
      ownerName: { type: SchemaType.STRING, nullable: true },
      isPhysicalCard: { type: SchemaType.BOOLEAN },
      glareOrBlurDetected: { type: SchemaType.BOOLEAN },
      confidence: { type: SchemaType.NUMBER },
    },
    required: ['isPhysicalCard', 'glareOrBlurDetected', 'confidence'],
  },
  vehicle_front: {
    type: SchemaType.OBJECT,
    properties: {
      plateNumber: { type: SchemaType.STRING, nullable: true },
      isRoadworthy: { type: SchemaType.BOOLEAN },
      isPhysicalCard: { type: SchemaType.BOOLEAN },
      glareOrBlurDetected: { type: SchemaType.BOOLEAN },
      confidence: { type: SchemaType.NUMBER },
    },
    required: ['isRoadworthy', 'isPhysicalCard', 'glareOrBlurDetected', 'confidence'],
  },
  vehicle_interior: {
    type: SchemaType.OBJECT,
    properties: {
      isCleanAndSafe: { type: SchemaType.BOOLEAN },
      isPhysicalCard: { type: SchemaType.BOOLEAN },
      glareOrBlurDetected: { type: SchemaType.BOOLEAN },
      confidence: { type: SchemaType.NUMBER },
    },
    required: ['isCleanAndSafe', 'isPhysicalCard', 'glareOrBlurDetected', 'confidence'],
  },
};
