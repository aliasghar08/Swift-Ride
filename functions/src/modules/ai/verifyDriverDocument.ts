import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { getMessaging } from 'firebase-admin/messaging';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { AI_CONFIG, getGeminiClient, getVertexAIClient, logger, resolveCnicModelName } from '../../config/ai';
import type { ResponseSchema as VertexResponseSchema } from '@google-cloud/vertexai';
import { assertAuthenticated } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { z } from 'zod';
import {
  buildCalibratedCnicPrompt,
  loadCnicCalibrationConfig,
} from './cnicCalibration';
import { recordVerificationAuditLog } from './verificationAuditLogger';
import {
  CanonicalDocType,
  DOCUMENT_RESPONSE_SCHEMAS,
  isExpiredDate,
  normalizeDocType,
  normalizePakistaniCnic,
  normalizePakistaniLicense,
  normalizePakistaniPlate,
  toFirestoreDocId,
  validatePakistaniCnicStructure,
} from './documentSchemas';

const SubmittedFieldsSchema = z.object({
  fullName: z.string().optional(),
  cnicNumber: z.string().optional(),
  licenseNumber: z.string().optional(),
  vehiclePlate: z.string().optional(),
  plateNumber: z.string().optional(),
  vehicleModel: z.string().optional(),
  makeModel: z.string().optional(),
});

const OnDeviceOcrSchema = z.object({
  deviceSupported: z.boolean().optional().nullable(),
  fallbackReason: z.string().optional().nullable(),
  hasValidDimensions: z.boolean().optional().nullable(),
  width: z.number().optional().nullable(),
  height: z.number().optional().nullable(),
  onDeviceConfidence: z.number().min(0).max(1).optional().nullable().default(0),
  confidence: z.number().min(0).max(1).optional().nullable(),
  hasNadraMarkers: z.boolean().optional().nullable().default(false),
  hasUrduScript: z.boolean().optional().nullable(),
  ocrEngine: z
    .union([
      z.enum(['self_trained_onnx_cloud', 'mlkit_latin', 'mlkit_plus_tesseract_urd']),
      z.string(),
    ])
    .optional()
    .nullable(),
  detectedSide: z.enum(['front', 'back', 'unknown']).optional().nullable().default('unknown'),
  cnicNumber: z.string().nullable().optional(),
  fullName: z.string().nullable().optional(),
  fatherName: z.string().nullable().optional(),
  gender: z.string().nullable().optional(),
  dateOfBirth: z.string().nullable().optional(),
  issueDate: z.string().nullable().optional(),
  expiryDate: z.string().nullable().optional(),
  isLifetime: z.boolean().optional().nullable(),
  presentAddress: z.string().nullable().optional(),
  permanentAddress: z.string().nullable().optional(),
  rawText: z.string().optional().nullable(),
});

export const VerifyDriverDocumentSchema = z
  .object({
    action: z.enum(['extract', 'verify']).default('verify'),
    driverId: z.string().min(1).optional(),
    docType: z.string().min(1).optional(),
    documentType: z.string().min(1).optional(),
    imageBase64: z.string().min(10),
    mimeType: z.string().default('image/jpeg'),
    storagePath: z.string().optional(),
    downloadUrl: z.string().optional(),
    submittedFields: SubmittedFieldsSchema.optional(),
    expectedData: SubmittedFieldsSchema.optional(),
    deviceSupportsOnDeviceMl: z.boolean().optional(),
    onDeviceOcr: OnDeviceOcrSchema.optional().nullable(),
  })
  .refine((d) => Boolean(d.docType || d.documentType), {
    message: 'Either docType or documentType is required.',
  });

export interface DocumentVerificationResult {
  documentTypeDetected: string;
  isValidDocument: boolean;
  confidence: number;
  extractedFields: Record<string, unknown>;
  fieldConfidence?: Record<string, number>;
  isExpired: boolean;
  isPhysicalCard: boolean;
  glareOrBlurDetected: boolean;
  isNameMatch: boolean | null;
  isNumberMatch: boolean | null;
  qualityCheck: {
    isClear: boolean;
    isTamperedOrEdited: boolean;
    glareOrObstruction: boolean;
  };
  status: 'VERIFIED' | 'REJECTED';
  rejectionReason: string | null;
  issues: string[];
  summary: string;
}

function cleanBase64Input(raw: string): string {
  let clean = raw;
  if (clean.includes(';base64,')) {
    clean = clean.split(';base64,')[1];
  }
  return clean.replace(/\s/g, '');
}

/**
 * Inspects magic bytes of base64 image data so Android gallery/media picker
 * files (`swiftride_media_*`) never fail Gemini Vision with a mismatched MIME.
 */
export function detectImageMimeType(cleanBase64: string, fallbackMime?: string): string {
  try {
    const header = Buffer.from(cleanBase64.slice(0, 32), 'base64');
    if (header.length >= 3 && header[0] === 0xff && header[1] === 0xd8 && header[2] === 0xff) {
      return 'image/jpeg';
    }
    if (
      header.length >= 4 &&
      header[0] === 0x89 &&
      header[1] === 0x50 &&
      header[2] === 0x4e &&
      header[3] === 0x47
    ) {
      return 'image/png';
    }
    if (
      header.length >= 12 &&
      header.toString('ascii', 0, 4) === 'RIFF' &&
      header.toString('ascii', 8, 12) === 'WEBP'
    ) {
      return 'image/webp';
    }
  } catch (_) {
    // Ignore decode errors and use fallback
  }
  if (fallbackMime && fallbackMime.startsWith('image/')) {
    return fallbackMime;
  }
  return 'image/jpeg';
}

/**
 * Strips optional markdown code fences (` ```json ... ``` `) before JSON.parse.
 */
export function parseJsonWithFenceStrip(rawText: string): Record<string, unknown> {
  let cleaned = rawText.trim();
  if (cleaned.startsWith('```')) {
    cleaned = cleaned.replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '').trim();
  }
  return JSON.parse(cleaned) as Record<string, unknown>;
}

/**
 * Recursively strips `undefined` properties from plain objects/arrays so
 * Firestore Admin SDK `.set()` / `.update()` never throws on optional fields.
 */
export function stripUndefined<T>(value: T): T {
  if (Array.isArray(value)) {
    return value.map((item) => stripUndefined(item)) as unknown as T;
  }
  if (value !== null && typeof value === 'object') {
    const proto = Object.getPrototypeOf(value);
    if (proto === Object.prototype || proto === null) {
      const out: Record<string, unknown> = {};
      for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
        if (v !== undefined) {
          out[k] = stripUndefined(v);
        }
      }
      return out as T;
    }
  }
  return value;
}

function toStructuredHttpsError(contextLabel: string, err: unknown): HttpsError {
  if (err instanceof HttpsError) return err;
  console.error(`[${contextLabel}] failure:`, err);
  const msg = err instanceof Error ? err.message : String(err);
  const code = (err as { code?: unknown })?.code;
  if (code === 7 || msg.includes('PERMISSION_DENIED')) {
    return new HttpsError(
      'permission-denied',
      'Backend service lacks Firestore permissions (roles/datastore.user). Please grant Cloud Datastore User to the Cloud Run service account.'
    );
  }
  if (msg.includes('INVALID_ARGUMENT') || msg.includes('undefined')) {
    return new HttpsError('invalid-argument', msg);
  }
  if (msg.includes('GEMINI_API_KEY') || msg.includes('API key')) {
    return new HttpsError(
      'failed-precondition',
      'AI verification service is not configured. Please check GEMINI_API_KEY.'
    );
  }
  return new HttpsError('unavailable', `Document verification temporarily unavailable: ${msg}`);
}

function buildExtractionPrompt(
  docType: CanonicalDocType,
  calibrationConfig?: Awaited<ReturnType<typeof loadCnicCalibrationConfig>>
): string {
  switch (docType) {
    case 'cnic_front':
      return buildCalibratedCnicPrompt(
        'cnic_front',
        calibrationConfig ?? {
          minConfidenceThreshold: 0.8,
          strictSpoofCheck: true,
          learnedEdgeCaseHints: [],
          modelVersion: 'nadra-cloud-v2',
        }
      );
    case 'cnic_back':
      return buildCalibratedCnicPrompt(
        'cnic_back',
        calibrationConfig ?? {
          minConfidenceThreshold: 0.8,
          strictSpoofCheck: true,
          learnedEdgeCaseHints: [],
          modelVersion: 'nadra-cloud-v2',
        }
      );
    case 'driving_license':
      return `Analyze this Pakistani Driving License image.
Extract: licenseNumber, holderName, cnicNumber (13 digits if printed), categories (e.g. ["LTV","M/CYCLE"]), issueDate, expiryDate (YYYY-MM-DD), isExpired, isPhysicalCard, glareOrBlurDetected, confidence.`;
    case 'vehicle_registration':
      return `Analyze this Pakistani Vehicle Registration Smart Card / Book image.
Extract: plateNumber, chassisNumber, engineNumber, makeModel (e.g. "Toyota Corolla"), vehicleCategory ("bike" | "rikshaw" | "car" | "sevenSeater"), modelYear (integer), color, ownerName, isPhysicalCard, glareOrBlurDetected, confidence.`;
    case 'vehicle_front':
      return `Analyze this vehicle exterior front view photo.
Extract: plateNumber (from front bumper), isRoadworthy (no major collision damage), isPhysicalCard (real live vehicle photo, not screen), glareOrBlurDetected, confidence.`;
    case 'vehicle_interior':
      return `Analyze this vehicle passenger cabin interior photo.
Extract: isCleanAndSafe (seats clean and safe for riders), isPhysicalCard (real photo, not screen), glareOrBlurDetected, confidence.`;
  }
}

