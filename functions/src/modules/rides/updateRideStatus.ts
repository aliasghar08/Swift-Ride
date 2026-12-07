import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { db, rtdb } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { assertAuthenticated } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { sendNotificationToUser } from '../notifications';
import { recalculateSharedLegFares, SharedPassengerLeg } from './recalculateSharedFares';
import { z } from 'zod';

const UpdateRideStatusSchema = z.object({
  rideId: z.string().min(1),
  status: z.enum(['DRIVER_ARRIVED', 'IN_PROGRESS', 'COMPLETED']),
  pin: z.string().length(4).optional(),
});

export const updateRideStatus = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const caller = await assertAuthenticated(request);
    const data = validateInput(UpdateRideStatusSchema, request.data);

    const rideRef = db.collection(APP_CONSTANTS.COLLECTIONS.RIDES).doc(data.rideId);
    const rideDoc = await rideRef.get();

    if (!rideDoc.exists) {
      throw new HttpsError('not-found', 'Ride not found.');
    }

    const rideData = rideDoc.data()!;

    // Driver verification check
    if (rideData.driverId !== caller.uid && caller.role !== 'admin') {
      throw new HttpsError('permission-denied', 'Only the assigned driver can update this ride status.');
    }

    const currentStatus = rideData.status;

    // Validate state transitions
    if (data.status === 'DRIVER_ARRIVED') {
      if (currentStatus !== 'ACCEPTED') {
        throw new HttpsError('failed-precondition', `Cannot transition from ${currentStatus} to DRIVER_ARRIVED.`);
      }
    } else if (data.status === 'IN_PROGRESS') {
      if (currentStatus !== 'DRIVER_ARRIVED' && currentStatus !== 'ACCEPTED') {
        throw new HttpsError('failed-precondition', `Cannot transition from ${currentStatus} to IN_PROGRESS.`);
      }
      // PIN verification is mandatory to start ride and prevent wrong-car incidents
      if (!data.pin || data.pin !== rideData.pin) {
        throw new HttpsError('permission-denied', 'Incorrect 4-digit verification PIN.');
      }
    } else if (data.status === 'COMPLETED') {
      if (currentStatus !== 'IN_PROGRESS') {
        throw new HttpsError('failed-precondition', `Cannot transition from ${currentStatus} to COMPLETED.`);
      }
    }

    const updates: Record<string, unknown> = {
      status: data.status,
      updatedAt: FieldValue.serverTimestamp(),
    };

    if (data.status === 'IN_PROGRESS') {
      updates.startedAt = FieldValue.serverTimestamp();
      updates.pinVerified = true;

      // Trigger atomic PIN-verified shared fare step-down if part of a pooled trip
      const targetParentId = (rideData.parentPoolRideId as string | undefined) || data.rideId;
      const parentRef = db.collection(APP_CONSTANTS.COLLECTIONS.RIDES).doc(targetParentId);
      const fareDropsToNotify: Array<{ uid: string; rideId: string; prev: number; next: number }> = [];

      await db.runTransaction(async (tx) => {
        const parentSnap = await tx.get(parentRef);
        if (!parentSnap.exists) return;
        const pData = parentSnap.data()!;
        const rawLegs = Array.isArray(pData.activeLegs) ? (pData.activeLegs as SharedPassengerLeg[]) : [];
        if (rawLegs.length === 0) return;

        const updatedInputLegs = rawLegs.map((leg) =>
          leg.rideId === data.rideId || leg.passengerUid === rideData.riderId
            ? { ...leg, pinVerified: true }
            : leg
        );

        const recalc = recalculateSharedLegFares({
          legs: updatedInputLegs,
          vehicleType: (pData.vehicleType as string) || 'car',
        });

        const verifiedCount = recalc.legs.filter((l) => l.pinVerified).length;
        const coPassengersCount = Math.max(0, verifiedCount - 1);

        tx.update(parentRef, {
          activeLegs: recalc.legs,
          coPassengersCount,
          updatedAt: FieldValue.serverTimestamp(),
        });

        for (let i = 0; i < recalc.legs.length; i++) {
          const oldLeg = rawLegs[i];
          const newLeg = recalc.legs[i];
          const drop = Math.max(0, (oldLeg?.currentFare ?? newLeg.soloMaxFare) - newLeg.currentFare);
          const legRideRef = db.collection(APP_CONSTANTS.COLLECTIONS.RIDES).doc(newLeg.rideId || targetParentId);

          if (newLeg.rideId === data.rideId) {
            updates.currentEffectiveFare = newLeg.currentFare;
            updates.lastFareDropPkr = drop;
            updates.coPassengersCount = coPassengersCount;
          } else if (newLeg.rideId) {
            tx.update(legRideRef, {
              currentEffectiveFare: newLeg.currentFare,
              lastFareDropPkr: drop,
              coPassengersCount,
              updatedAt: FieldValue.serverTimestamp(),
            });
          }

          if (drop > 0 && newLeg.passengerUid) {
            fareDropsToNotify.push({
              uid: newLeg.passengerUid,
              rideId: newLeg.rideId || targetParentId,
              prev: oldLeg?.currentFare ?? newLeg.soloMaxFare,
              next: newLeg.currentFare,
            });
          }
        }
      });

      for (const item of fareDropsToNotify) {
        await sendNotificationToUser(item.uid, {
          title: 'Shared Fare Dropped! 🎉',
          body: `Co-passenger boarded! Your fare dropped from PKR ${item.prev.toFixed(0)} to PKR ${item.next.toFixed(0)}.`,
          data: {
            rideId: item.rideId,
            type: 'SHARED_FARE_DROP',
            currentEffectiveFare: item.next.toString(),
          },
        }).catch(() => {});
      }
    } else if (data.status === 'COMPLETED') {
      updates.completedAt = FieldValue.serverTimestamp();
      updates.paymentStatus = 'paid';

      // Increment ride counters for both rider and driver
      const riderRef = db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(rideData.riderId);
      const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(rideData.driverId);
      await Promise.all([
        riderRef.update({ totalRides: FieldValue.increment(1) }),
        driverRef.update({ totalRides: FieldValue.increment(1) }),
      ]);

      // Expire public shared trip token immediately on completion
      if (rideData.shareToken) {
        await db.collection(APP_CONSTANTS.COLLECTIONS.SHARED_TRIPS).doc(rideData.shareToken).update({
          expiresAt: FieldValue.serverTimestamp(),
        }).catch(() => {});
      }
    }

    await rideRef.update(updates);

    // Sync status to RTDB ride_tracking node
    await rtdb.ref(`${APP_CONSTANTS.RTDB_NODES.RIDE_TRACKING}/${data.rideId}`).update({
      status: data.status,
      timestamp: Date.now(),
    });

    return {
      success: true,
      rideId: data.rideId,
      status: data.status,
    };
  }
);
