import { resolveCnicModelName } from '../src/config/ai';
import {
  isExpiredDate,
  normalizePakistaniCnic,
  normalizeUrduDigits,
  validatePakistaniCnicStructure,
} from '../src/modules/ai/documentSchemas';
import {
  buildCalibratedCnicPrompt,
  DEFAULT_CNIC_CALIBRATION_CONFIG,
} from '../src/modules/ai/cnicCalibration';
import {
  VerifyDriverDocumentSchema,
  detectImageMimeType,
  evaluateCnicBackRulePath,
  parseJsonWithFenceStrip,
  runStructuredGeminiExtraction,
  tryEvaluateOnDeviceCnicFastPath,
} from '../src/modules/ai/verifyDriverDocument';

interface CnicEvalVector {
  name: string;
  rawCnic: string;
  expectedValid: boolean;
  expectedNormalized?: string;
  expectedGender?: 'male' | 'female';
  docType?: 'cnic_front' | 'cnic_back';
  detectedSide?: 'front' | 'back' | 'unknown';
  isPakistaniCnic?: boolean;
  isPhysicalCard?: boolean;
  glareOrBlurDetected?: boolean;
  expiryDate?: string;
  isLifetime?: boolean;
  confidence?: number;
  expectedVerdict: 'VERIFIED' | 'REJECTED';
}

const EVAL_VECTORS: CnicEvalVector[] = [
  {
    name: 'Punjab Male SNIC (prefix 3, odd 13th digit)',
    rawCnic: '35202-1234567-1',
    expectedValid: true,
    expectedNormalized: '35202-1234567-1',
    expectedGender: 'male',
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    expiryDate: '2031-08-14',
    confidence: 0.96,
    expectedVerdict: 'VERIFIED',
  },
  {
    name: 'Sindh Female SNIC (prefix 4, even 13th digit)',
    rawCnic: '42101-9876543-2',
    expectedValid: true,
    expectedNormalized: '42101-9876543-2',
    expectedGender: 'female',
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    expiryDate: '2029-12-31',
    confidence: 0.93,
    expectedVerdict: 'VERIFIED',
  },
  {
    name: 'Urdu Extended Arabic-Indic numerals',
    rawCnic: '۳۵۲۰۲-۱۲۳۴۵۶۷-۱',
    expectedValid: true,
    expectedNormalized: '35202-1234567-1',
    expectedGender: 'male',
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    isLifetime: true,
    confidence: 0.91,
    expectedVerdict: 'VERIFIED',
  },
  {
    name: 'Arabic-Indic numerals (Lifetime)',
    rawCnic: '٣٣٢٠٢-١٢٣٤٥٦٧-٢',
    expectedValid: true,
    expectedNormalized: '33202-1234567-2',
    expectedGender: 'female',
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    expiryDate: '2010-01-01',
    isLifetime: true,
    confidence: 0.89,
    expectedVerdict: 'VERIFIED',
  },
  {
    name: 'OCR slip recovery (O->0, I->1, S->5, B->8)',
    rawCnic: '611O1-S234B67-I',
    expectedValid: true,
    expectedNormalized: '61101-5234867-1',
    expectedGender: 'male',
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    expiryDate: '2030-05-01',
    confidence: 0.85,
    expectedVerdict: 'VERIFIED',
  },
  {
    name: 'KP / GB valid prefixes (1 and 7)',
    rawCnic: '71501-4455667-9',
    expectedValid: true,
    expectedNormalized: '71501-4455667-9',
    expectedGender: 'male',
    docType: 'cnic_back',
    detectedSide: 'back',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    confidence: 0.9,
    expectedVerdict: 'VERIFIED',
  },
  {
    name: 'Invalid province prefix 8',
    rawCnic: '85202-1234567-1',
    expectedValid: false,
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    confidence: 0.95,
    expectedVerdict: 'REJECTED',
  },
  {
    name: 'Dummy sequence 12345-1234567-1',
    rawCnic: '12345-1234567-1',
    expectedValid: false,
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    confidence: 0.95,
    expectedVerdict: 'REJECTED',
  },
  {
    name: 'Dummy sequence 00000-0000000-0',
    rawCnic: '00000-0000000-0',
    expectedValid: false,
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    confidence: 0.95,
    expectedVerdict: 'REJECTED',
  },
  {
    name: 'Wrong side: CNIC Back uploaded in CNIC Front slot',
    rawCnic: '35202-1234567-1',
    expectedValid: true,
    expectedNormalized: '35202-1234567-1',
    docType: 'cnic_front',
    detectedSide: 'back',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    confidence: 0.94,
    expectedVerdict: 'REJECTED',
  },
  {
    name: 'Non-CNIC photo rejected',
    rawCnic: '35202-1234567-1',
    expectedValid: true,
    docType: 'cnic_front',
    detectedSide: 'unknown',
    isPakistaniCnic: false,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    confidence: 0.92,
    expectedVerdict: 'REJECTED',
  },
  {
    name: 'Screen photo / photocopy spoof rejected',
    rawCnic: '35202-1234567-1',
    expectedValid: true,
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: false,
    glareOrBlurDetected: false,
    confidence: 0.91,
    expectedVerdict: 'REJECTED',
  },
  {
    name: 'Expired CNIC rejected',
    rawCnic: '35202-1234567-1',
    expectedValid: true,
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    expiryDate: '2020-01-01',
    isLifetime: false,
    confidence: 0.95,
    expectedVerdict: 'REJECTED',
  },
  {
    name: 'Low confidence below calibrated threshold (0.74 < 0.80)',
    rawCnic: '35202-1234567-1',
    expectedValid: true,
    docType: 'cnic_front',
    detectedSide: 'front',
    isPakistaniCnic: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    expiryDate: '2030-01-01',
    confidence: 0.74,
    expectedVerdict: 'REJECTED',
  },
];

