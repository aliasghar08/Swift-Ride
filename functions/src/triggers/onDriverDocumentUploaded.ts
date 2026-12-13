import { onObjectFinalized } from 'firebase-functions/v2/storage';
import { getStorage } from 'firebase-admin/storage';
import { db } from '../config/firebase';
import { APP_CONSTANTS } from '../config/constants';
import { logger } from '../config/ai';
import { normalizeDocType, toFirestoreDocId } from '../modules/ai/documentSchemas';
import { verifyAndPersistDriverDocument } from '../modules/ai/verifyDriverDocument';

/**
 * Background Cloud Storage trigger for `drivers/{uid}/documents/{fileName}`.
 * Automatically runs Gemini structured extraction & verification even if the
 * mobile client disconnects immediately after uploading to Cloud Storage.
 */
export const onDriverDocumentUploaded = onObjectFinalized(
  {
    region: APP_CONSTANTS.REGION,
    memory: '512MiB',
    timeoutSeconds: 120,
    secrets: ['GEMINI_API_KEY'],
  },
  async (event) => {
    const objectPath = event.data.name;
    if (!objectPath) return;

    const match = objectPath.match(/^drivers\/([^/]+)\/documents\/([^/]+)$/);
    if (!match) return;

    const driverId = match[1];
    const fileName = match[2];
    const contentType = event.data.contentType || 'image/jpeg';

    if (!contentType.startsWith('image/')) {
      logger.info({ objectPath, contentType }, 'Skipping non-image driver document upload');
      return;
    }

    const baseName = fileName.replace(/\.[^.]+$/, '').toLowerCase();
    let docTypeInput = 'cnic_front';
    if (baseName.includes('cnic_back') || baseName.includes('back')) {
      docTypeInput = 'cnic_back';
    } else if (baseName.includes('license')) {
      docTypeInput = 'driving_license';
    } else if (
      baseName.includes('registration') ||
      baseName.includes('reg') ||
      baseName.includes('vehicle_')
    ) {
      logger.info({ objectPath }, 'Skipping non-required vehicle document upload');
      return;
    } else if (baseName.includes('cnic')) {
      docTypeInput = 'cnic_front';
    }

    const docType = normalizeDocType(docTypeInput);
    const firestoreDocId = toFirestoreDocId(docType);

    try {
      const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(driverId);
      const [driverSnap, docSnap] = await Promise.all([
        driverRef.get(),
        driverRef.collection('documents').doc(firestoreDocId).get(),
      ]);
      if (
        (docSnap.data()?.verificationMode === 'MANUAL_ADMIN' && docSnap.data()?.isVerified === true) ||
        (driverSnap.data()?.verificationMode === 'MANUAL_ADMIN' && driverSnap.data()?.isVerified === true)
      ) {
        logger.info({ driverId, firestoreDocId, objectPath }, 'Skipping Storage trigger: MANUAL_ADMIN override active');
        return;
      }

      const bucket = getStorage().bucket(event.data.bucket);
      const [buffer] = await bucket.file(objectPath).download();
      const imageBase64 = buffer.toString('base64');

      await verifyAndPersistDriverDocument({
        driverId,
        docType,
        imageBase64,
        mimeType: contentType,
        storagePath: objectPath,
      });

      logger.info({ driverId, docType, objectPath }, 'Background driver document verification completed');
    } catch (err: unknown) {
      const message = err instanceof Error ? err.message : String(err);
      logger.error({ err: message, driverId, objectPath }, 'Background driver document verification failed');
    }
  }
);
