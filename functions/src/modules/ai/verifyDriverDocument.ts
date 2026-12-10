import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { getMessaging } from 'firebase-admin/messaging';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { AI_CONFIG, getGeminiClient, logger } from '../../config/ai';
import { assertAuthenticated } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { z } from 'zod';
import {
  CanonicalDocType,
  DOCUMENT_RESPONSE_SCHEMAS,
  isExpiredDate,
  normalizeDocType,
  normalizePakistaniCnic,
  normalizePakistaniLicense,
  normalizePakistaniPlate,
  toFirestoreDocId,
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

const VerifyDriverDocumentSchema = z
  .object({
    action: z.enum(['extract', 'verify']).default('verify'),
    driverId: z.string().min(1).optional(),
    docType: z.string().min(1).optional(),
    documentType: z.string().min(1).optional(),
    imageBase64: z.string().min(10),
    mimeType: z.string().default('image/jpeg'),
    storagePath: z.string().optional(),
    downloadUrl: z.string().url().optional(),
    submittedFields: SubmittedFieldsSchema.optional(),
    expectedData: SubmittedFieldsSchema.optional(),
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

function buildExtractionPrompt(docType: CanonicalDocType): string {
  switch (docType) {
    case 'cnic_front':
      return `Analyze this Pakistani NADRA CNIC (National Identity Card) FRONT image.
Extract all visible fields accurately:
- cnicNumber: 13-digit Identity Number (format XXXXX-XXXXXXX-X).
- fullName: Cardholder full name in English.
- fatherName: Father/Husband name in English.
- gender: "male" or "female" (infer from M/F marker or 13th CNIC digit: even=female, odd=male).
- dateOfBirth, issueDate, expiryDate: YYYY-MM-DD format if visible.
- isLifetime: true if card says "Lifetime" for expiry.
- isExpired: true if expiryDate is in the past.
- isPhysicalCard: true ONLY if this is a real physical card photo (false if photo of a screen/monitor, photocopy, or edited image).
- glareOrBlurDetected: true if text is obscured by glare, reflection, or heavy blur.
- confidence & fieldConfidence: 0.0 to 1.0.`;
    case 'cnic_back':
      return `Analyze this Pakistani NADRA CNIC BACK image.
Extract:
- cnicNumber: 13-digit Identity Number if printed/encoded on back (format XXXXX-XXXXXXX-X).
- presentAddress, permanentAddress: Urdu/English address transliterated/read cleanly.
- hasQrOrBarcode: true if NADRA QR code or barcode is clearly visible.
- isPhysicalCard: true ONLY if real physical card (false if screen photo or photocopy).
- glareOrBlurDetected: true if blurry or obstructed by glare.
- confidence: 0.0 to 1.0.`;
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

/**
 * Calls Gemini Multimodal Vision with strict JSON responseSchema and applies
 * deterministic server-side normalization for CNICs, plates, and expiry dates.
 */
export async function runStructuredGeminiExtraction(
  docType: CanonicalDocType,
  imageBase64: string,
  mimeType: string
): Promise<{
  extractedFields: Record<string, unknown>;
  fieldConfidence: Record<string, number>;
  confidence: number;
  isPhysicalCard: boolean;
  glareOrBlurDetected: boolean;
  isExpired: boolean;
  qualityWarning: string | null;
  aiFailed: boolean;
}> {
  const cleanBase64 = cleanBase64Input(imageBase64);
  try {
    const client = getGeminiClient();
    const model = client.getGenerativeModel({
      model: AI_CONFIG.MODEL_NAME,
      systemInstruction:
        'You are an expert Pakistani document verification and OCR engine for SwiftRide. Return only schema-compliant JSON.',
      generationConfig: {
        maxOutputTokens: 1024,
        temperature: 0.1,
        responseMimeType: 'application/json',
        responseSchema: DOCUMENT_RESPONSE_SCHEMAS[docType],
      },
    });

    const response = await model.generateContent([
      buildExtractionPrompt(docType),
      {
        inlineData: {
          data: cleanBase64,
          mimeType: mimeType || 'image/jpeg',
        },
      },
    ]);

    const parsed = JSON.parse(response.response.text().trim()) as Record<string, unknown>;

    // Deterministic server-side normalization
    const rawCnic = typeof parsed.cnicNumber === 'string' ? parsed.cnicNumber : null;
    const normalizedCnic = normalizePakistaniCnic(rawCnic);
    if (normalizedCnic) {
      parsed.cnicNumber = normalizedCnic;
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

    const isPhysicalCard = parsed.isPhysicalCard !== false;
    const glareOrBlurDetected = parsed.glareOrBlurDetected === true;
    const confidence = typeof parsed.confidence === 'number' ? parsed.confidence : 0.0;
    const fieldConfidence =
      parsed.fieldConfidence && typeof parsed.fieldConfidence === 'object'
        ? (parsed.fieldConfidence as Record<string, number>)
        : { overall: confidence };

    let qualityWarning: string | null = null;
    if (!isPhysicalCard) {
      qualityWarning = 'Screen photo or photocopy detected. Please photograph the original physical card.';
    } else if (glareOrBlurDetected) {
      qualityWarning = 'Glare or blur detected. Hold steady in good lighting so all text is sharp.';
    } else if (isExpired) {
      qualityWarning = 'Document appears to be expired. Please upload a valid, unexpired document.';
    } else if (confidence < 0.7) {
      qualityWarning = 'Low scan confidence. Please verify extracted fields carefully.';
    }

    return {
      extractedFields: parsed,
      fieldConfidence,
      confidence,
      isPhysicalCard,
      glareOrBlurDetected,
      isExpired,
      qualityWarning,
      aiFailed: false,
    };
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : String(err);
    logger.warn({ err: message, docType }, 'Structured Gemini extraction failed');
    return {
      extractedFields: {},
      fieldConfidence: {},
      confidence: cleanBase64.length > 500 ? 0.5 : 0.2,
      isPhysicalCard: true,
      glareOrBlurDetected: false,
      isExpired: false,
      qualityWarning: 'Automated extraction temporarily unavailable. Please enter or review fields manually.',
      aiFailed: true,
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
  const { driverId, docType, imageBase64, mimeType, storagePath, downloadUrl, submittedFields } = params;
  const firestoreDocId = toFirestoreDocId(docType);
  const extraction = await runStructuredGeminiExtraction(docType, imageBase64, mimeType);
  const ef = extraction.extractedFields;
  const submitted = submittedFields || {};

  const issues: string[] = [];
  let isNumberMatch: boolean | null = null;
  let isNameMatch: boolean | null = null;
  let status: 'VERIFIED' | 'REJECTED' = 'VERIFIED';

  if (extraction.aiFailed) {
    status = 'REJECTED';
    issues.push('Automated AI scan could not process this image. Please retake a clear photo and re-scan.');
  } else {
    if (!extraction.isPhysicalCard) {
      status = 'REJECTED';
      issues.push('Screen photo, photocopy, or tampered document detected. Upload a live photo of the original card.');
    }
    if (extraction.glareOrBlurDetected) {
      status = 'REJECTED';
      issues.push('Glare or blur obscured critical fields on the document. Retake in even lighting.');
    }
    if (extraction.isExpired) {
      status = 'REJECTED';
      issues.push('Document is expired. Please upload a valid, unexpired document.');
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

    // Driving license format & match check (blocks gibberish like UFJFJFJ)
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

    if (status === 'VERIFIED' && extraction.confidence < 0.80) {
      status = 'REJECTED';
      issues.push('Document clarity below 80% AI confidence threshold. Please retake in bright, even lighting.');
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

  const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(driverId);
  const prevDriverSnap = await driverRef.get();
  const wasAlreadyVerified = prevDriverSnap.data()?.isVerified === true;
  const docRef = driverRef.collection('documents').doc(firestoreDocId);

  await docRef.set(
    {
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
      downloadUrl: downloadUrl || null,
      isVerified: status === 'VERIFIED',
      verificationMode: 'AUTONOMOUS_AI',
      verifiedAt: status === 'VERIFIED' ? FieldValue.serverTimestamp() : null,
      updatedAt: FieldValue.serverTimestamp(),
      aiModel: AI_CONFIG.MODEL_NAME,
    },
    { merge: true }
  );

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

  let cnicStatus: 'unverified' | 'pending' | 'verified' | 'rejected' = 'unverified';
  let cnicRejectionReason: string | null = null;

  if (cnicFrontRejected || cnicBackRejected) {
    cnicStatus = 'rejected';
    cnicRejectionReason =
      (cnicFrontRejected ? cnicFront?.summary : cnicBack?.summary) ||
      'CNIC verification failed. Please upload clear photos of your original CNIC.';
  } else if (cnicFrontVerified && cnicBackVerified) {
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
  const allDocumentsVerified = cnicStatus === 'verified' && hasLicense;
  const isVerified = allDocumentsVerified;

  const rejectedDoc = [cnicFront, cnicBack, drivingLicense].find(
    (d) => d?.status === 'REJECTED'
  );
  const overallRejectionReason =
    (rejectedDoc?.rejectionReason as string | undefined) ||
    (rejectedDoc?.summary as string | undefined) ||
    cnicRejectionReason;

  const verifiedCnicNumber =
    normalizePakistaniCnic(cnicFront?.extractedFields?.cnicNumber as string | undefined) ||
    normalizePakistaniCnic(submitted.cnicNumber);
  const verifiedFullName =
    (typeof cnicFront?.extractedFields?.fullName === 'string' && cnicFront.extractedFields.fullName.trim()) ||
    submitted.fullName ||
    null;
  const verifiedExpiry =
    (typeof cnicFront?.extractedFields?.expiryDate === 'string' && cnicFront.extractedFields.expiryDate.trim()) ||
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
    hasSubmittedDocuments: true,
    cnicStatus,
    licenseStatus,
    isVerified,
    cnicRejectionReason,
    rejectionReason: isVerified ? null : overallRejectionReason,
    verificationMode: 'AUTONOMOUS_AI',
    aiConfidence: extraction.confidence,
    verificationStatus: isVerified ? 'VERIFIED' : rejectedDoc ? 'REJECTED' : 'PENDING',
    updatedAt: FieldValue.serverTimestamp(),
  };

  if (verifiedCnicNumber) driverPatch.cnicNumber = verifiedCnicNumber;
  if (verifiedFullName) driverPatch.cnicFullName = verifiedFullName;
  if (verifiedExpiry) driverPatch.cnicExpiryDate = verifiedExpiry;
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

  await driverRef.set(driverPatch, { merge: true });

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
  { region: APP_CONSTANTS.REGION, enforceAppCheck: true, timeoutSeconds: 60, memory: '512MiB' },
  async (request) => {
    const caller = await assertAuthenticated(request);
    const data = validateInput(VerifyDriverDocumentSchema, request.data);
    const targetDriverId = data.driverId || caller.uid;

    if (caller.uid !== targetDriverId && caller.role !== 'admin') {
      throw new HttpsError('permission-denied', 'You cannot verify documents for another driver.');
    }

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
  }
);
