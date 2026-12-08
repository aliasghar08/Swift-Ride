import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { assertRole } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { normalizePakistaniLicense, normalizePakistaniPlate } from '../ai/documentSchemas';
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

    await driverRef.update({
      isVerified: data.approved,
      verificationNotes: data.notes || '',
      verifiedBy: adminUser.uid,
      verifiedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });

    return {
      success: true,
      driverId: data.driverId,
      isVerified: data.approved,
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
        const required = ['CNIC_FRONT', 'CNIC_BACK', 'DRIVING_LICENSE', 'VEHICLE_REGISTRATION'];
        const missing = required.filter((id) => !verifiedIds.has(id));
        if (missing.length > 0) {
          reason = `AI scan incomplete (${missing.join(', ')}). Please re-scan your documents with AI.`;
        }
      }

      if (reason) {
        rejectedCount++;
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
    }

    return {
      success: true,
      scanned: driversSnap.size,
      autoRejected: rejectedCount,
    };
  }
);
