import { onObjectFinalized } from 'firebase-functions/v2/storage';
import { getStorage } from 'firebase-admin/storage';
import { APP_CONSTANTS } from '../config/constants';
import { logger } from '../config/ai';
import { normalizeDocType } from '../modules/ai/documentSchemas';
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
    } else if (baseName.includes('registration') || baseName.includes('reg')) {
      docTypeInput = 'vehicle_registration';
    } else if (baseName.includes('vehicle_front')) {
      docTypeInput = 'vehicle_front';
    } else if (baseName.includes('vehicle_interior') || baseName.includes('interior')) {
      docTypeInput = 'vehicle_interior';
    } else if (baseName.includes('cnic')) {
      docTypeInput = 'cnic_front';
    }

    const docType = normalizeDocType(docTypeInput);

    try {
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
