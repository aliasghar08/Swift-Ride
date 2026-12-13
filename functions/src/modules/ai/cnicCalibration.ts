import { db } from '../../config/firebase';
import { logger } from '../../config/ai';

export interface CnicCalibrationConfig {
  minConfidenceThreshold: number;
  strictSpoofCheck: boolean;
  learnedEdgeCaseHints: string[];
  modelVersion: string;
}

export const DEFAULT_CNIC_CALIBRATION_CONFIG: CnicCalibrationConfig = {
  minConfidenceThreshold: 0.8,
  strictSpoofCheck: true,
  learnedEdgeCaseHints: [
    'Handle both modern Smart NIC (SNIC with gold EMV chip and hologram) and older green laminated Computerized NICs.',
    'Ignore localized specular sheen on the gold SNIC hologram or laminated plastic sleeve unless it obscures the 13-digit CNIC or name.',
    'Convert Urdu / Extended Arabic-Indic numerals (۰-۹) and Urdu-script dates into ASCII digits and YYYY-MM-DD.',
    'Cards marked "Lifetime" or "تاحیات" in the expiry field must set isLifetime: true and isExpired: false.',
  ],
  modelVersion: 'nadra-cloud-v2',
};

const CALIBRATION_DOC_PATH = 'ml_config/cnic_detector_calibration';
const CACHE_TTL_MS = 5 * 60 * 1000;

let cachedConfig: CnicCalibrationConfig | null = null;
let cachedAtMs = 0;

export function clearCnicCalibrationCache(): void {
  cachedConfig = null;
  cachedAtMs = 0;
}

/**
 * Loads `ml_config/cnic_detector_calibration` from Firestore with a 5-minute
 * in-memory cache, falling back to safe defaults if missing or unavailable.
 */
export async function loadCnicCalibrationConfig(): Promise<CnicCalibrationConfig> {
  const now = Date.now();
  if (cachedConfig && now - cachedAtMs < CACHE_TTL_MS) {
    return cachedConfig;
  }

  try {
    const snap = await db.doc(CALIBRATION_DOC_PATH).get();
    if (!snap.exists) {
      cachedConfig = { ...DEFAULT_CNIC_CALIBRATION_CONFIG };
      cachedAtMs = now;
      return cachedConfig;
    }

    const data = snap.data() || {};
    const rawThreshold =
      typeof data.minConfidenceThreshold === 'number'
        ? data.minConfidenceThreshold
        : DEFAULT_CNIC_CALIBRATION_CONFIG.minConfidenceThreshold;
    const clampedThreshold = Math.min(0.88, Math.max(0.72, rawThreshold));

    const hints = Array.isArray(data.learnedEdgeCaseHints)
      ? data.learnedEdgeCaseHints.filter((h): h is string => typeof h === 'string' && h.trim().length > 0)
      : DEFAULT_CNIC_CALIBRATION_CONFIG.learnedEdgeCaseHints;

    cachedConfig = {
      minConfidenceThreshold: clampedThreshold,
      strictSpoofCheck:
        typeof data.strictSpoofCheck === 'boolean'
          ? data.strictSpoofCheck
          : DEFAULT_CNIC_CALIBRATION_CONFIG.strictSpoofCheck,
      learnedEdgeCaseHints:
        hints.length > 0 ? hints : DEFAULT_CNIC_CALIBRATION_CONFIG.learnedEdgeCaseHints,
      modelVersion:
        typeof data.modelVersion === 'string' && data.modelVersion.trim().length > 0
          ? data.modelVersion.trim()
          : DEFAULT_CNIC_CALIBRATION_CONFIG.modelVersion,
    };
    cachedAtMs = now;
    return cachedConfig;
  } catch (err: unknown) {
    const msg = err instanceof Error ? err.message : String(err);
    logger.warn({ err: msg }, 'Failed to load CNIC calibration config; using defaults');
    return { ...DEFAULT_CNIC_CALIBRATION_CONFIG };
  }
}

/**
 * Builds a calibrated few-shot NADRA prompt for `cnic_front` or `cnic_back`
 * incorporating visual structural rules and dynamic `learnedEdgeCaseHints`.
 */