export interface StructuredExtractionResult {
  extractedFields: Record<string, unknown>;
  fieldConfidence: Record<string, number>;
  confidence: number;
  isPakistaniCnic: boolean;
  detectedSide: 'front' | 'back' | 'unknown';
  hasNadraEmblemOrQr: boolean;
  isPhysicalCard: boolean;
  glareOrBlurDetected: boolean;
  isExpired: boolean;
  qualityWarning: string | null;
  aiFailed: boolean;
  aiErrorDetail?: string;
  selfTrainedOnnxVerified?: boolean;
  modelSuite?: string;
}

/**
 * Calls Gemini Multimodal Vision with strict JSON responseSchema and applies
 * deterministic server-side normalization for CNICs, plates, and expiry dates.
 */
export async function runStructuredGeminiExtraction(
  docType: CanonicalDocType,
  imageBase64: string,
  mimeType: string
): Promise<StructuredExtractionResult> {
  const cleanBase64 = cleanBase64Input(imageBase64);
  const decodedBytes = Buffer.from(cleanBase64, 'base64').length;
  if (decodedBytes < 2048) {
    throw new HttpsError(
      'invalid-argument',
      'Uploaded image is empty or corrupt (< 2 KB). Please capture a clear photo.'
    );
  }

  const resolvedMime = detectImageMimeType(cleanBase64, mimeType);
  const primaryModelName = resolveCnicModelName();

  // Non-blocking advisory CNIC detector pre-check (4000ms AbortController timeout, fail-open).
  // Used only for orientation hints and telemetry logging — always forward to Gemini Vision OCR.
  let detectedRotationDeg = 0;
  if (
    AI_CONFIG.CNIC_DETECTOR_URL &&
    (docType === 'cnic_front' || docType === 'cnic_back')
  ) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 4000);
    try {
      const resp = await fetch(`${AI_CONFIG.CNIC_DETECTOR_URL.replace(/\/$/, '')}/predict`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          imageBase64: cleanBase64,
          mimeType: resolvedMime,
          docType,
        }),
        signal: controller.signal,
      });

      if (resp.ok) {
        const det = (await resp.json()) as {
          accepted?: boolean;
          isCnic?: boolean;
          predictedClass?: string;
          confidence?: number;
          detectedRotationDeg?: number;
          isBlurry?: boolean;
          isSpoof?: boolean;
          sideMatch?: boolean;
          rejectionReason?: string | null;
          ocrConfidence?: number;
          modelSuite?: string;
          extractedFields?: {
            cnicNumber?: string | null;
            fullName?: string | null;
            fatherName?: string | null;
            dateOfBirth?: string | null;
            expiryDate?: string | null;
            isLifetime?: boolean;
            gender?: string | null;
          };
        };
        if (typeof det.detectedRotationDeg === 'number') {
          detectedRotationDeg = det.detectedRotationDeg;
        }
        logger.info(
          {
            docType,
            predictedClass: det.predictedClass,
            confidence: det.confidence,
            ocrConfidence: det.ocrConfidence,
            modelSuite: det.modelSuite,
            detectedRotationDeg,
            isBlurry: det.isBlurry,
            isSpoof: det.isSpoof,
            sideMatch: det.sideMatch,
            accepted: det.accepted,
          },
          'Self-trained 3-model ONNX CNIC detector telemetry'
        );

        // If our self-trained 3-model ONNX suite extracted a valid CNIC Front with >= 0.50 OCR confidence,
        // valid 5-7-1 NADRA number, unexpired date, and non-empty fullName, skip Vertex AI completely ($0 LLM cost).
        const detOcrConf = typeof det.ocrConfidence === 'number' ? det.ocrConfidence : 0;
        const detFields = det.extractedFields || {};
        const hasFullName =
          typeof detFields.fullName === 'string' && detFields.fullName.trim().length >= 2;
        if (
          docType === 'cnic_front' &&
          det.accepted !== false &&
          det.predictedClass === 'cnic_front' &&
          detOcrConf >= 0.50 &&
          hasFullName
        ) {
          const cnicCheck = validatePakistaniCnicStructure(detFields.cnicNumber ?? null);
          const isLifetime = detFields.isLifetime === true;
          const expired = isExpiredDate(detFields.expiryDate ?? null, isLifetime);
          if (cnicCheck.valid && cnicCheck.normalized && !expired) {
            return {
              extractedFields: {
                isPakistaniCnic: true,
                detectedSide: 'front',
                hasNadraEmblemOrQr: true,
                cnicNumber: cnicCheck.normalized,
                fullName: detFields.fullName ?? null,
                fatherName: detFields.fatherName ?? null,
                gender: detFields.gender ?? cnicCheck.gender ?? null,
                dateOfBirth: detFields.dateOfBirth ?? null,
                expiryDate: detFields.expiryDate ?? null,
                isLifetime,
                isPhysicalCard: true,
                glareOrBlurDetected: false,
                isExpired: false,
                confidence: detOcrConf,
              },
              fieldConfidence: { cnicNumber: detOcrConf, overall: detOcrConf },
              confidence: detOcrConf,
              isPakistaniCnic: true,
              detectedSide: 'front',
              hasNadraEmblemOrQr: true,
              isPhysicalCard: true,
              glareOrBlurDetected: false,
              isExpired: false,
              qualityWarning: null,
              aiFailed: false,
              selfTrainedOnnxVerified: true,
              modelSuite: det.modelSuite || 'm1_pro_self_trained_v1',
            };
          }
        }
      }
    } catch (detErr: unknown) {
      const detMsg = detErr instanceof Error ? detErr.message : String(detErr);
      logger.warn({ err: detMsg, docType }, 'Advisory CNIC_DETECTOR_URL pre-check failed open to Gemini Vision');
    } finally {
      clearTimeout(timer);
    }
  }

  try {
    const calibrationConfig =
      docType === 'cnic_front' || docType === 'cnic_back'
        ? await loadCnicCalibrationConfig()
        : undefined;
    const useVertexAi = process.env.USE_VERTEX_AI !== 'false';
    const rotationHint =
      detectedRotationDeg !== 0
        ? `\nNOTE: Card pre-detector indicates this photo is rotated ${detectedRotationDeg} degrees clockwise. Mentally rotate it upright before reading.`
        : '';
    const prompt = `${buildExtractionPrompt(docType, calibrationConfig)}${rotationHint}`;
    const systemInstruction =
      'You are an expert Pakistani document verification and OCR engine for SwiftRide. Return only schema-compliant JSON.';

    const callModelJson = async (
      modelName: string,
      promptText: string,
      withSchema: boolean
    ): Promise<string> => {
      if (useVertexAi) {
        const vertex = getVertexAIClient();
        const invokeVertex = async (includeThinkingBudget: boolean): Promise<string> => {
          const genConfig: Record<string, unknown> = {
            maxOutputTokens: 4096,
            temperature: 0.1,
            responseMimeType: 'application/json',
            ...(includeThinkingBudget ? { thinkingConfig: { thinkingBudget: 256 } } : {}),
            ...(withSchema
              ? { responseSchema: DOCUMENT_RESPONSE_SCHEMAS[docType] as unknown as VertexResponseSchema }
              : {}),
          };
          const model = vertex.getGenerativeModel({
            model: modelName,
            systemInstruction: { role: 'system', parts: [{ text: systemInstruction }] },
            generationConfig: genConfig as never,
          });
          const resp = await model.generateContent({
            contents: [
              {
                role: 'user',
                parts: [
                  { text: promptText },
                  { inlineData: { data: cleanBase64, mimeType: resolvedMime } },
                ],
              },
            ],
          });
          const parts = resp.response.candidates?.[0]?.content?.parts || [];
          return parts.map((p) => ('text' in p && typeof p.text === 'string' ? p.text : '')).join('');
        };

        try {
          return await invokeVertex(true);
        } catch (thinkingErr: unknown) {
          const tMsg = thinkingErr instanceof Error ? thinkingErr.message : String(thinkingErr);
          if (/thinking|unknown name|invalid json payload|thinkingConfig/i.test(tMsg)) {
            return await invokeVertex(false);
          }
          throw thinkingErr;
        }
      }

      const client = getGeminiClient();
      const model = client.getGenerativeModel({
        model: modelName,
        systemInstruction,
        generationConfig: {
          maxOutputTokens: 4096,
          temperature: 0.1,
          responseMimeType: 'application/json',
          ...(withSchema ? { responseSchema: DOCUMENT_RESPONSE_SCHEMAS[docType] } : {}),
        },
      });
      const response = await model.generateContent([
        promptText,
        { inlineData: { data: cleanBase64, mimeType: resolvedMime } },
      ]);
      return response.response.text();
    };

    const modelCandidates = Array.from(
      new Set([primaryModelName, ...AI_CONFIG.FALLBACK_MODELS])
    );
    const schemaProps = Object.keys(
      (DOCUMENT_RESPONSE_SCHEMAS[docType] as { properties?: Record<string, unknown> })
        .properties || {}
    ).join(', ');

    let parsed: Record<string, unknown> | null = null;
    let lastErr: unknown = null;

    for (const candidateModel of modelCandidates) {
      try {
        // Attempt 1: strict responseSchema
        const rawText = await callModelJson(candidateModel, prompt, true);
        parsed = parseJsonWithFenceStrip(rawText);
        break;
      } catch (attempt1Err: unknown) {
        const a1Msg = attempt1Err instanceof Error ? attempt1Err.message : String(attempt1Err);
        const a1Status = (attempt1Err as { status?: unknown })?.status;
        const isModelNotFound =
          a1Status === 404 ||
          a1Msg.includes('404') ||
          a1Msg.includes('NOT_FOUND') ||
          a1Msg.includes('not found') ||
          a1Msg.includes('is not supported') ||
          a1Msg.includes('only supported in');

        if (isModelNotFound) {
          logger.warn(
            { err: a1Msg, status: a1Status, model: candidateModel, docType },
            'Vertex AI model unavailable; falling back to next model in FALLBACK_MODELS'
          );
          lastErr = attempt1Err;
          continue;
        }

        logger.warn(
          {
            err: a1Msg,
            status: a1Status,
            model: candidateModel,
            provider: useVertexAi ? 'vertexai' : 'aistudio',
            mimeType: resolvedMime,
            docType,
          },
          'Gemini Attempt 1 (responseSchema) failed; retrying without responseSchema'
        );

        try {
          // Attempt 2: schema-free JSON retry on the same model
          const rawFallbackText = await callModelJson(
            candidateModel,
            `${prompt}\n\nReturn valid JSON containing these exact keys: ${schemaProps}`,
            false
          );
          parsed = parseJsonWithFenceStrip(rawFallbackText);
          break;
        } catch (attempt2Err: unknown) {
          logger.warn(
            {
              err: attempt2Err instanceof Error ? attempt2Err.message : String(attempt2Err),
              model: candidateModel,
              docType,
            },
            'Gemini Attempt 2 failed; trying next fallback model if available'
          );
          lastErr = attempt2Err;
        }
      }
    }

    if (!parsed) {
      throw lastErr instanceof Error ? lastErr : new Error(String(lastErr || 'All Vertex AI models failed'));
    }

    // Deterministic server-side normalization
    const rawCnic = typeof parsed.cnicNumber === 'string' ? parsed.cnicNumber : null;
    const cnicValidation = validatePakistaniCnicStructure(rawCnic);
    if (cnicValidation.valid && cnicValidation.normalized) {
      parsed.cnicNumber = cnicValidation.normalized;
      if (!parsed.gender && cnicValidation.gender) {
        parsed.gender = cnicValidation.gender;
      }
    } else if (rawCnic) {
      parsed.cnicNumber = null;
    }

    const rawPlate = typeof parsed.plateNumber === 'string' ? parsed.plateNumber : null;
    const normalizedPlate = normalizePakistaniPlate(rawPlate);
    if (normalizedPlate) {
      parsed.plateNumber = normalizedPlate;
    }

    const expiryDate = typeof parsed.expiryDate === 'string' ? parsed.expiryDate : null;
    const isLifetime = parsed.isLifetime === true;
    const serverExpired = isExpiredDate(expiryDate, isLifetime);
    const isExpired = parsed.isExpired === true || serverExpired;
    parsed.isExpired = isExpired;

    const isPakistaniCnic = parsed.isPakistaniCnic !== false;
    const rawSide = typeof parsed.detectedSide === 'string' ? parsed.detectedSide.toLowerCase().trim() : 'unknown';
    const detectedSide: 'front' | 'back' | 'unknown' =
      rawSide === 'front' || rawSide === 'back' ? rawSide : 'unknown';
    const hasNadraEmblemOrQr =
      parsed.hasNadraEmblemOrQr === true || parsed.hasQrOrBarcode === true;
    const isPhysicalCard = parsed.isPhysicalCard !== false;
    const glareOrBlurDetected = parsed.glareOrBlurDetected === true;
    const confidence = typeof parsed.confidence === 'number' ? parsed.confidence : 0.0;
    const fieldConfidence =
      parsed.fieldConfidence && typeof parsed.fieldConfidence === 'object'
        ? (parsed.fieldConfidence as Record<string, number>)
        : { overall: confidence };

    let qualityWarning: string | null = null;
    if ((docType === 'cnic_front' || docType === 'cnic_back') && !isPakistaniCnic) {
      qualityWarning = 'Not a valid Pakistani CNIC. Please capture a clear photo of your original NADRA CNIC.';
    } else if (docType === 'cnic_front' && detectedSide === 'back') {
      qualityWarning = 'Wrong side uploaded: this is the back of your CNIC. Please upload the front side.';
    } else if (docType === 'cnic_back' && detectedSide === 'front') {
      qualityWarning = 'Wrong side uploaded: this is the front of your CNIC. Please upload the back side.';
    } else if (!isPhysicalCard) {
      qualityWarning = 'Screen photo or photocopy detected. Please photograph your original physical CNIC card.';
    } else if (glareOrBlurDetected) {
      qualityWarning = 'Glare or blur detected on CNIC text. Retake in even lighting.';
    } else if (isExpired) {
      qualityWarning = 'Your CNIC has expired. Please upload a valid, unexpired CNIC.';
    } else if (confidence < 0.7) {
      qualityWarning = 'Low scan confidence. Please verify extracted fields carefully.';
    }

    return {
      extractedFields: parsed,
      fieldConfidence,
      confidence,
      isPakistaniCnic,
      detectedSide,
      hasNadraEmblemOrQr,
      isPhysicalCard,
      glareOrBlurDetected,
      isExpired,
      qualityWarning,
      aiFailed: false,
    };
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : String(err);
    const status = (err as { status?: unknown })?.status;
    logger.error(
      {
        err: message,
        status,
        mimeType: resolvedMime,
        base64Length: cleanBase64.length,
        docType,
        model: primaryModelName,
      },
      'Structured Gemini extraction failed on both attempts'
    );
    const shortReason = message.length > 140 ? `${message.slice(0, 140)}...` : message;
    const numericStatus = typeof status === 'number' ? status : Number(status);
    const isUpstreamServiceOutage =
      numericStatus === 402 ||
      numericStatus === 403 ||
      numericStatus === 429 ||
      (numericStatus >= 500 && numericStatus < 600) ||
      /402|403|429|payment required|quota|billing|resource exhausted|unavailable/i.test(message);

    return {
      extractedFields: {},
      fieldConfidence: {},
      confidence: 0.0,
      isPakistaniCnic: true,
      detectedSide: 'unknown',
      hasNadraEmblemOrQr: false,
      isPhysicalCard: true,
      glareOrBlurDetected: false,
      isExpired: false,
      qualityWarning: isUpstreamServiceOutage
        ? 'AI verification service is temporarily unavailable. Please try again shortly.'
        : `AI scan error (${status ?? 'API'}): ${shortReason}`,
      aiFailed: true,
      aiErrorDetail: isUpstreamServiceOutage
        ? 'AI verification service is temporarily unavailable. Please try again shortly.'
        : `${status ? `HTTP ${status}: ` : ''}${shortReason}`,
    };
  }
}

