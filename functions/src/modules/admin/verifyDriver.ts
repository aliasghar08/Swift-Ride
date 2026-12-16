import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { assertRole } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import {
  clearCnicCalibrationCache,
  DEFAULT_CNIC_CALIBRATION_CONFIG,
} from '../ai/cnicCalibration';
import {
  normalizeDocType,
  normalizePakistaniLicense,
  normalizePakistaniPlate,
  toFirestoreDocId,
  validatePakistaniCnicStructure,
} from '../ai/documentSchemas';
import { recordVerificationAuditLog } from '../ai/verificationAuditLogger';
import { z } from 'zod';

const VerifyDriverSchema = z.object({
  driverId: z.string().min(1),
  approved: z.boolean(),
  notes: z.string().optional(),
});

export const verifyDriver = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const adminUser = await assertRole(request, ['admin']);
    const data = validateInput(VerifyDriverSchema, request.data);

    const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(data.driverId);
    const driverDoc = await driverRef.get();

    if (!driverDoc.exists) {
      throw new HttpsError('not-found', 'Driver document does not exist.');
    }

    const reason = data.approved ? null : (data.notes || 'Rejected by admin.');
    await driverRef.set(
      {
        isVerified: data.approved,
        verificationStatus: data.approved ? 'VERIFIED' : 'REJECTED',
        verificationMode: 'MANUAL_ADMIN',
        verifiedByAdminUid: adminUser.uid,
        verificationNotes: data.notes || '',
        verifiedBy: adminUser.uid,
        rejectionReason: reason,
        ...(data.approved
          ? {
              cnicStatus: 'verified',
              licenseStatus: 'verified',
              cnicRejectionReason: null,
              verifiedAt: FieldValue.serverTimestamp(),
            }
          : {
              cnicRejectionReason: reason,
            }),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true }
    );

    await recordVerificationAuditLog({
      driverId: data.driverId,
      docType: 'ALL',
      decision: data.approved ? 'MANUAL_VERIFIED' : 'MANUAL_REJECTED',
      verificationMode: 'MANUAL_ADMIN',
      rejectionReason: reason,
      summary: data.notes || (data.approved ? 'Driver manually verified by admin.' : reason),
      actorUid: adminUser.uid,
      source: 'verifyDriver',
    });

    return {
      success: true,
      driverId: data.driverId,
      isVerified: data.approved,
      verificationMode: 'MANUAL_ADMIN',
    };
  }
);

const ManualVerifyDriverDocumentSchema = z.object({
  driverId: z.string().min(1),
  docType: z.string().optional(),
  documentType: z.string().optional(),
  approved: z.boolean(),
  rejectionReason: z.string().optional(),
  notes: z.string().optional(),
});

/**
 * Allows an admin to manually verify or reject a specific driver document
 * (`CNIC_FRONT`, `CNIC_BACK`, `DRIVING_LICENSE`, etc.) or the entire driver
 * profile (`ALL` / omitted), stamping `verificationMode: 'MANUAL_ADMIN'` so
 * automated AI / Storage triggers never overwrite the admin's decision.
 */