export function buildCalibratedCnicPrompt(
  docType: 'cnic_front' | 'cnic_back',
  config: CnicCalibrationConfig
): string {
  const hintsBlock = config.learnedEdgeCaseHints
    .map((h, i) => `  ${i + 1}. ${h}`)
    .join('\n');

  const commonHeader = `Calibration Model: ${config.modelVersion}
Pakistani NADRA Structural Rules (Smart NIC & Laminated Computerized NIC):
- Look for the green/white "PAKISTAN" / "National Identity Card" header, crescent-and-star emblem, and NADRA branding.
- Smart NIC (SNIC): gold EMV smart chip + security hologram on front; QR matrix + PDF417 barcode on back.
- Computerized NIC (laminated): green/white official layout with 13-digit XXXXX-XXXXXXX-X number on front and Urdu/English address + barcode on back.
- Auto-handle rotated, upside-down, or sideways photos (0°, 90°, 180°, 270°) natively without failing extraction.
- Real Pakistani NADRA Smart NICs (SNIC) and laminated CNICs have glossy polycarbonate surfaces, metallic holographic overlays, and slight specular reflections from indoor lights — treat these as authentic physical cards (isPhysicalCard: true).
- Set isPhysicalCard: false ONLY when there is unmistakable evidence of a digital screen (RGB pixel moiré grid, monitor/phone frame/bezel, browser UI) or a flat black-and-white paper photocopy.
- Reject non-CNIC photos, driving licenses, selfies, and blank frames.
Learned Edge-Case Calibration Hints:
${hintsBlock}`;

  if (docType === 'cnic_front') {
    return `${commonHeader}

Analyze this Pakistani NADRA CNIC FRONT image and extract all visible fields accurately:
- isPakistaniCnic: true ONLY if this is an authentic Pakistani NADRA CNIC/SNIC (false for any other ID or non-ID photo).
- detectedSide: "front" if this shows the front side (cardholder photo, Name, Father/Husband Name, 13-digit CNIC), "back" if this shows the back side (addresses, QR/PDF417 barcode), or "unknown".
- cardGeneration: "smart_nic" if SNIC with gold chip/hologram, "computerized_nic" if older laminated NIC, or "unknown".
- hasNadraEmblemOrQr: true if Pakistani flag/crescent-and-star emblem, NADRA header, smart chip, or hologram is visible.
- cnicNumber: 13-digit Identity Number (format XXXXX-XXXXXXX-X; convert any Urdu digits ۰-۹ to 0-9).
- fullName: Cardholder full name in English.
- fatherName: Father/Husband name in English.
- gender: "male" or "female" (infer from M/F marker or 13th CNIC digit: even=female, odd=male).
- dateOfBirth, issueDate, expiryDate: YYYY-MM-DD format if visible.
- isLifetime: true if card says "Lifetime" or "تاحیات" for expiry.
- isExpired: true if expiryDate is in the past and isLifetime is false.
- isPhysicalCard: true for real physical card photos (including glossy polycarbonate SNICs, metallic holograms, and slight indoor light reflections); false ONLY if unmistakable digital screen (moiré/bezel/UI) or B&W paper photocopy.
- glareOrBlurDetected: true if critical text (CNIC number or name) is obscured by glare, reflection, or heavy blur.
- confidence & fieldConfidence: 0.0 to 1.0.`;
  }

  return `${commonHeader}

Analyze this Pakistani NADRA CNIC BACK image and extract all visible fields accurately:
- isPakistaniCnic: true ONLY if this is an authentic Pakistani NADRA CNIC/SNIC.
- detectedSide: "back" if this shows the back side (present/permanent address, QR/PDF417 barcode, Registrar/NADRA footer), "front" if this shows the front side (photo, name, father name), or "unknown".
- cardGeneration: "smart_nic" if SNIC with QR+PDF417, "computerized_nic" if older laminated NIC, or "unknown".
- hasNadraEmblemOrQr: true if NADRA QR code, PDF417 barcode, or official back layout is visible.
- cnicNumber: 13-digit Identity Number if printed/encoded on back (format XXXXX-XXXXXXX-X; convert any Urdu digits ۰-۹ to 0-9).
- presentAddress, permanentAddress: Urdu/English address transliterated/read cleanly.
- issueDate, expiryDate: YYYY-MM-DD format if visible on back.
- isLifetime: true if card says "Lifetime" or "تاحیات".
- hasQrOrBarcode: true if NADRA QR code or barcode is clearly visible.
- isPhysicalCard: true for real physical card photos (including glossy polycarbonate/laminated surfaces and slight indoor reflections); false ONLY if unmistakable digital screen (moiré/bezel/UI) or B&W paper photocopy.
- glareOrBlurDetected: true if address or barcode is obscured by glare or heavy blur.
- confidence: 0.0 to 1.0.`;
}