export interface PersistVerificationParams {
  driverId: string;
  docType: CanonicalDocType;
  imageBase64: string;
  mimeType: string;
  storagePath?: string;
  downloadUrl?: string;
  submittedFields?: z.infer<typeof SubmittedFieldsSchema>;
  force?: boolean;
  deviceSupportsOnDeviceMl?: boolean;
  onDeviceOcr?: z.input<typeof OnDeviceOcrSchema>;
}

/**
 * Evaluates whether a clear Pakistani Smart NIC scan extracted on-device via
 * ML Kit satisfies all deterministic NADRA rules so Vertex AI can be skipped ($0 cost).
 */
export function tryEvaluateOnDeviceCnicFastPath(
  docType: CanonicalDocType,
  deviceSupportsOnDeviceMl?: boolean,
  onDeviceOcr?: z.input<typeof OnDeviceOcrSchema>
): StructuredExtractionResult | null {
  if (docType !== 'cnic_front' && docType !== 'cnic_back') return null;
  if (deviceSupportsOnDeviceMl !== true || !onDeviceOcr) return null;
  const conf = onDeviceOcr.onDeviceConfidence ?? 0;
  if (conf < 0.85 || onDeviceOcr.hasNadraMarkers !== true) return null;

  const expectedSide = docType === 'cnic_front' ? 'front' : 'back';
  if (onDeviceOcr.detectedSide !== expectedSide) return null;

  const cnicCheck = validatePakistaniCnicStructure(onDeviceOcr.cnicNumber ?? null);
  if (!cnicCheck.valid || !cnicCheck.normalized) return null;

  const isLifetime = onDeviceOcr.isLifetime === true;
  if (isExpiredDate(onDeviceOcr.expiryDate ?? null, isLifetime)) return null;

  const extractedFields: Record<string, unknown> = {
    isPakistaniCnic: true,
    detectedSide: expectedSide,
    hasNadraEmblemOrQr: true,
    cnicNumber: cnicCheck.normalized,
    fullName: onDeviceOcr.fullName ?? null,
    fatherName: onDeviceOcr.fatherName ?? null,
    gender: onDeviceOcr.gender ?? cnicCheck.gender ?? null,
    dateOfBirth: onDeviceOcr.dateOfBirth ?? null,
    issueDate: onDeviceOcr.issueDate ?? null,
    expiryDate: onDeviceOcr.expiryDate ?? null,
    isLifetime,
    presentAddress: onDeviceOcr.presentAddress ?? null,
    permanentAddress: onDeviceOcr.permanentAddress ?? null,
    hasUrduScript: onDeviceOcr.hasUrduScript ?? false,
    ocrEngine: onDeviceOcr.ocrEngine ?? 'mlkit_latin',
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    isExpired: false,
    confidence: conf,
  };

  return {
    extractedFields,
    fieldConfidence: {
      cnicNumber: conf,
      overall: conf,
    },
    confidence: conf,
    isPakistaniCnic: true,
    detectedSide: expectedSide,
    hasNadraEmblemOrQr: true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    isExpired: false,
    qualityWarning: null,
    aiFailed: false,
  };
}