export const manualVerifyDriverDocument = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const adminUser = await assertRole(request, ['admin']);
    const data = validateInput(ManualVerifyDriverDocumentSchema, request.data);

    const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(data.driverId);
    const driverSnap = await driverRef.get();
    if (!driverSnap.exists) {
      throw new HttpsError('not-found', 'Driver document does not exist.');
    }

    const rawDocType = (data.documentType || data.docType || 'ALL').trim();
    const reason = data.approved
      ? null
      : (data.rejectionReason || data.notes || 'Rejected by admin.');

    if (rawDocType.toUpperCase() === 'ALL') {
      const targetDocIds = ['CNIC_FRONT', 'CNIC_BACK', 'DRIVING_LICENSE'];
      const batch = db.batch();
      for (const docId of targetDocIds) {
        const docRef = driverRef.collection('documents').doc(docId);
        batch.set(
          docRef,
          {
            documentType: docId,
            status: data.approved ? 'VERIFIED' : 'REJECTED',
            isVerified: data.approved,
            verificationMode: 'MANUAL_ADMIN',
            verifiedByAdminUid: adminUser.uid,
            rejectionReason: reason,
            summary: data.approved
              ? `${docId.replace(/_/g, ' ')} manually verified by admin.`
              : reason,
            verifiedAt: data.approved ? FieldValue.serverTimestamp() : null,
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
      }

      batch.set(
        driverRef,
        {
          isVerified: data.approved,
          verificationStatus: data.approved ? 'VERIFIED' : 'REJECTED',
          verificationMode: 'MANUAL_ADMIN',
          verifiedByAdminUid: adminUser.uid,
          verifiedBy: adminUser.uid,
          cnicStatus: data.approved ? 'verified' : 'rejected',
          cnicFrontStatus: data.approved ? 'VERIFIED' : 'REJECTED',
          cnicBackStatus: data.approved ? 'VERIFIED' : 'REJECTED',
          licenseStatus: data.approved ? 'verified' : 'rejected',
          rejectionReason: reason,
          cnicRejectionReason: reason,
          verifiedAt: data.approved ? FieldValue.serverTimestamp() : null,
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
      await batch.commit();

      await recordVerificationAuditLog({
        driverId: data.driverId,
        docType: 'ALL',
        decision: data.approved ? 'MANUAL_VERIFIED' : 'MANUAL_REJECTED',
        verificationMode: 'MANUAL_ADMIN',
        rejectionReason: reason,
        summary: data.approved
          ? 'All driver documents manually verified by admin.'
          : reason,
        actorUid: adminUser.uid,
        source: 'manualVerifyDriverDocument',
      });

      return {
        success: true,
        driverId: data.driverId,
        documentType: 'ALL',
        status: data.approved ? 'VERIFIED' : 'REJECTED',
        isVerified: data.approved,
        verificationMode: 'MANUAL_ADMIN',
      };
    }

    const canonical = normalizeDocType(rawDocType);
    const docId = toFirestoreDocId(canonical);
    const docRef = driverRef.collection('documents').doc(docId);
    const prevDocSnap = await docRef.get();
    const prevDocData = prevDocSnap.data();

    await docRef.set(
      {
        documentType: docId,
        docType: canonical,
        status: data.approved ? 'VERIFIED' : 'REJECTED',
        isVerified: data.approved,
        verificationMode: 'MANUAL_ADMIN',
        verifiedByAdminUid: adminUser.uid,
        rejectionReason: reason,
        summary: data.approved
          ? `${docId.replace(/_/g, ' ')} manually verified by admin.`
          : reason,
        verifiedAt: data.approved ? FieldValue.serverTimestamp() : null,
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true }
    );

    // Active-learning calibration log & dynamic threshold tuning
    if (prevDocData && (prevDocData.status === 'VERIFIED' || prevDocData.status === 'REJECTED')) {
      const prevConfidence =
        typeof prevDocData.confidence === 'number' ? prevDocData.confidence : 0;
      const cnicRaw =
        (prevDocData.extractedFields?.cnicNumber as string | undefined) ||
        (driverSnap.data()?.cnicNumber as string | undefined);
      const cnicCheck = validatePakistaniCnicStructure(cnicRaw);

      await db.collection('ml_cnic_calibration_logs').add({
        docType: canonical,
        previousAiStatus: prevDocData.status,
        previousAiConfidence: prevConfidence,
        adminDecision: data.approved ? 'VERIFIED' : 'REJECTED',
        reasonCategory: data.approved
          ? 'ADMIN_OVERRIDE_APPROVE'
          : (data.rejectionReason || 'ADMIN_OVERRIDE_REJECT'),
        regionPrefix: cnicCheck.provinceCode || null,
        timestamp: FieldValue.serverTimestamp(),
      });

      const calibRef = db.doc('ml_config/cnic_detector_calibration');
      const calibSnap = await calibRef.get();
      const currentThreshold =
        typeof calibSnap.data()?.minConfidenceThreshold === 'number'
          ? calibSnap.data()!.minConfidenceThreshold
          : DEFAULT_CNIC_CALIBRATION_CONFIG.minConfidenceThreshold;

      let nextThreshold = currentThreshold;
      if (prevDocData.status === 'REJECTED' && data.approved && prevConfidence >= 0.72) {
        nextThreshold = Math.max(0.72, Number((currentThreshold - 0.01).toFixed(2)));
      } else if (prevDocData.status === 'VERIFIED' && !data.approved) {
        nextThreshold = Math.min(0.88, Number((currentThreshold + 0.01).toFixed(2)));
      }

      if (nextThreshold !== currentThreshold || !calibSnap.exists) {
        await calibRef.set(
          {
            minConfidenceThreshold: Math.min(0.88, Math.max(0.72, nextThreshold)),
            strictSpoofCheck:
              calibSnap.data()?.strictSpoofCheck ??
              DEFAULT_CNIC_CALIBRATION_CONFIG.strictSpoofCheck,
            learnedEdgeCaseHints:
              calibSnap.data()?.learnedEdgeCaseHints ??
              DEFAULT_CNIC_CALIBRATION_CONFIG.learnedEdgeCaseHints,
            modelVersion:
              calibSnap.data()?.modelVersion ??
              DEFAULT_CNIC_CALIBRATION_CONFIG.modelVersion,
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
        clearCnicCalibrationCache();
      }
    }

    const allDocsSnap = await driverRef.collection('documents').get();
    const docMap = new Map<string, FirebaseFirestore.DocumentData>();
    allDocsSnap.docs.forEach((d) => docMap.set(d.id, d.data()));

    const cnicFront = docMap.get('CNIC_FRONT');
    const cnicBack = docMap.get('CNIC_BACK');
    const drivingLicense = docMap.get('DRIVING_LICENSE');

    const cnicFrontVerified = cnicFront?.status === 'VERIFIED';
    const cnicBackVerified = cnicBack?.status === 'VERIFIED';
    const cnicRejected =
      cnicFront?.status === 'REJECTED' || cnicBack?.status === 'REJECTED';

    const cnicStatus = cnicRejected
      ? 'rejected'
      : cnicFrontVerified && cnicBackVerified
        ? 'verified'
        : cnicFront || cnicBack
          ? 'pending'
          : 'unverified';

    const hasLicense = drivingLicense?.status === 'VERIFIED';
    const licenseStatus = hasLicense
      ? 'verified'
      : drivingLicense?.status === 'REJECTED'
        ? 'rejected'
        : drivingLicense
          ? 'pending'
          : 'unverified';

    const isDriverVerified = cnicStatus === 'verified' && hasLicense;

    await driverRef.set(
      {
        cnicStatus,
        cnicFrontStatus: cnicFront?.status || 'NOT_UPLOADED',
        cnicBackStatus: cnicBack?.status || 'NOT_UPLOADED',
        licenseStatus,
        isVerified: isDriverVerified,
        verificationStatus: isDriverVerified
          ? 'VERIFIED'
          : cnicRejected || drivingLicense?.status === 'REJECTED'
            ? 'REJECTED'
            : 'PENDING',
        verificationMode: 'MANUAL_ADMIN',
        verifiedByAdminUid: adminUser.uid,
        rejectionReason: isDriverVerified ? null : reason,
        cnicRejectionReason: cnicStatus === 'verified' ? null : reason,
        ...(isDriverVerified ? { verifiedAt: FieldValue.serverTimestamp() } : {}),
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true }
    );

    await recordVerificationAuditLog({
      driverId: data.driverId,
      docType: docId,
      decision: data.approved ? 'MANUAL_VERIFIED' : 'MANUAL_REJECTED',
      verificationMode: 'MANUAL_ADMIN',
      confidence: (prevDocData?.confidence as number | undefined) ?? null,
      extractedFields:
        (prevDocData?.extractedFields as Record<string, unknown> | undefined) ?? null,
      rejectionReason: reason,
      summary: data.approved
        ? `${docId.replace(/_/g, ' ')} manually verified by admin.`
        : reason,
      actorUid: adminUser.uid,
      source: 'manualVerifyDriverDocument',
      storagePath: (prevDocData?.storagePath as string | undefined) ?? null,
      downloadUrl: (prevDocData?.downloadUrl as string | undefined) ?? null,
    });

    return {
      success: true,
      driverId: data.driverId,
      documentType: docId,
      status: data.approved ? 'VERIFIED' : 'REJECTED',
      isVerified: data.approved,
      cnicStatus,
      allDocumentsVerified: isDriverVerified,
      verificationMode: 'MANUAL_ADMIN',
    };
  }
);

const GetAdminRidesSchema = z.object({
  status: z.string().optional(),
  limit: z.number().min(1).max(100).default(50),
});

export const getAdminRides = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    await assertRole(request, ['admin']);
    const data = validateInput(GetAdminRidesSchema, request.data);

    let query: FirebaseFirestore.Query = db.collection(APP_CONSTANTS.COLLECTIONS.RIDES);

    if (data.status && data.status !== 'ALL') {
      query = query.where('status', '==', data.status);
    }

    const limitNum = data.limit ?? 50;
    const snapshot = await query.orderBy('createdAt', 'desc').limit(limitNum).get();

    const rides = snapshot.docs.map((doc) => ({
      id: doc.id,
      ...doc.data(),
    }));

    return { success: true, count: rides.length, rides };
  }
);

const GetDriverDocumentsSchema = z.object({
  driverId: z.string().min(1),
});

export const getDriverDocuments = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    await assertRole(request, ['admin']);
    const data = validateInput(GetDriverDocumentsSchema, request.data);

    const docsSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
      .doc(data.driverId)
      .collection('documents')
      .get();

    const documents = docsSnap.docs.map((doc) => ({
      id: doc.id,
      ...doc.data(),
    }));

    return {
      success: true,
      driverId: data.driverId,
      documents,
    };
  }
);