function evaluateDecision(v: CnicEvalVector, threshold: number): 'VERIFIED' | 'REJECTED' {
  const structure = validatePakistaniCnicStructure(v.rawCnic);
  if (v.isPakistaniCnic === false) return 'REJECTED';
  if (v.docType === 'cnic_front' && v.detectedSide === 'back') return 'REJECTED';
  if (v.docType === 'cnic_back' && v.detectedSide === 'front') return 'REJECTED';
  if (v.isPhysicalCard === false) return 'REJECTED';
  if (v.glareOrBlurDetected === true) return 'REJECTED';
  if (isExpiredDate(v.expiryDate, v.isLifetime)) return 'REJECTED';
  if (!structure.valid) return 'REJECTED';
  if ((v.confidence ?? 0) < threshold) return 'REJECTED';
  return 'VERIFIED';
}

async function main() {
  const threshold = 0.8;
  let tp = 0;
  let fp = 0;
  let tn = 0;
  let fn = 0;
  const failures: string[] = [];

  for (const v of EVAL_VECTORS) {
    const urduNorm = normalizeUrduDigits(v.rawCnic);
    const structure = validatePakistaniCnicStructure(urduNorm);
    const normOnly = normalizePakistaniCnic(v.rawCnic);

    if (structure.valid !== v.expectedValid) {
      failures.push(`[STRUCTURE] ${v.name}: expected valid=${v.expectedValid}, got ${structure.valid}`);
    }
    if (v.expectedNormalized && normOnly !== v.expectedNormalized) {
      failures.push(`[NORMALIZE] ${v.name}: expected ${v.expectedNormalized}, got ${normOnly}`);
    }
    if (v.expectedGender && structure.gender !== v.expectedGender) {
      failures.push(`[GENDER] ${v.name}: expected ${v.expectedGender}, got ${structure.gender}`);
    }

    const predicted = evaluateDecision(v, threshold);
    if (predicted === 'VERIFIED' && v.expectedVerdict === 'VERIFIED') tp++;
    else if (predicted === 'VERIFIED' && v.expectedVerdict === 'REJECTED') {
      fp++;
      failures.push(`[FP] ${v.name}: predicted VERIFIED, expected REJECTED`);
    } else if (predicted === 'REJECTED' && v.expectedVerdict === 'REJECTED') tn++;
    else {
      fn++;
      failures.push(`[FN] ${v.name}: predicted REJECTED, expected VERIFIED`);
    }
  }

  // Unit checks for MIME sniffing, schema-fallback JSON fence stripping, and FINETUNED_CNIC_MODEL override
  const jpegB64 = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]).toString('base64');
  const pngB64 = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a]).toString('base64');
  const webpB64 = Buffer.from('RIFF\x00\x00\x00\x00WEBP', 'binary').toString('base64');
  if (detectImageMimeType(jpegB64, 'image/png') !== 'image/jpeg') {
    failures.push('[MIME] Failed to sniff JPEG magic bytes');
  }
  if (detectImageMimeType(pngB64, 'image/jpeg') !== 'image/png') {
    failures.push('[MIME] Failed to sniff PNG magic bytes');
  }
  if (detectImageMimeType(webpB64, 'image/jpeg') !== 'image/webp') {
    failures.push('[MIME] Failed to sniff WebP magic bytes');
  }

  const fenced = '```json\n{"cnicNumber":"35202-1234567-1","confidence":0.95}\n```';
  const parsedFenced = parseJsonWithFenceStrip(fenced);
  if (parsedFenced.cnicNumber !== '35202-1234567-1') {
    failures.push('[FENCE] Failed to parse fenced JSON response');
  }

  if (resolveCnicModelName('projects/123/locations/us-central1/models/custom-cnic') !==
      'projects/123/locations/us-central1/models/custom-cnic') {
    failures.push('[MODEL] FINETUNED_CNIC_MODEL override was not respected');
  }

  // Verify $0 on-device ML Kit fast path vs Cloud AI fallback
  const fastPass = tryEvaluateOnDeviceCnicFastPath('cnic_front', true, {
    onDeviceConfidence: 0.92,
    hasNadraMarkers: true,
    detectedSide: 'front',
    cnicNumber: '35202-1234567-1',
    fullName: 'TARIQ MEHMOOD',
    expiryDate: '2032-08-15',
  });
  if (!fastPass || fastPass.extractedFields.cnicNumber !== '35202-1234567-1') {
    failures.push('[FAST_PATH] Expected high-confidence supported on-device Smart NIC to bypass Vertex AI');
  }
  const unsupportedFallback = tryEvaluateOnDeviceCnicFastPath('cnic_front', false, {
    onDeviceConfidence: 0.95,
    hasNadraMarkers: true,
    detectedSide: 'front',
    cnicNumber: '35202-1234567-1',
  });
  if (unsupportedFallback !== null) {
    failures.push('[FALLBACK] Expected unsupported device to fall back to Vertex AI');
  }
  const lowConfFallback = tryEvaluateOnDeviceCnicFastPath('cnic_front', true, {
    onDeviceConfidence: 0.72,
    hasNadraMarkers: true,
    detectedSide: 'front',
    cnicNumber: '35202-1234567-1',
  });
  if (lowConfFallback !== null) {
    failures.push('[FALLBACK] Expected low-confidence on-device OCR (<0.85) to fall back to Vertex AI');
  }

  // Verify Urdu Tesseract fast path and $0 cnic_back rule path
  const urduFrontPass = tryEvaluateOnDeviceCnicFastPath('cnic_front', true, {
    onDeviceConfidence: 0.90,
    hasNadraMarkers: true,
    hasUrduScript: true,
    ocrEngine: 'mlkit_plus_tesseract_urd',
    detectedSide: 'front',
    cnicNumber: '33202-4819273-5',
    fullName: 'طارق محمود',
    isLifetime: true,
  });
  if (!urduFrontPass || urduFrontPass.extractedFields.ocrEngine !== 'mlkit_plus_tesseract_urd') {
    failures.push('[URDU_FAST_PATH] Expected >=0.85 Urdu Tesseract CNIC Front to pass via $0 fast path');
  }
  const backRuleRes = evaluateCnicBackRulePath({
    onDeviceConfidence: 0.88,
    hasNadraMarkers: true,
    hasUrduScript: true,
    ocrEngine: 'mlkit_plus_tesseract_urd',
    detectedSide: 'back',
    cnicNumber: '33202-4819273-5',
    presentAddress: 'مکان ۱۸ گلی ۴ سیٹلائٹ ٹاؤن جھنگ',
  });
  if (backRuleRes.detectedSide !== 'back' || backRuleRes.extractedFields.hasUrduScript !== true) {
    failures.push('[CNIC_BACK_RULE] Expected $0 CNIC_BACK_RULE_VERIFIED to preserve Urdu script and back side');
  }

  // Verify calibrated prompt handles glossy polycarbonate SNIC surfaces and all 4 rotations
  const frontPrompt = buildCalibratedCnicPrompt('cnic_front', DEFAULT_CNIC_CALIBRATION_CONFIG);
  if (!frontPrompt.includes('glossy polycarbonate') || !frontPrompt.includes('0°, 90°, 180°, 270°')) {
    failures.push('[PROMPT] Calibrated front prompt missing glossy polycarbonate or 4-rotation guidance');
  }

  // Verify cnic-detector predicting screen_spoof/non_cnic does NOT short-circuit Gemini Vision OCR
  const origFetch = globalThis.fetch;
  const origGeminiKey = process.env.GEMINI_API_KEY;
  delete process.env.GEMINI_API_KEY;
  const largeJpegB64 = Buffer.concat([
    Buffer.from([0xff, 0xd8, 0xff, 0xe0]),
    Buffer.alloc(2500, 0),
  ]).toString('base64');
  let fetchCallCount = 0;
  globalThis.fetch = (async () => {
    fetchCallCount++;
    return {
      ok: true,
      json: async () => ({
        accepted: false,
        isCnic: false,
        predictedClass: 'screen_spoof',
        confidence: 0.93,
        detectedRotationDeg: 90,
        isSpoof: true,
        sideMatch: false,
      }),
    };
  }) as unknown as typeof fetch;
  try {
    const res = await runStructuredGeminiExtraction('cnic_front', largeJpegB64, 'image/jpeg');
    if (fetchCallCount < 2 || !res.aiFailed) {
      failures.push('[ADVISORY] Expected cnic-detector spoof prediction to proceed to Gemini Vision');
    }
  } finally {
    globalThis.fetch = origFetch;
    if (origGeminiKey !== undefined) {
      process.env.GEMINI_API_KEY = origGeminiKey;
    }
  }

  // Verify VerifyDriverDocumentSchema accepts ocrEngine: 'self_trained_onnx_cloud' & client dimension fields
  const schemaParsed = VerifyDriverDocumentSchema.safeParse({
    docType: 'cnic_back',
    imageBase64: largeJpegB64,
    mimeType: 'image/jpeg',
    onDeviceOcr: {
      deviceSupported: true,
      hasValidDimensions: true,
      width: 1200,
      height: 800,
      onDeviceConfidence: 0.0,
      hasNadraMarkers: false,
      hasUrduScript: false,
      ocrEngine: 'self_trained_onnx_cloud',
      detectedSide: 'unknown',
    },
  });
  if (!schemaParsed.success) {
    failures.push(`[SCHEMA] VerifyDriverDocumentSchema rejected self_trained_onnx_cloud: ${schemaParsed.error.message}`);
  }

  const precision = tp + fp > 0 ? tp / (tp + fp) : 0;
  const recall = tp + fn > 0 ? tp / (tp + fn) : 0;
  const f1 = precision + recall > 0 ? (2 * precision * recall) / (precision + recall) : 0;

  console.log('=== SwiftRide Cloud NADRA CNIC AI Calibration & Eval ===');
  console.log(`Vectors evaluated : ${EVAL_VECTORS.length}`);
  console.log(`Threshold         : ${threshold.toFixed(2)} (bounds: 0.72–0.88)`);
  console.log(`Confusion Matrix  : TP=${tp}, TN=${tn}, FP=${fp}, FN=${fn}`);
  console.log(`Precision         : ${(precision * 100).toFixed(1)}%`);
  console.log(`Recall            : ${(recall * 100).toFixed(1)}%`);
  console.log(`F1 Score          : ${(f1 * 100).toFixed(1)}%`);

  if (failures.length > 0) {
    console.error('\nFailures:');
    failures.forEach((f) => console.error(`  - ${f}`));
    process.exit(1);
  }
  console.log('\nPASS: All NADRA CNIC AI calibration vectors passed with F1 = 100.0%.');
}

main();