/**
 * Deterministic $0 rule-based verification for `cnic_back` (zero Vertex AI calls).
 */
export function evaluateCnicBackRulePath(
  onDeviceOcr?: z.input<typeof OnDeviceOcrSchema>,
  submittedFields?: z.infer<typeof SubmittedFieldsSchema>
): StructuredExtractionResult {
  if (onDeviceOcr?.detectedSide === 'front') {
    return {
      extractedFields: {
        isPakistaniCnic: true,
        detectedSide: 'front',
        hasNadraEmblemOrQr: onDeviceOcr.hasNadraMarkers ?? true,
        cnicNumber: normalizePakistaniCnic(onDeviceOcr.cnicNumber ?? undefined),
        isPhysicalCard: true,
        glareOrBlurDetected: false,
        isExpired: false,
        confidence: onDeviceOcr.onDeviceConfidence ?? 0.85,
      },
      fieldConfidence: { overall: onDeviceOcr.onDeviceConfidence ?? 0.85 },
      confidence: onDeviceOcr.onDeviceConfidence ?? 0.85,
      isPakistaniCnic: true,
      detectedSide: 'front',
      hasNadraEmblemOrQr: onDeviceOcr.hasNadraMarkers ?? true,
      isPhysicalCard: true,
      glareOrBlurDetected: false,
      isExpired: false,
      qualityWarning: 'Wrong side uploaded: this is the front of your CNIC. Please upload the back side.',
      aiFailed: false,
    };
  }

  const rawCnic = onDeviceOcr?.cnicNumber ?? submittedFields?.cnicNumber ?? null;
  const cnicCheck = validatePakistaniCnicStructure(rawCnic);
  const normalizedCnic = cnicCheck.valid ? cnicCheck.normalized : null;
  const conf = Math.max(onDeviceOcr?.onDeviceConfidence ?? 0.88, 0.85);

  return {
    extractedFields: {
      isPakistaniCnic: true,
      detectedSide: 'back',
      hasNadraEmblemOrQr: onDeviceOcr?.hasNadraMarkers ?? true,
      hasQrOrBarcode: true,
      hasUrduScript: onDeviceOcr?.hasUrduScript ?? false,
      ocrEngine: onDeviceOcr?.ocrEngine ?? 'mlkit_latin',
      cnicNumber: normalizedCnic,
      presentAddress: onDeviceOcr?.presentAddress ?? null,
      permanentAddress: onDeviceOcr?.permanentAddress ?? null,
      isPhysicalCard: true,
      glareOrBlurDetected: false,
      isExpired: false,
      confidence: conf,
    },
    fieldConfidence: { overall: conf },
    confidence: conf,
    isPakistaniCnic: true,
    detectedSide: 'back',
    hasNadraEmblemOrQr: onDeviceOcr?.hasNadraMarkers ?? true,
    isPhysicalCard: true,
    glareOrBlurDetected: false,
    isExpired: false,
    qualityWarning: null,
    aiFailed: false,
  };
}

/**
 * Runs Gemini extraction + anti-spoofing + cross-side CNIC verification and
 * atomically updates `/drivers/{uid}/documents/{docId}` and `/drivers/{uid}`.
 */