/**
 * Idempotent sweep that automatically resolves legacy incomplete/gibberish
 * pending driver records (e.g. invalid license format, duplicate plate, or
 * missing AI document scans) to `REJECTED` with an actionable self-heal prompt.
 */
export const runAutonomousVerificationSweep = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    await assertRole(request, ['admin']);

    const driversSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
      .where('isVerified', '==', false)
      .limit(200)
      .get();

    const seenPlates = new Map<string, string>();
    const verifiedPlatesSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
      .where('isVerified', '==', true)
      .limit(500)
      .get();

    for (const d of verifiedPlatesSnap.docs) {
      const plate = normalizePakistaniPlate(
        (d.data().vehicleInfo?.plateNumber as string | undefined) ||
          (d.data().vehiclePlate as string | undefined)
      );
      if (plate) seenPlates.set(plate, d.id);
    }

    let rejectedCount = 0;
    const rejectedAudits: Array<{ driverId: string; reason: string }> = [];
    const batch = db.batch();

    for (const doc of driversSnap.docs) {
      const data = doc.data();
      if (data.verificationStatus === 'REJECTED' && data.verificationMode === 'AUTONOMOUS_AI') {
        continue;
      }

      const rawLicense = (data.licenseNumber as string | undefined) || '';
      const rawPlate =
        (data.vehicleInfo?.plateNumber as string | undefined) ||
        (data.vehiclePlate as string | undefined) ||
        '';
      const normalizedLicense = normalizePakistaniLicense(rawLicense);
      const normalizedPlate = normalizePakistaniPlate(rawPlate);

      let reason: string | null = null;
      if (!normalizedLicense) {
        reason = 'Invalid Driving License format. Please enter a valid license and scan it with AI.';
      } else if (!normalizedPlate) {
        reason = 'Invalid vehicle registration plate format. Please scan your vehicle registration card.';
      } else if (seenPlates.has(normalizedPlate) && seenPlates.get(normalizedPlate) !== doc.id) {
        reason = 'This CNIC or vehicle registration plate is already linked to another captain account.';
      } else {
        seenPlates.set(normalizedPlate, doc.id);
        const docsSnap = await doc.ref.collection('documents').get();
        const verifiedIds = new Set(
          docsSnap.docs.filter((d) => d.data().status === 'VERIFIED').map((d) => d.id)
        );
        const required = ['CNIC_FRONT', 'CNIC_BACK', 'DRIVING_LICENSE'];
        const missing = required.filter((id) => !verifiedIds.has(id));
        if (missing.length > 0) {
          reason = `AI scan incomplete (${missing.join(', ')}). Please re-scan your documents with AI.`;
        }
      }

      if (reason) {
        rejectedCount++;
        rejectedAudits.push({ driverId: doc.id, reason });
        batch.update(doc.ref, {
          verificationStatus: 'REJECTED',
          verificationMode: 'AUTONOMOUS_AI',
          rejectionReason: reason,
          cnicRejectionReason: reason,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    }

    if (rejectedCount > 0) {
      await batch.commit();
      await Promise.all(
        rejectedAudits.map((item) =>
          recordVerificationAuditLog({
            driverId: item.driverId,
            docType: 'ALL',
            decision: 'REJECTED',
            verificationMode: 'AUTONOMOUS_AI',
            rejectionReason: item.reason,
            summary: item.reason,
            actorUid: 'system_sweep',
            source: 'runAutonomousVerificationSweep',
          })
        )
      );
    }

    return {
      success: true,
      scanned: driversSnap.size,
      autoRejected: rejectedCount,
    };
  }
);

/**
 * Admin-only callable to backfill recent historical driver documents into
 * `verification_audit_logs` idempotently.
 */
export const backfillVerificationAuditLogs = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const adminUser = await assertRole(request, ['admin']);

    const driversSnap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
      .limit(100)
      .get();

    let syncedCount = 0;
    let skippedCount = 0;
    const auditCol = db.collection('verification_audit_logs');

    for (const driverDoc of driversSnap.docs) {
      const driverData = driverDoc.data();
      const docsSnap = await driverDoc.ref.collection('documents').get();

      for (const docSnap of docsSnap.docs) {
        const d = docSnap.data();
        const rawStatus = String(d.status || '').toUpperCase();
        if (rawStatus !== 'VERIFIED' && rawStatus !== 'REJECTED') {
          skippedCount++;
          continue;
        }

        const mode = String(d.verificationMode || driverData.verificationMode || 'AUTONOMOUS_AI');
        const isManual = mode === 'MANUAL_ADMIN';
        const decision = isManual
          ? rawStatus === 'VERIFIED'
            ? 'MANUAL_VERIFIED'
            : 'MANUAL_REJECTED'
          : rawStatus === 'VERIFIED'
            ? 'VERIFIED'
            : 'REJECTED';

        const deterministicId = `backfill_${driverDoc.id}_${docSnap.id}`;
        await auditCol.doc(deterministicId).set(
          {
            driverId: driverDoc.id,
            docType: docSnap.id,
            decision,
            verificationMode: mode,
            confidence: typeof d.confidence === 'number' ? d.confidence : null,
            extractedFields: d.extractedFields ?? null,
            rejectionReason: d.rejectionReason ?? null,
            summary: d.summary ?? null,
            actorUid: d.verifiedByAdminUid || adminUser.uid,
            source: 'backfillVerificationAuditLogs',
            storagePath: d.storagePath ?? null,
            downloadUrl: d.downloadUrl ?? null,
            createdAt: d.updatedAt || d.verifiedAt || FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
        syncedCount++;
      }
    }

    return {
      success: true,
      driversScanned: driversSnap.size,
      syncedCount,
      skippedCount,
    };
  }
);
