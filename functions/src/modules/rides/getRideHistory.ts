import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { assertAuthenticated } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { z } from 'zod';

const GetRideHistorySchema = z.object({
  role: z.enum(['passenger', 'rider', 'driver', 'both']).default('passenger'),
  limit: z.number().min(1).max(50).default(20),
});

export const getRideHistory = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const caller = await assertAuthenticated(request);
    const data = validateInput(GetRideHistorySchema, request.data);
    const limitNum = data.limit ?? 20;

    if (data.role === 'both') {
      const [riderSnap, driverSnap] = await Promise.all([
        db
          .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
          .where('riderId', '==', caller.uid)
          .orderBy('createdAt', 'desc')
          .limit(limitNum)
          .get(),
        db
          .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
          .where('driverId', '==', caller.uid)
          .orderBy('createdAt', 'desc')
          .limit(limitNum)
          .get(),
      ]);
      const seen = new Set<string>();
      const merged: Array<Record<string, any>> = [];
      for (const doc of [...riderSnap.docs, ...driverSnap.docs]) {
        if (seen.has(doc.id)) continue;
        seen.add(doc.id);
        merged.push({ id: doc.id, ...doc.data() });
      }
      merged.sort((a, b) => {
        const ta = a.createdAt?.toMillis?.() ?? 0;
        const tb = b.createdAt?.toMillis?.() ?? 0;
        return tb - ta;
      });
      const rides = merged.slice(0, limitNum);
      return { success: true, count: rides.length, rides };
    }

    const field = (data.role === 'passenger' || data.role === 'rider') ? 'riderId' : 'driverId';
    const snapshot = await db
      .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
      .where(field, '==', caller.uid)
      .orderBy('createdAt', 'desc')
      .limit(limitNum)
      .get();

    const rides = snapshot.docs.map((doc) => ({
      id: doc.id,
      ...doc.data(),
    }));

    return { success: true, count: rides.length, rides };
  }
);