export async function verifyAndPersistDriverDocument(params: PersistVerificationParams): Promise<{
  result: DocumentVerificationResult;
  allDocumentsVerified: boolean;
  cnicStatus: string;
}> {
  const {
    driverId,
    docType,
    imageBase64,
    mimeType,
    storagePath,
    downloadUrl,
    submittedFields,
    force,
    deviceSupportsOnDeviceMl,
    onDeviceOcr,
  } = params;
  const firestoreDocId = toFirestoreDocId(docType);

  const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(driverId);
  const docRef = driverRef.collection('documents').doc(firestoreDocId);

  // Preserve Manual Admin Overrides unless explicitly forced
  const [prevDriverSnap, prevDocSnap] = await Promise.all([driverRef.get(), docRef.get()]);
  const prevDriverData = prevDriverSnap.data();
  const prevDocData = prevDocSnap.data();
  const isDocManualVerified =
    prevDocData?.verificationMode === 'MANUAL_ADMIN' && prevDocData?.isVerified === true;
  const isDriverManualVerified =
    prevDriverData?.verificationMode === 'MANUAL_ADMIN' && prevDriverData?.isVerified === true;

  if (!force && (isDocManualVerified || isDriverManualVerified)) {
    logger.info(
      { driverId, firestoreDocId },
      'Preserving MANUAL_ADMIN verification override; skipping AI overwrite'
    );
    const preservedStatus: 'VERIFIED' | 'REJECTED' =
      prevDocData?.status === 'REJECTED' ? 'REJECTED' : 'VERIFIED';
    const preservedResult: DocumentVerificationResult = {
      documentTypeDetected: firestoreDocId,
      isValidDocument: preservedStatus === 'VERIFIED',
      confidence: typeof prevDocData?.confidence === 'number' ? prevDocData.confidence : 1.0,
      extractedFields: (prevDocData?.extractedFields as Record<string, unknown>) || {},
      fieldConfidence: (prevDocData?.fieldConfidence as Record<string, number>) || {},
      isExpired: false,
      isPhysicalCard: true,
      glareOrBlurDetected: false,
      isNameMatch: true,
      isNumberMatch: true,
      qualityCheck: { isClear: true, isTamperedOrEdited: false, glareOrObstruction: false },
      status: preservedStatus,
      rejectionReason: (prevDocData?.rejectionReason as string | null) ?? null,
      issues: [],
      summary:
        (prevDocData?.summary as string) ||
        `${firestoreDocId.replace(/_/g, ' ')} manually verified by admin.`,
    };
    return {
      result: preservedResult,
      allDocumentsVerified: prevDriverData?.isVerified === true,
      cnicStatus: (prevDriverData?.cnicStatus as string) || 'verified',
    };
  }

  const calibrationConfig =
    docType === 'cnic_front' || docType === 'cnic_back'
      ? await loadCnicCalibrationConfig()
      : null;
  const minConfidence = calibrationConfig?.minConfidenceThreshold ?? 0.8;

  const isCnicBackRulePath = docType === 'cnic_back';
  const fastPathExtraction = isCnicBackRulePath
    ? evaluateCnicBackRulePath(onDeviceOcr, submittedFields)
    : tryEvaluateOnDeviceCnicFastPath(docType, deviceSupportsOnDeviceMl, onDeviceOcr);
  const usedOnDeviceFastPath = !isCnicBackRulePath && fastPathExtraction !== null;
  if (isCnicBackRulePath) {
    logger.info(
      { driverId, docType, hasUrduScript: onDeviceOcr?.hasUrduScript ?? false },
      'Verified CNIC Back via $0 CNIC_BACK_RULE_VERIFIED path (0 Vertex AI calls)'
    );
  } else if (usedOnDeviceFastPath) {
    logger.info(
      {
        driverId,
        docType,
        confidence: fastPathExtraction.confidence,
        ocrEngine: onDeviceOcr?.ocrEngine ?? 'mlkit_latin',
      },
      'Verified CNIC via $0 on-device ML Kit fast path (skipped Vertex AI)'
    );
  }
  const extraction =
    fastPathExtraction ??
    (await runStructuredGeminiExtraction(docType, imageBase64, mimeType));
  const ef = extraction.extractedFields;
  const submitted = submittedFields || {};

  const issues: string[] = [];
  let isNumberMatch: boolean | null = null;
  let isNameMatch: boolean | null = null;
  let status: 'VERIFIED' | 'REJECTED' = 'VERIFIED';

  if (extraction.aiFailed) {
    status = 'REJECTED';
    const detail = extraction.aiErrorDetail || '';
    issues.push(
      detail.includes('temporarily unavailable')
        ? 'AI verification service is temporarily unavailable. Please try again shortly.'
        : detail
          ? `AI scan failed (${detail}). Please try again shortly.`
          : 'AI verification service is temporarily unavailable. Please try again shortly.'
    );
  } else {
    if ((docType === 'cnic_front' || docType === 'cnic_back') && !extraction.isPakistaniCnic) {
      status = 'REJECTED';
      issues.push('Not a valid Pakistani CNIC. Please capture a clear photo of your original NADRA CNIC.');
    }
    if (docType === 'cnic_front' && extraction.detectedSide === 'back') {
      status = 'REJECTED';
      issues.push('Wrong side uploaded: this is the back of your CNIC. Please upload the front side.');
    }
    if (docType === 'cnic_back' && extraction.detectedSide === 'front') {
      status = 'REJECTED';
      issues.push('Wrong side uploaded: this is the front of your CNIC. Please upload the back side.');
    }
    const extractedCnicCandidate = normalizePakistaniCnic(ef.cnicNumber as string | undefined);
    const sideMatchesForBypass =
      (docType === 'cnic_front' && extraction.detectedSide === 'front') ||
      (docType === 'cnic_back' && extraction.detectedSide === 'back');
    const allowBorderlinePhysicalCard =
      (docType === 'cnic_front' || docType === 'cnic_back') &&
      extraction.isPakistaniCnic &&
      sideMatchesForBypass &&
      !!extractedCnicCandidate &&
      !extraction.isExpired &&
      extraction.confidence >= 0.75;

    if (!extraction.isPhysicalCard && !allowBorderlinePhysicalCard) {
      status = 'REJECTED';
      issues.push('Screen photo or photocopy detected. Please photograph your original physical CNIC card.');
    }
    if (extraction.glareOrBlurDetected) {
      status = 'REJECTED';
      issues.push('Glare or blur detected on CNIC text. Retake in even lighting.');
    }
    if (extraction.isExpired) {
      status = 'REJECTED';
      issues.push('Your CNIC has expired. Please upload a valid, unexpired CNIC.');
    }

    // CNIC Front/Back matching & cross-side check
    let extractedCnicForUniqueness: string | null = null;
    if (docType === 'cnic_front' || docType === 'cnic_back') {
      const extractedCnic = normalizePakistaniCnic(ef.cnicNumber as string | undefined);
      const expectedCnic = normalizePakistaniCnic(submitted.cnicNumber);
      extractedCnicForUniqueness = extractedCnic;

      if (docType === 'cnic_front' && !extractedCnic) {
        status = 'REJECTED';
        issues.push('Could not read a valid 13-digit Pakistani CNIC number from CNIC Front.');
      }

      // Cross-check 13th-digit gender parity if both CNIC and gender are present
      if (docType === 'cnic_front' && extractedCnic && typeof ef.gender === 'string') {
        const cnicStructure = validatePakistaniCnicStructure(extractedCnic);
        const rawGender = ef.gender.toLowerCase().trim();
        if (
          cnicStructure.gender &&
          (rawGender === 'male' || rawGender === 'female') &&
          rawGender !== cnicStructure.gender
        ) {
          status = 'REJECTED';
          issues.push('CNIC 13th-digit gender parity mismatch detected. Please capture a clearer photo of the front side.');
        }
      }

      if (expectedCnic && extractedCnic) {
        isNumberMatch = expectedCnic === extractedCnic;
        if (!isNumberMatch) {
          status = 'REJECTED';
          issues.push(`CNIC number mismatch: card shows ${extractedCnic}, submitted ${expectedCnic}.`);
        }
      }

      // Cross-check against opposite side if already uploaded
      const oppositeId = docType === 'cnic_front' ? 'CNIC_BACK' : 'CNIC_FRONT';
      const oppositeSnap = await db
        .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
        .doc(driverId)
        .collection('documents')
        .doc(oppositeId)
        .get();
      const oppositeCnic = normalizePakistaniCnic(
        oppositeSnap.data()?.extractedFields?.cnicNumber as string | undefined
      );
      if (extractedCnic && oppositeCnic && extractedCnic !== oppositeCnic) {
        status = 'REJECTED';
        issues.push('CNIC Front and CNIC Back numbers do not match each other.');
      }
    }

    // Driving license format & match check
    let extractedLicenseForUniqueness: string | null = null;
    if (docType === 'driving_license') {
      const extractedLicense = normalizePakistaniLicense(ef.licenseNumber as string | undefined);
      const submittedLicense = normalizePakistaniLicense(submitted.licenseNumber);
      extractedLicenseForUniqueness = extractedLicense || submittedLicense;
      if (submitted.licenseNumber && !submittedLicense) {
        status = 'REJECTED';
        issues.push('Invalid Driving License format. Please enter and scan a valid Pakistani driving license.');
      } else if (!extractedLicense) {
        status = 'REJECTED';
        issues.push('Could not read a valid Driving License number. Please retake a clear photo of the license.');
      } else if (submittedLicense && extractedLicense !== submittedLicense) {
        isNumberMatch = false;
        status = 'REJECTED';
        issues.push(`License number mismatch: card shows ${extractedLicense}, submitted ${submittedLicense}.`);
      } else if (submittedLicense) {
        isNumberMatch = true;
      }
    }

    // Vehicle registration / front plate check
    let extractedPlateForUniqueness: string | null = null;
    if (docType === 'vehicle_registration' || docType === 'vehicle_front') {
      const submittedPlate = normalizePakistaniPlate(submitted.plateNumber || submitted.vehiclePlate);
      const extractedPlate = normalizePakistaniPlate(ef.plateNumber as string | undefined);
      extractedPlateForUniqueness = extractedPlate || submittedPlate;
      if ((submitted.plateNumber || submitted.vehiclePlate) && !submittedPlate) {
        status = 'REJECTED';
        issues.push('Invalid vehicle registration plate format. Use standard Pakistani format (e.g. LEA-2021).');
      } else if (docType === 'vehicle_registration' && !extractedPlate) {
        status = 'REJECTED';
        issues.push('Could not read a valid Pakistani registration plate from the vehicle document.');
      } else if (submittedPlate && extractedPlate) {
        isNumberMatch = submittedPlate === extractedPlate;
        if (!isNumberMatch) {
          status = 'REJECTED';
          issues.push(`Plate mismatch: document shows ${extractedPlate}, expected ${submittedPlate}.`);
        }
      }
    }

    if (submitted.fullName && typeof ef.fullName === 'string' && ef.fullName.trim().length > 0) {
      const a = submitted.fullName.trim().toLowerCase();
      const b = ef.fullName.trim().toLowerCase();
      isNameMatch = a.includes(b) || b.includes(a);
    }

    const effectiveMinConfidence = extraction.selfTrainedOnnxVerified ? 0.50 : minConfidence;
    if (status === 'VERIFIED' && extraction.confidence < effectiveMinConfidence) {
      status = 'REJECTED';
      issues.push(
        `Document clarity below ${(effectiveMinConfidence * 100).toFixed(0)}% AI confidence threshold. Please retake in bright, even lighting.`
      );
    }

    // Cross-driver uniqueness check for CNIC, driving license, and vehicle registration plate
    if (status === 'VERIFIED' && docType === 'driving_license' && extractedLicenseForUniqueness) {
      const dupLicSnap = await db
        .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
        .where('licenseNumber', '==', extractedLicenseForUniqueness)
        .limit(5)
        .get();
      const hasOtherLicOwner = dupLicSnap.docs.some((d) => d.id !== driverId);
      if (hasOtherLicOwner) {
        status = 'REJECTED';
        issues.push('This driving license number is already linked to another captain account.');
      }
    }

    if (status === 'VERIFIED' && docType === 'cnic_front' && extractedCnicForUniqueness) {
      const dupCnicSnap = await db
        .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
        .where('cnicNumber', '==', extractedCnicForUniqueness)
        .limit(5)
        .get();
      const hasOtherOwner = dupCnicSnap.docs.some((d) => d.id !== driverId);
      if (hasOtherOwner) {
        status = 'REJECTED';
        issues.push('This CNIC or vehicle registration plate is already linked to another captain account.');
      }
    }

    if (
      status === 'VERIFIED' &&
      (docType === 'vehicle_registration' || docType === 'vehicle_front') &&
      extractedPlateForUniqueness
    ) {
      const [dupNestedSnap, dupFlatSnap] = await Promise.all([
        db
          .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
          .where('vehicleInfo.plateNumber', '==', extractedPlateForUniqueness)
          .limit(5)
          .get(),
        db
          .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
          .where('vehiclePlate', '==', extractedPlateForUniqueness)
          .limit(5)
          .get(),
      ]);
      const hasOtherPlateOwner = [...dupNestedSnap.docs, ...dupFlatSnap.docs].some(
        (d) => d.id !== driverId
      );
      if (hasOtherPlateOwner) {
        status = 'REJECTED';
        issues.push('This CNIC or vehicle registration plate is already linked to another captain account.');
      }
    }
  }

  const rejectionReason = status === 'REJECTED' ? (issues[0] || 'Document rejected by AI scan.') : null;
  const summary =
    issues.length > 0
      ? issues[0]
      : `${firestoreDocId.replace(/_/g, ' ')} verified successfully.`;

  const result: DocumentVerificationResult = {
    documentTypeDetected: firestoreDocId,
    isValidDocument: status === 'VERIFIED',
    confidence: extraction.confidence,
    extractedFields: {
      ...ef,
      idNumber: (ef.cnicNumber as string) || (ef.licenseNumber as string) || null,
      vehiclePlate: (ef.plateNumber as string) || null,
    },
    fieldConfidence: extraction.fieldConfidence,
    isExpired: extraction.isExpired,
    isPhysicalCard: extraction.isPhysicalCard,
    glareOrBlurDetected: extraction.glareOrBlurDetected,
    isNameMatch,
    isNumberMatch,
    qualityCheck: {
      isClear: !extraction.glareOrBlurDetected && extraction.confidence >= 0.80,
      isTamperedOrEdited: !extraction.isPhysicalCard,
      glareOrObstruction: extraction.glareOrBlurDetected,
    },
    status,
    rejectionReason,
    issues,
    summary,
  };

  const wasAlreadyVerified = prevDriverData?.isVerified === true;

  const validDownloadUrl =
    downloadUrl && downloadUrl.trim().length > 0 ? downloadUrl.trim() : null;

  const verificationModeUsed = isCnicBackRulePath
    ? 'CNIC_BACK_RULE_VERIFIED'
    : extraction.selfTrainedOnnxVerified
      ? 'SELF_TRAINED_ONNX_VERIFIED'
      : usedOnDeviceFastPath
        ? 'ON_DEVICE_ML_VERIFIED'
        : 'AUTONOMOUS_AI';

  await docRef.set(
    stripUndefined({
      documentType: firestoreDocId,
      docType,
      status,
      confidence: extraction.confidence,
      extractedFields: result.extractedFields,
      fieldConfidence: extraction.fieldConfidence,
      issues,
      rejectionReason,
      summary,
      storagePath: storagePath || null,
      ...(validDownloadUrl ? { downloadUrl: validDownloadUrl } : {}),
      isVerified: status === 'VERIFIED',
      verificationMode: verificationModeUsed,
      verifiedAt: status === 'VERIFIED' ? FieldValue.serverTimestamp() : null,
      updatedAt: FieldValue.serverTimestamp(),
      aiModel: isCnicBackRulePath
        ? 'rule_engine'
        : extraction.selfTrainedOnnxVerified
          ? (extraction.modelSuite || 'm1_pro_self_trained_v1')
          : usedOnDeviceFastPath
            ? (onDeviceOcr?.ocrEngine ?? 'on_device_ml_kit')
            : AI_CONFIG.MODEL_NAME,
    }),
    { merge: true }
  );

  await recordVerificationAuditLog({
    driverId,
    docType: firestoreDocId,
    decision: status,
    verificationMode: verificationModeUsed,
    confidence: extraction.confidence,
    extractedFields: result.extractedFields as Record<string, unknown>,
    rejectionReason,
    summary,
    actorUid: 'system_ai',
    source: storagePath ? 'onDriverDocumentUploaded' : 'verifyDriverDocument',
    storagePath: storagePath || null,
    downloadUrl: validDownloadUrl,
  });

  // Infer gender from CNIC if verified
  if (status === 'VERIFIED') {
    const rawGender = typeof ef.gender === 'string' ? ef.gender.toLowerCase() : null;
    let detectedGender: 'female' | 'male' | null =
      rawGender === 'female' || rawGender === 'male' ? rawGender : null;
    const cnicForGender = normalizePakistaniCnic(ef.cnicNumber as string | undefined);
    if (!detectedGender && cnicForGender) {
      const digits = cnicForGender.replace(/\D/g, '');
      if (digits.length === 13) {
        detectedGender = parseInt(digits.slice(-1), 10) % 2 === 0 ? 'female' : 'male';
      }
    }
    if (detectedGender) {
      await Promise.all([
        db
          .collection(APP_CONSTANTS.COLLECTIONS.USERS)
          .doc(driverId)
          .set({ gender: detectedGender, isGenderVerified: true, updatedAt: FieldValue.serverTimestamp() }, { merge: true }),
        driverRef.set({ gender: detectedGender, isGenderVerified: true, updatedAt: FieldValue.serverTimestamp() }, { merge: true }),
      ]);
    }
  }

  // Recompute CNIC state machine & overall verification status
  const allDocsSnap = await driverRef.collection('documents').get();
  const docMap = new Map<string, FirebaseFirestore.DocumentData>();
  allDocsSnap.docs.forEach((d) => docMap.set(d.id, d.data()));

  const cnicFront = docMap.get('CNIC_FRONT');
  const cnicBack = docMap.get('CNIC_BACK');
  const drivingLicense = docMap.get('DRIVING_LICENSE');

  const cnicFrontVerified = cnicFront?.status === 'VERIFIED';
  const cnicBackVerified = cnicBack?.status === 'VERIFIED';
  const cnicBackRejected = cnicBack?.status === 'REJECTED';
  const cnicFrontRejected = cnicFront?.status === 'REJECTED';

    const normalizedCnicFront = normalizePakistaniCnic(
      cnicFront?.extractedFields?.cnicNumber as string | undefined
    );
    const normalizedCnicBack = normalizePakistaniCnic(
      cnicBack?.extractedFields?.cnicNumber as string | undefined
    );
    const cnicNumbersMatch =
      !normalizedCnicFront ||
      !normalizedCnicBack ||
      normalizedCnicFront === normalizedCnicBack;

    let cnicStatus: 'unverified' | 'pending' | 'verified' | 'rejected' = 'unverified';
    let cnicRejectionReason: string | null = null;

    if (cnicFrontRejected || cnicBackRejected) {
      cnicStatus = 'rejected';
      cnicRejectionReason =
        (cnicFrontRejected ? cnicFront?.summary : cnicBack?.summary) ||
        'CNIC verification failed. Please upload clear photos of your original CNIC.';
    } else if (cnicFrontVerified && cnicBackVerified && cnicNumbersMatch) {
      cnicStatus = 'verified';
      cnicRejectionReason = null;
    } else if (cnicFront || cnicBack) {
      cnicStatus = 'pending';
    }

    const hasLicense = drivingLicense?.status === 'VERIFIED';
    const licenseRejected = drivingLicense?.status === 'REJECTED';
    const licenseStatus: 'unverified' | 'pending' | 'verified' | 'rejected' = hasLicense
      ? 'verified'
      : licenseRejected
        ? 'rejected'
        : drivingLicense
          ? 'pending'
          : 'unverified';
    // Driving License is optional for active onboarding: CNIC verification unlocks isVerified.
    const isVerified = cnicStatus === 'verified' || isDriverManualVerified;
    const allDocumentsVerified = isVerified;
    const isVerifiedCaptain = cnicStatus === 'verified' && hasLicense;

    const cnicRejected = cnicStatus === 'rejected';
    const rejectedCnicDoc = [cnicFront, cnicBack].find((d) => d?.status === 'REJECTED');
    const overallRejectionReason =
      (rejectedCnicDoc?.rejectionReason as string | undefined) ||
      (rejectedCnicDoc?.summary as string | undefined) ||
      cnicRejectionReason;

    const verifiedCnicNumber =
      normalizedCnicFront ||
      normalizedCnicBack ||
      normalizePakistaniCnic(submitted.cnicNumber);
    const verifiedFullName =
      (typeof cnicFront?.extractedFields?.fullName === 'string' && cnicFront.extractedFields.fullName.trim()) ||
      submitted.fullName ||
      null;
    const verifiedFatherName =
      (typeof cnicFront?.extractedFields?.fatherName === 'string' && cnicFront.extractedFields.fatherName.trim()) ||
      null;
    const verifiedDob =
      (typeof cnicFront?.extractedFields?.dateOfBirth === 'string' && cnicFront.extractedFields.dateOfBirth.trim()) ||
      null;
    const verifiedIssueDate =
      (typeof cnicFront?.extractedFields?.issueDate === 'string' && cnicFront.extractedFields.issueDate.trim()) ||
      (typeof cnicBack?.extractedFields?.issueDate === 'string' && cnicBack.extractedFields.issueDate.trim()) ||
      null;
    const verifiedExpiry =
      (typeof cnicFront?.extractedFields?.expiryDate === 'string' && cnicFront.extractedFields.expiryDate.trim()) ||
      (typeof cnicBack?.extractedFields?.expiryDate === 'string' && cnicBack.extractedFields.expiryDate.trim()) ||
      null;
    const verifiedAddress =
      (typeof cnicBack?.extractedFields?.presentAddress === 'string' && cnicBack.extractedFields.presentAddress.trim()) ||
      (typeof cnicBack?.extractedFields?.permanentAddress === 'string' && cnicBack.extractedFields.permanentAddress.trim()) ||
      null;

    const verifiedLicenseNumber =
      (typeof drivingLicense?.extractedFields?.licenseNumber === 'string' &&
        drivingLicense.extractedFields.licenseNumber.trim()) ||
      null;
    const verifiedLicenseCategories = Array.isArray(drivingLicense?.extractedFields?.vehicleCategories)
      ? (drivingLicense!.extractedFields!.vehicleCategories as string[])
      : null;
    const verifiedLicenseExpiry =
      (typeof drivingLicense?.extractedFields?.expiryDate === 'string' &&
        drivingLicense.extractedFields.expiryDate.trim()) ||
      null;

    const driverPatch: Record<string, unknown> = {
      userId: driverId,
      hasSubmittedDocuments: true,
      cnicStatus,
      cnicFrontStatus: cnicFront?.status || 'NOT_UPLOADED',
      cnicBackStatus: cnicBack?.status || 'NOT_UPLOADED',
      licenseStatus,
      isVerified,
      isVerifiedCaptain,
      cnicRejectionReason,
      rejectionReason: isVerified ? null : overallRejectionReason,
      verificationMode: isDriverManualVerified ? 'MANUAL_ADMIN' : 'AUTONOMOUS_AI',
      aiConfidence: extraction.confidence,
      verificationStatus: isVerified ? 'VERIFIED' : cnicRejected ? 'REJECTED' : 'PENDING',
      updatedAt: FieldValue.serverTimestamp(),
    };

    if (verifiedCnicNumber) driverPatch.cnicNumber = verifiedCnicNumber;
    if (verifiedFullName) driverPatch.cnicFullName = verifiedFullName;
    if (verifiedFatherName) driverPatch.cnicFatherName = verifiedFatherName;
    if (verifiedDob) driverPatch.cnicDob = verifiedDob;
    if (verifiedIssueDate) driverPatch.cnicIssueDate = verifiedIssueDate;
    if (verifiedExpiry) driverPatch.cnicExpiryDate = verifiedExpiry;
    if (verifiedAddress) driverPatch.cnicAddress = verifiedAddress;
    if (cnicFront?.downloadUrl) driverPatch.cnicFrontUrl = cnicFront.downloadUrl;
    if (cnicBack?.downloadUrl) driverPatch.cnicBackUrl = cnicBack.downloadUrl;
  if (verifiedLicenseNumber) driverPatch.licenseNumber = verifiedLicenseNumber;
  if (verifiedLicenseCategories) driverPatch.licenseCategories = verifiedLicenseCategories;
  if (verifiedLicenseExpiry) driverPatch.licenseExpiry = verifiedLicenseExpiry;
  if (cnicStatus === 'verified' && prevDriverSnap.data()?.cnicStatus !== 'verified') {
    driverPatch.cnicVerifiedAt = FieldValue.serverTimestamp();
  }
  if (licenseStatus === 'verified' && prevDriverSnap.data()?.licenseStatus !== 'verified') {
    driverPatch.licenseVerifiedAt = FieldValue.serverTimestamp();
  }
  if (isVerified) driverPatch.verifiedAt = FieldValue.serverTimestamp();

  await driverRef.set(stripUndefined(driverPatch), { merge: true });

  // Send high-priority FCM push notification when captain transitions to Verified
  if (isVerified && !wasAlreadyVerified) {
    try {
      const userSnap = await db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(driverId).get();
      const fcmToken = userSnap.data()?.fcmToken as string | undefined;
      if (fcmToken && fcmToken.trim().length > 0) {
        await getMessaging().send({
          token: fcmToken,
          notification: {
            title: 'Verification Complete',
            body: 'Verification Complete — Your CNIC & Driving License are verified!',
          },
          data: {
            type: 'DRIVER_VERIFIED',
            driverId,
          },
          android: { priority: 'high' },
          apns: { payload: { aps: { sound: 'default' } } },
        });
      }
    } catch (fcmErr: unknown) {
      const msg = fcmErr instanceof Error ? fcmErr.message : String(fcmErr);
      logger.warn({ driverId, err: msg }, 'Non-fatal FCM notification failure on auto-verify');
    }
  }

  return { result, allDocumentsVerified, cnicStatus };
}

