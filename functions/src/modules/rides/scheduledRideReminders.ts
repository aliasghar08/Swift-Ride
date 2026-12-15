import { onSchedule } from 'firebase-functions/v2/scheduler';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { sendPushToUser } from '../notifications';

/**
 * Runs every 5 minutes to send T-30 min and T-10 min reminder push notifications
 * for upcoming scheduled & intercity rides.
 */
export const scheduledRideReminders = onSchedule(
  { schedule: 'every 5 minutes', region: APP_CONSTANTS.REGION },
  async () => {
    const nowMs = Date.now();
    const horizonIso = new Date(nowMs + 35 * 60 * 1000).toISOString();

    const snap = await db
      .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
      .where('isScheduled', '==', true)
      .where('status', 'in', ['REQUESTED', 'ACCEPTED'])
      .where('scheduledAt', '<=', horizonIso)
      .limit(50)
      .get();

    for (const doc of snap.docs) {
      const ride = doc.data();
      const schedIso = ride.scheduledAt as string | undefined;
      if (!schedIso) continue;
      const schedMs = Date.parse(schedIso);
      if (!Number.isFinite(schedMs)) continue;

      const minsLeft = Math.round((schedMs - nowMs) / 60000);
      if (minsLeft < 0) continue;

      const targets = [ride.riderId, ride.driverId].filter(
        (id): id is string => typeof id === 'string' && id.length > 0
      );

      if (minsLeft <= 12 && !ride.reminder10Sent) {
        await Promise.allSettled(
          targets.map((uid) =>
            sendPushToUser(uid, {
              title: 'Scheduled Trip in 10 Minutes',
              body: `Your scheduled trip (${ride.pickup?.address || 'Pickup'} → ${ride.dropoff?.address || 'Drop-off'}) departs soon.`,
              type: 'RIDE_STATUS_UPDATE',
              rideId: doc.id,
            })
          )
        );
        await doc.ref.update({ reminder10Sent: true }).catch(() => {});
      } else if (minsLeft <= 32 && !ride.reminder30Sent) {
        await Promise.allSettled(
          targets.map((uid) =>
            sendPushToUser(uid, {
              title: 'Scheduled Trip in 30 Minutes',
              body: `Get ready: ${ride.pickup?.address || 'Pickup'} → ${ride.dropoff?.address || 'Drop-off'}.`,
              type: 'RIDE_STATUS_UPDATE',
              rideId: doc.id,
            })
          )
        );
        await doc.ref.update({ reminder30Sent: true }).catch(() => {});
      }
    }
  }
);
