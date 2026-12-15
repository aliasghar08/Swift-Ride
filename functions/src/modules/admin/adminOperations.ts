import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { z } from 'zod';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { assertRole } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';

const ReviewSchema = z.object({
  driverId: z.string().min(1),
  docType: z.enum(['CNIC_FRONT', 'CNIC_BACK', 'DRIVING_LICENSE']).default('CNIC_FRONT'),
  approved: z.boolean(),
  reviewNote: z.string().max(300).optional(),
});

const ConfigCampaignSchema = z.object({
  petrolPkrPerLiter: z.number().finite().min(100).max(1000).optional(),
  dieselPkrPerLiter: z.number().finite().min(100).max(1000).optional(),
  promoCampaigns: z
    .record(
      z.string(),
      z.object({
        enabled: z.boolean(),
        discountPkr: z.number().finite().min(0).max(2000).optional(),
      })
    )
    .optional(),
});

export const adminReviewDriverVerification = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const caller = await assertRole(request, ['admin']);
    const data = validateInput(ReviewSchema, request.data);

    const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(data.driverId);
    const driverSnap = await driverRef.get();
    if (!driverSnap.exists) {
      throw new HttpsError('not-found', 'Driver profile not found.');
    }

    const docType = data.docType ?? 'CNIC_FRONT';
    const docRef = driverRef.collection('documents').doc(docType);
    const newStatus = data.approved ? 'VERIFIED' : 'REJECTED';

    await Promise.all([
      docRef.set(
        {
          status: newStatus,
          isVerified: data.approved,
          verificationMode: 'MANUAL_ADMIN',
          reviewedBy: caller.uid,
          reviewedAt: FieldValue.serverTimestamp(),
          reviewNote: data.reviewNote ?? null,
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      ),
      driverRef.set(
        {
          ...(data.docType === 'DRIVING_LICENSE'
            ? { licenseStatus: data.approved ? 'verified' : 'rejected' }
            : {
                cnicStatus: data.approved ? 'verified' : 'rejected',
                ...(data.docType === 'CNIC_FRONT' ? { cnicFrontStatus: newStatus } : {}),
                ...(data.docType === 'CNIC_BACK' ? { cnicBackStatus: newStatus } : {}),
              }),
          verificationMode: 'MANUAL_ADMIN',
          reviewedBy: caller.uid,
          reviewedAt: FieldValue.serverTimestamp(),
          reviewNote: data.reviewNote ?? null,
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      ),
    ]);

    return {
      success: true,
      driverId: data.driverId,
      docType: data.docType,
      status: newStatus,
    };
  }
);

export const adminUpdateConfigAndCampaigns = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const caller = await assertRole(request, ['admin']);
    const data = validateInput(ConfigCampaignSchema, request.data);

    if (data.petrolPkrPerLiter != null || data.dieselPkrPerLiter != null) {
      await db
        .collection('system_config')
        .doc('fuel_rates')
        .set(
          {
            ...(data.petrolPkrPerLiter != null ? { petrolPkrPerLiter: data.petrolPkrPerLiter } : {}),
            ...(data.dieselPkrPerLiter != null ? { dieselPkrPerLiter: data.dieselPkrPerLiter } : {}),
            updatedBy: caller.uid,
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
    }

    if (data.promoCampaigns != null) {
      await db
        .collection('system_config')
        .doc('promo_campaigns')
        .set(
          {
            campaigns: data.promoCampaigns,
            updatedBy: caller.uid,
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
    }

    return { success: true };
  }
);