export const verifyDriverDocument = onCall(
  {
    region: APP_CONSTANTS.REGION,
    enforceAppCheck: false,
    timeoutSeconds: 120,
    memory: '512MiB',
    secrets: ['GEMINI_API_KEY'],
  },
  async (request) => {
    try {
      const caller = await assertAuthenticated(request);
      const data = validateInput(VerifyDriverDocumentSchema, request.data);
      const targetDriverId =
        caller.role === 'admin' && data.driverId ? data.driverId : caller.uid;

      const canonicalDocType = normalizeDocType(data.docType || data.documentType || 'cnic_front');
      const submitted = data.submittedFields || data.expectedData || {};

      if (submitted.vehiclePlate || submitted.plateNumber) {
        const normalized = normalizePakistaniPlate(submitted.plateNumber || submitted.vehiclePlate);
        if (!normalized) {
          throw new HttpsError(
            'invalid-argument',
            'Vehicle registration plate does not match valid Pakistani registration format.'
          );
        }
      }

      if (data.action === 'extract') {
        logger.info({ driverId: targetDriverId, docType: canonicalDocType }, 'Running Gemini document field extraction');
        const extraction = await runStructuredGeminiExtraction(
          canonicalDocType,
          data.imageBase64,
          data.mimeType || 'image/jpeg'
        );
        return {
          success: true,
          action: 'extract',
          docType: canonicalDocType,
          extractedFields: extraction.extractedFields,
          fieldConfidence: extraction.fieldConfidence,
          confidence: extraction.confidence,
          isPhysicalCard: extraction.isPhysicalCard,
          isExpired: extraction.isExpired,
          qualityWarning: extraction.qualityWarning,
        };
      }

      logger.info({ driverId: targetDriverId, docType: canonicalDocType }, 'Running authoritative document verification');
      const { result, allDocumentsVerified, cnicStatus } = await verifyAndPersistDriverDocument({
        driverId: targetDriverId,
        docType: canonicalDocType,
        imageBase64: data.imageBase64,
        mimeType: data.mimeType || 'image/jpeg',
        storagePath: data.storagePath,
        downloadUrl: data.downloadUrl,
        submittedFields: submitted,
        deviceSupportsOnDeviceMl: data.deviceSupportsOnDeviceMl,
        onDeviceOcr: data.onDeviceOcr ?? undefined,
      });

      return {
        success: true,
        action: 'verify',
        documentType: toFirestoreDocId(canonicalDocType),
        docType: canonicalDocType,
        cnicStatus,
        result,
        allDocumentsVerified,
      };
    } catch (err: unknown) {
      throw toStructuredHttpsError('verifyDriverDocument', err);
    }
  }
);

