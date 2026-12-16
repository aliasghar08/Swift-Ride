import { onSchedule } from 'firebase-functions/v2/scheduler';
import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../config/firebase';
import { APP_CONSTANTS } from '../config/constants';

export const MIN_CALIBRATION_SAMPLES = 25;
export const CALIBRATION_MIN = 0.90;
export const CALIBRATION_MAX = 1.12;

/**
 * Computes a 10%-trimmed median of `acceptedFare / proposedFare` ratios,
 * clamped safely to `[0.90, 1.12]`. Returns `1.0` when fewer than 25 samples exist.
 */
export function computeCalibrationMultiplier(ratios: number[]): number {
  const valid = ratios
    .filter((r) => Number.isFinite(r) && r > 0.4 && r < 2.5)
    .sort((a, b) => a - b);

  if (valid.length < MIN_CALIBRATION_SAMPLES) {
    return 1.0;
  }

  const trim = Math.floor(valid.length * 0.1);
  const trimmed = valid.slice(trim, valid.length - trim);
  const pool = trimmed.length > 0 ? trimmed : valid;
  const mid = Math.floor(pool.length / 2);
  const median =
    pool.length % 2 === 1 ? pool[mid] : (pool[mid - 1] + pool[mid]) / 2;

  const clamped = Math.min(CALIBRATION_MAX, Math.max(CALIBRATION_MIN, median));
  return Number(clamped.toFixed(4));
}

export const calibratePricingModel = onSchedule(
  {
    schedule: 'every sunday 03:00',
    timeZone: 'Asia/Karachi',
    region: 'asia-south1',
  },
  async () => {
    const sevenDaysAgo = new Date(Date.now() - 7 * 24 * 60 * 60 * 1000);
    const snap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.ML_TRAINING_OUTCOMES)
      .where('finalStatus', '==', 'COMPLETED')
      .where('timestamp', '>=', sevenDaysAgo)
      .limit(1000)
      .get();

    const ratios: number[] = [];
    for (const doc of snap.docs) {
      const d = doc.data();
      const proposed = Number(d.initialOfferPkr ?? 0);
      const accepted = Number(d.finalAgreedFarePkr ?? 0);
      if (proposed > 0 && accepted > 0) {
        ratios.push(accepted / proposed);
      }
    }

    const multiplier = computeCalibrationMultiplier(ratios);
    await db
      .collection('system_config')
      .doc('pricing_model_weights')
      .set(
        {
          calibrationMultiplier: multiplier,
          calibrationSampleCount: ratios.length,
          calibratedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
  }
);
