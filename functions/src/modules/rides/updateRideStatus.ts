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
  status: z.enum([
    'DRIVER_ARRIVED',
    'IN_PROGRESS',
    'COMPLETED',
    'ARRIVED_AT_STOP',
    'COMPLETE_STOP',
    'UPDATE_STOPS',
    'CONFIRM_DIGITAL_PAYMENT',
  ]),
  pin: z.string().length(4).optional(),
  stopIndex: z.number().int().min(0).max(2).optional(),
  skipped: z.boolean().optional(),
  stops: z.array(z.record(z.string(), z.unknown())).max(3).optional(),
  operationId: z.string().min(1).max(128).optional(),
  clientTimestampMs: z.number().int().nonnegative().optional(),
  digitalRole: z.enum(['passenger', 'driver']).optional(),
  paymentMethod: z.enum(['cash', 'raast_qr', 'jazzcash', 'easypaisa']).optional(),
});

const LIFECYCLE_RANK: Record<string, number> = {
  REQUESTED: 0,
  ACCEPTED: 1,
  DRIVER_ARRIVED: 2,
  IN_PROGRESS: 3,
  COMPLETED: 4,
  CANCELLED: 4,
};

export function checkMilestoneIdempotency(params: {
  currentStatus: string;
  targetAction: string;
  operationId?: string;
  processedOperationIds?: unknown;
  pin?: string;
  ridePin?: unknown;
}): { alreadySynced: boolean } {
  const { currentStatus, targetAction, operationId, processedOperationIds, pin, ridePin } = params;
  if (
    operationId &&
    Array.isArray(processedOperationIds) &&
    processedOperationIds.includes(operationId)
  ) {
    return { alreadySynced: true };
  }

  const cur = String(currentStatus || '').toUpperCase();
  const curRank = LIFECYCLE_RANK[cur] ?? -1;
  const targetRank = LIFECYCLE_RANK[targetAction] ?? -1;

  if (cur !== 'CANCELLED' && targetRank >= 0 && curRank >= targetRank) {
    if (targetAction === 'IN_PROGRESS' && ridePin && pin !== ridePin) {
      return { alreadySynced: false };
    }
    return { alreadySynced: true };
  }

  return { alreadySynced: false };
}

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

    const isParticipantUpdate =
      (data.status === 'UPDATE_STOPS' ||
        (data.status === 'CONFIRM_DIGITAL_PAYMENT' && data.digitalRole === 'passenger')) &&
      rideData.riderId === caller.uid;

    // Driver verification check
    if (!isParticipantUpdate && rideData.driverId !== caller.uid && caller.role !== 'admin') {
      throw new HttpsError('permission-denied', 'Only the assigned driver can update this ride status.');
    }

    if (data.status === 'CONFIRM_DIGITAL_PAYMENT') {
      const role = data.digitalRole ?? (rideData.driverId === caller.uid ? 'driver' : 'passenger');
      const digitalUpdates: Record<string, unknown> = {
        updatedAt: FieldValue.serverTimestamp(),
        ...(data.paymentMethod ? { paymentMethod: data.paymentMethod } : {}),
      };
      if (role === 'passenger') {
        digitalUpdates.digitalPaymentConfirmedByPassenger = true;
      } else {
        digitalUpdates.digitalPaymentConfirmedByDriver = true;
        digitalUpdates.paymentStatus = 'paid';
      }
      await rideRef.update(digitalUpdates);
      return { success: true, rideId: data.rideId, status: 'DIGITAL_PAYMENT_CONFIRMED' };
    }

    const currentStatus = rideData.status;
    const processedOperationIds = Array.isArray(rideData.processedOperationIds)
      ? (rideData.processedOperationIds as string[])
      : [];

    if (
      data.operationId &&
      processedOperationIds.includes(data.operationId)
    ) {
      return {
        success: true,
        rideId: data.rideId,
        status: 'ALREADY_SYNCED',
        currentStatus,
      };
    }

    if (data.status === 'ARRIVED_AT_STOP' || data.status === 'COMPLETE_STOP') {
      if (currentStatus === 'COMPLETED') {
        return {
          success: true,
          rideId: data.rideId,
          status: 'ALREADY_SYNCED',
          currentStatus,
        };
      }
      if (currentStatus !== 'IN_PROGRESS') {
        throw new HttpsError('failed-precondition', `Stop transitions require IN_PROGRESS status (currently ${currentStatus}).`);
      }
      const stops = Array.isArray(rideData.stops) ? [...rideData.stops] : [];
      const idx = data.stopIndex ?? (rideData.currentStopIndex ?? 0);
      if (idx < 0 || idx >= stops.length) {
        throw new HttpsError('invalid-argument', `Invalid stopIndex ${idx} for ${stops.length} stops.`);
      }
      const nowIso = data.clientTimestampMs
        ? new Date(data.clientTimestampMs).toISOString()
        : new Date().toISOString();
      const target = { ...(stops[idx] as Record<string, unknown>) };
      const opUpdate = data.operationId
        ? {
            processedOperationIds: [
              ...processedOperationIds.slice(-24),
              data.operationId,
            ],
          }
        : {};
      if (data.status === 'ARRIVED_AT_STOP') {
        target.status = 'arrived';
        target.arrivedAt = nowIso;
        stops[idx] = target;
        await rideRef.update({
          stops,
          ...opUpdate,
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        const arrivedMs = typeof target.arrivedAt === 'string' ? Date.parse(target.arrivedAt) : NaN;
        const compMs = data.clientTimestampMs ?? Date.now();
        const waitDurationSec = Number.isFinite(arrivedMs)
          ? Math.max(0, Math.min(86400, Math.round((compMs - arrivedMs) / 1000)))
          : 0;
        target.status = data.skipped ? 'skipped' : 'completed';
        target.completedAt = nowIso;
        target.waitDurationSec = waitDurationSec;
        stops[idx] = target;
        const nextStopIndex = Math.max(rideData.currentStopIndex ?? 0, idx + 1);
        await rideRef.update({
          stops,
          currentStopIndex: nextStopIndex,
          ...opUpdate,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      return { success: true, rideId: data.rideId, status: currentStatus };
    }

    if (data.status === 'UPDATE_STOPS') {
      if (!['REQUESTED', 'ACCEPTED', 'DRIVER_ARRIVED', 'IN_PROGRESS'].includes(currentStatus)) {
        throw new HttpsError('failed-precondition', `Cannot update stops in ${currentStatus} state.`);
      }
      const curIdx = (rideData.currentStopIndex as number | undefined) ?? 0;
      const existingStops = Array.isArray(rideData.stops) ? rideData.stops : [];
      const preserved = existingStops.slice(0, curIdx);
      const incoming = (data.stops ?? []).slice(0, Math.max(0, 3 - preserved.length));
      const merged = [...preserved, ...incoming].map((s, i) => ({
        ...(s as Record<string, unknown>),
        stopIndex: i,
        status: i < curIdx ? ((s as Record<string, unknown>).status ?? 'completed') : 'pending',
      }));
      await rideRef.update({
        stops: merged,
        currentStopIndex: curIdx,
        updatedAt: FieldValue.serverTimestamp(),
      });
      return { success: true, rideId: data.rideId, status: currentStatus };
    }

    // Directed Acyclic Graph (DAG) of valid ride lifecycle transitions
    const RIDE_STATUS_DAG: Record<string, Set<string>> = {
      REQUESTED: new Set(['ACCEPTED', 'CANCELLED']),
      ACCEPTED: new Set(['DRIVER_ARRIVED', 'IN_PROGRESS', 'CANCELLED']),
      DRIVER_ARRIVED: new Set(['IN_PROGRESS', 'CANCELLED']),
      IN_PROGRESS: new Set(['COMPLETED', 'CANCELLED']),
      COMPLETED: new Set(),
      CANCELLED: new Set(),
    };

    const idempotency = checkMilestoneIdempotency({
      currentStatus,
      targetAction: data.status,
      operationId: data.operationId,
      processedOperationIds,
      pin: data.pin,
      ridePin: rideData.pin,
    });
    if (idempotency.alreadySynced) {
      return {
        success: true,
        rideId: data.rideId,
        status: 'ALREADY_SYNCED',
        currentStatus,
      };
    }

    const allowedNext = RIDE_STATUS_DAG[String(currentStatus).toUpperCase()];
    if (allowedNext && !allowedNext.has(data.status)) {
      throw new HttpsError(
        'failed-precondition',
        `Cannot transition from ${currentStatus} to ${data.status}.`
      );
    }

    // Validate state transitions
    if (data.status === 'IN_PROGRESS') {
      // PIN verification is mandatory to start ride and prevent wrong-car incidents
      if (!data.pin || data.pin !== rideData.pin) {
        throw new HttpsError('permission-denied', 'Incorrect 4-digit verification PIN.');
      }
    } else if (data.status === 'COMPLETED') {
      const stopsCount = Array.isArray(rideData.stops) ? rideData.stops.length : 0;
      const curStopIdx = (rideData.currentStopIndex as number | undefined) ?? 0;
      if (stopsCount > 0 && curStopIdx < stopsCount) {
        throw new HttpsError(
          'failed-precondition',
          `Cannot complete ride while ${stopsCount - curStopIdx} intermediate stop(s) remain pending.`
        );
      }
    }

    const updates: Record<string, unknown> = {
      status: data.status,
      updatedAt: FieldValue.serverTimestamp(),
      ...(data.operationId
        ? {
            processedOperationIds: [
              ...processedOperationIds.slice(-24),
              data.operationId,
            ],
          }
        : {}),
    };

    if (data.status === 'DRIVER_ARRIVED' && data.clientTimestampMs) {
      updates.arrivedAtClientMs = data.clientTimestampMs;
    }

    if (data.status === 'IN_PROGRESS') {
      updates.startedAt = FieldValue.serverTimestamp();
      if (data.clientTimestampMs) {
        updates.startedAtClientMs = data.clientTimestampMs;
      }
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
      if (rideData.bookingType === 'cargo') {
        const expectedOtp = rideData.cargoDetails?.deliveryOtp;
        if (expectedOtp && data.pin !== expectedOtp) {
          throw new HttpsError(
            'failed-precondition',
            'Invalid 4-digit Delivery OTP. Ask the recipient for the Delivery OTP before completing.'
          );
        }
      }
      updates.completedAt = FieldValue.serverTimestamp();
      if (data.clientTimestampMs) {
        updates.completedAtClientMs = data.clientTimestampMs;
      }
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

    // Sync status to RTDB ride_tracking & public_tracking nodes
    await rtdb.ref(`${APP_CONSTANTS.RTDB_NODES.RIDE_TRACKING}/${data.rideId}`).update({
      status: data.status,
      timestamp: Date.now(),
    });
    const publicToken = (rideData.trackingToken as string | undefined) || (rideData.shareToken as string | undefined);
    if (publicToken) {
      if (data.status === 'COMPLETED') {
        await rtdb.ref(`public_tracking/${publicToken}`).remove().catch(() => {});
      } else {
        await rtdb
          .ref(`public_tracking/${publicToken}`)
          .update({
            status: data.status,
            updatedAt: Date.now(),
          })
          .catch(() => {});
      }
    }

    return {
      success: true,
      rideId: data.rideId,
      status: data.status,
    };
  }
);