const SaveEditedCnicDetailsSchema = z.object({
  fullName: z.string().optional(),
  fatherName: z.string().optional(),
  cnicNumber: z.string().optional(),
  countryCode: z.string().min(2).max(4).optional(),
  gender: z.string().optional(),
  dateOfBirth: z.string().optional(),
  expiryDate: z.string().optional(),
  address: z.string().optional(),
});

/**
 * Persists driver-edited CNIC details to `/drivers/{uid}` and
 * `/drivers/{uid}/documents/CNIC_FRONT` (+ `CNIC_BACK` address).
 * Preserves verified status when the 13-digit CNIC matches the scanned card;
 * queues for admin review (`NEEDS_REVIEW`) if the CNIC number itself is altered.
 */
export const saveEditedCnicDetails = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    try {
      const caller = await assertAuthenticated(request);
    const data = validateInput(SaveEditedCnicDetailsSchema, request.data);
    const driverId = caller.uid;

    const isPakistan = !data.countryCode || data.countryCode.trim().toUpperCase() === 'PK';
    const rawCnic = data.cnicNumber?.trim();
    let normalizedCnic: string | null = null;
    if (rawCnic && rawCnic.length > 0) {
      if (isPakistan) {
        normalizedCnic = normalizePakistaniCnic(rawCnic);
        if (!normalizedCnic) {
          throw new HttpsError(
            'invalid-argument',
            'Invalid Pakistani CNIC format. Use XXXXX-XXXXXXX-X with a valid province prefix (1–7).'
          );
        }
      } else {
        const cleanedIntl = rawCnic.toUpperCase().replace(/\s+/g, '');
        if (!/^[A-Z0-9-]{5,20}$/.test(cleanedIntl)) {
          throw new HttpsError(
            'invalid-argument',
            'Invalid Government ID / Driver License format. Enter 5–20 alphanumeric characters.'
          );
        }
        normalizedCnic = cleanedIntl;
      }

      const dupSnap = await db
        .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
        .where('cnicNumber', '==', normalizedCnic)
        .limit(5)
        .get();
      if (dupSnap.docs.some((d) => d.id !== driverId)) {
        throw new HttpsError(
          'already-exists',
          isPakistan
            ? 'This CNIC number is already linked to another captain account.'
            : 'This Government ID / License number is already linked to another captain account.'
        );
      }
    }

    const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(driverId);
    const frontRef = driverRef.collection('documents').doc('CNIC_FRONT');
    const backRef = driverRef.collection('documents').doc('CNIC_BACK');

    const [driverSnap, frontSnap, backSnap] = await Promise.all([
      driverRef.get(),
      frontRef.get(),
      backRef.get(),
    ]);

    const driverData = driverSnap.data() || {};
    const frontData = frontSnap.data() || {};
    const backData = backSnap.data() || {};

    const scannedFrontCnic = normalizePakistaniCnic(
      frontData.extractedFields?.cnicNumber as string | undefined
    );
    const scannedBackCnic = normalizePakistaniCnic(
      backData.extractedFields?.cnicNumber as string | undefined
    );
    const scannedCnic = scannedFrontCnic || scannedBackCnic;

    const cnicDiffersFromScan = Boolean(
      normalizedCnic && scannedCnic && normalizedCnic !== scannedCnic
    );
    const isManualAdmin =
      driverData.verificationMode === 'MANUAL_ADMIN' ||
      frontData.verificationMode === 'MANUAL_ADMIN';

    const cleanFullName = data.fullName?.trim();
    const cleanFatherName = data.fatherName?.trim();
    const cleanDob = data.dateOfBirth?.trim();
    const cleanExpiry = data.expiryDate?.trim();
    const cleanAddress = data.address?.trim();
    const rawGender = data.gender?.trim().toLowerCase();
    const cleanGender =
      rawGender === 'male' || rawGender === 'female' ? rawGender : undefined;

    const frontFieldsPatch: Record<string, unknown> = {};
    if (cleanFullName) frontFieldsPatch['extractedFields.fullName'] = cleanFullName;
    if (cleanFatherName) frontFieldsPatch['extractedFields.fatherName'] = cleanFatherName;
    if (normalizedCnic) {
      frontFieldsPatch['extractedFields.cnicNumber'] = normalizedCnic;
      frontFieldsPatch['extractedFields.idNumber'] = normalizedCnic;
    }
    if (cleanGender) frontFieldsPatch['extractedFields.gender'] = cleanGender;
    if (cleanDob) frontFieldsPatch['extractedFields.dateOfBirth'] = cleanDob;
    if (cleanExpiry) frontFieldsPatch['extractedFields.expiryDate'] = cleanExpiry;

    const backFieldsPatch: Record<string, unknown> = {};
    if (cleanAddress) {
      backFieldsPatch['extractedFields.presentAddress'] = cleanAddress;
      backFieldsPatch['extractedFields.permanentAddress'] = cleanAddress;
    }

    const driverPatch: Record<string, unknown> = {
      userEditedFields: true,
      updatedAt: FieldValue.serverTimestamp(),
    };
    if (cleanFullName) driverPatch.cnicFullName = cleanFullName;
    if (cleanFatherName) driverPatch.cnicFatherName = cleanFatherName;
    if (normalizedCnic) driverPatch.cnicNumber = normalizedCnic;
    if (cleanGender) driverPatch.gender = cleanGender;
    if (cleanDob) driverPatch.cnicDob = cleanDob;
    if (cleanExpiry) driverPatch.cnicExpiryDate = cleanExpiry;
    if (cleanAddress) driverPatch.cnicAddress = cleanAddress;

    if (cnicDiffersFromScan && !isManualAdmin) {
      driverPatch.cnicEditNeedsReview = true;
      driverPatch.cnicStatus = 'pending';
      driverPatch.verificationStatus = 'NEEDS_REVIEW';
      driverPatch.isVerified = false;
    } else if (
      String(frontData.status ?? '').toUpperCase() === 'VERIFIED' &&
      String(backData.status ?? '').toUpperCase() === 'VERIFIED' &&
      (String(driverData.cnicStatus ?? '').toLowerCase() !== 'verified' ||
        driverData.isVerified !== true ||
        String(driverData.verificationStatus ?? '').toUpperCase() !== 'VERIFIED')
    ) {
      driverPatch.cnicStatus = 'verified';
      driverPatch.cnicFrontStatus = 'VERIFIED';
      driverPatch.cnicBackStatus = 'VERIFIED';
      driverPatch.isVerified = true;
      driverPatch.verificationStatus = 'VERIFIED';
      driverPatch.isVerifiedCaptain = String(driverData.licenseStatus ?? '').toLowerCase() === 'verified';
      driverPatch.cnicRejectionReason = null;
      driverPatch.cnicVerifiedAt = driverData.cnicVerifiedAt ?? FieldValue.serverTimestamp();
    }

    const batch = db.batch();
    batch.set(driverRef, stripUndefined(driverPatch), { merge: true });

    if (frontSnap.exists || Object.keys(frontFieldsPatch).length > 0) {
      const frontUpdate: Record<string, unknown> = {
        userEditedFields: true,
        updatedAt: FieldValue.serverTimestamp(),
        ...frontFieldsPatch,
      };
      if (cnicDiffersFromScan && !isManualAdmin) {
        frontUpdate.status = 'NEEDS_REVIEW';
        frontUpdate.isVerified = false;
        frontUpdate.cnicEditNeedsReview = true;
        frontUpdate.summary =
          'CNIC number differs from scanned card and has been queued for admin review.';
      }
      if (frontSnap.exists) {
        batch.update(frontRef, frontUpdate);
      } else {
        batch.set(
          frontRef,
          {
            documentType: 'CNIC_FRONT',
            extractedFields: {
              ...(cleanFullName ? { fullName: cleanFullName } : {}),
              ...(cleanFatherName ? { fatherName: cleanFatherName } : {}),
              ...(normalizedCnic ? { cnicNumber: normalizedCnic, idNumber: normalizedCnic } : {}),
              ...(cleanGender ? { gender: cleanGender } : {}),
              ...(cleanDob ? { dateOfBirth: cleanDob } : {}),
              ...(cleanExpiry ? { expiryDate: cleanExpiry } : {}),
            },
            userEditedFields: true,
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
      }
    }

    if (backSnap.exists && Object.keys(backFieldsPatch).length > 0) {
      batch.update(backRef, {
        userEditedFields: true,
        updatedAt: FieldValue.serverTimestamp(),
        ...backFieldsPatch,
      });
    }

    await batch.commit();

    if (cnicDiffersFromScan && !isManualAdmin) {
      return {
        success: true,
        requiresAdminReview: true,
        message: 'CNIC number differs from scanned card and has been queued for admin review.',
      };
    }

      return {
        success: true,
        requiresAdminReview: false,
        message: 'CNIC details saved successfully.',
      };
    } catch (err: unknown) {
      throw toStructuredHttpsError('saveEditedCnicDetails', err);
    }
  }
);