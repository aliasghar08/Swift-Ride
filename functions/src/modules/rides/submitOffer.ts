import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { logger } from 'firebase-functions/v2';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { randomBytes } from 'crypto';
import { db, rtdb } from '../../config/firebase';
import { APP_CONSTANTS, REQUIRE_DRIVER_VERIFICATION } from '../../config/constants';
import {
  VERIFICATION_POLICY,
  isDriverCnicCleared,
  isDriverLicenseCleared,
} from '../../config/verificationPolicy';
import { assertRole } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { sendPushToUser } from '../notifications';
import { resolveOrMigrateActiveVehicle } from '../drivers/activeVehicleHelper';
import {
  DEFAULT_INACTIVITY_TIMEOUT_SEC,
  HARD_MAX_RIDE_LIFETIME_MS,
  computeNextExpiresAtMs,
  parseTimestampMillis,
} from './inactivityTimeout';
import { z } from 'zod';

const SubmitOfferSchema = z
  .object({
    rideId: z.string().min(1),
    counterFare: z.number().finite().min(50).optional(),
    offeredFare: z.number().finite().min(50).optional(),
    fare: z.number().finite().min(50).optional(),
    etaMinutes: z.number().finite().nonnegative().optional(),
    driverName: z.string().optional(),
  })
  .refine((d) => (d.counterFare ?? d.offeredFare ?? d.fare) !== undefined, {
    message: 'counterFare (or offeredFare/fare) >= 50 is required.',
  });

function withBoundedTimeout<T>(
  promise: Promise<T>,
  ms: number,
  label: string
): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  return new Promise<T>((resolve, reject) => {
    timer = setTimeout(() => {
      reject(new Error(`${label} timed out after ${ms}ms`));
    }, ms);
    promise.then(
      (value) => {
        if (timer) clearTimeout(timer);
        resolve(value);
      },
      (err) => {
        if (timer) clearTimeout(timer);
        reject(err);
      }
    );
  });
}

export const submitOffer = onCall(
  {
    region: APP_CONSTANTS.REGION,
    enforceAppCheck: false,
    memory: '512MiB',
    timeoutSeconds: 60,
  },
  async (request) => {
    const startMs = Date.now();
    try {
    const driver = await assertRole(request, ['driver', 'admin']);
    const data = validateInput(SubmitOfferSchema, request.data);
    const offeredFare = Number(data.counterFare ?? data.offeredFare ?? data.fare);

    // Check if the driver already has an active pending offer on this ride
    const existingOfferQuery = await db
      .collection(APP_CONSTANTS.COLLECTIONS.RIDE_OFFERS)
      .where('rideId', '==', data.rideId)
      .where('driverId', '==', driver.uid)
      .where('status', '==', 'PENDING')
      .limit(1)
      .get();

    // Verify ride exists and is still in REQUESTED status
    const rideRef = db.collection(APP_CONSTANTS.COLLECTIONS.RIDES).doc(data.rideId);
    const rideDoc = await rideRef.get();

    if (!rideDoc.exists) {
      throw new HttpsError('not-found', 'Ride not found.');
    }

    const rideData = rideDoc.data();
    if (!rideData) {
      throw new HttpsError('not-found', 'Ride data is missing.');
    }
    if (rideData.riderId === driver.uid) {
      throw new HttpsError(
        'failed-precondition',
        'You cannot bid on your own passenger request. Use a second account to test.'
      );
    }
    const initialRideStatus = String(rideData?.status || '').toUpperCase();
    if (initialRideStatus === 'ACCEPTED' && rideData?.driverId === driver.uid) {
      const agreed = Number(rideData?.acceptedFare ?? offeredFare);
      logger.info('[submitOffer] pre-tx idempotent retry satisfied', {
        rideId: data.rideId,
        driverId: driver.uid,
        totalMs: Date.now() - startMs,
      });
      return {
        success: true,
        status: 'ACCEPTED',
        rideId: data.rideId,
        offerId: existingOfferQuery.empty ? null : existingOfferQuery.docs[0].id,
        agreedFare: agreed,
        acceptedFare: agreed,
        idempotentRetry: true,
      };
    }
    if (initialRideStatus !== 'REQUESTED') {
      throw new HttpsError('failed-precondition', 'Ride is no longer open for offers.');
    }

    // Check if driver profile exists, is verified, and active
    const driverDoc = await db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(driver.uid).get();
    if (!driverDoc.exists) {
      throw new HttpsError('failed-precondition', 'Please complete your driver onboarding profile first.');
    }

    const driverData = driverDoc.data();
    if (!driverData) {
      throw new HttpsError('failed-precondition', 'Driver profile data is missing.');
    }

    const isCnicVerified = isDriverCnicCleared(driverData);
    const isLicenseVerified = isDriverLicenseCleared(driverData);
    const isVerifiedCaptain = isCnicVerified && isLicenseVerified;

    if (
      (REQUIRE_DRIVER_VERIFICATION || VERIFICATION_POLICY.REQUIRE_CNIC_TO_GO_ONLINE) &&
      !isCnicVerified
    ) {
      throw new HttpsError(
        'failed-precondition',
        'Complete CNIC verification in Driver Profile before sending or accepting offers.'
      );
    }

    const completedRides = Number(driverData.totalRides ?? 0);
    const firstOnlineRaw = driverData.firstOnlineAt;
    const firstOnlineMs = firstOnlineRaw?.toMillis ? firstOnlineRaw.toMillis() : null;
    const elapsedDays = firstOnlineMs != null ? (Date.now() - firstOnlineMs) / (1000 * 60 * 60 * 24) : 0;
    if (
      VERIFICATION_POLICY.ENABLE_LICENSE_GRACE_PERIOD &&
      !isLicenseVerified &&
      (completedRides >= VERIFICATION_POLICY.LICENSE_GRACE_MAX_RIDES ||
        (firstOnlineMs != null && elapsedDays >= VERIFICATION_POLICY.LICENSE_GRACE_MAX_DAYS))
    ) {
      throw new HttpsError(
        'failed-precondition',
        'LICENSE_GRACE_EXPIRED: Please upload your Driving License to continue submitting offers.'
      );
    }

    const resolvedVehicle = await resolveOrMigrateActiveVehicle(db, driver.uid, driverData);
    if (!resolvedVehicle) {
      throw new HttpsError(
        'failed-precondition',
        'No vehicle configured yet. Please add a vehicle in My Garage to submit offers.',
        { code: 'NO_VEHICLE_CONFIGURED' }
      );
    }
    const effectiveDriverData: Record<string, unknown> = {
      ...driverData,
      ...resolvedVehicle.driverRootFields,
    };

    if (driverData.status === 'banned' || driverData.isSuspended === true) {
      throw new HttpsError('permission-denied', 'Your driver account is suspended.');
    }

    // Women-Only mode offer submission gates
    if (rideData.femaleDriverOnly === true) {
      const isFemaleDriver = driverData.gender?.toLowerCase() === 'female' && isCnicVerified;
      if (!isFemaleDriver) {
        throw new HttpsError(
          'permission-denied',
          'Women-Only rides are exclusively served by verified female captains.'
        );
      }
    }

    if (driverData.femalePassengersOnly === true) {
      if (rideData.riderGender?.toLowerCase() !== 'female') {
        throw new HttpsError(
          'failed-precondition',
          'You have Women Passengers Only mode enabled and cannot bid on this ride.'
        );
      }
    }

    if (rideData.bookingType === 'cargo') {
      if (driverData.acceptsCargo === false) {
        throw new HttpsError(
          'failed-precondition',
          'Enable Swift Cargo in your driver settings to bid on parcel deliveries.'
        );
      }
      const cargoWeight = Number(rideData.cargoDetails?.weightKg ?? 0);
      const sizePreset = String(rideData.cargoDetails?.sizePreset || 'SHOEBOX');
      const vType = String(effectiveDriverData.vehicleType || '').toLowerCase();
      const isBike = vType === 'bike';
      if (sizePreset === 'TRUNK_BOX' && isBike) {
        throw new HttpsError(
          'failed-precondition',
          'Trunk / Rickshaw Box parcels require a Rickshaw or Car.'
        );
      }
      const rawMax = Number(driverData.maxCargoWeightKg);
      const hasRack = driverData.hasDeliveryRack === true;
      const driverMaxWeight =
        Number.isFinite(rawMax) && rawMax > 0
          ? Math.min(rawMax, 25)
          : isBike
            ? (hasRack ? 15 : 10)
            : 25;
      if (cargoWeight <= 0 || cargoWeight > 25 || cargoWeight > driverMaxWeight) {
        throw new HttpsError(
          'failed-precondition',
          `This ${cargoWeight} kg cargo order exceeds your vehicle capacity (${driverMaxWeight} kg max).`
        );
      }
    }

    const resolvedDriverName =
      (typeof data.driverName === 'string' && data.driverName.trim()) ||
      (typeof driverData.cnicFullName === 'string' && driverData.cnicFullName.trim()) ||
      (typeof driverData.fullName === 'string' && driverData.fullName.trim()) ||
      'SwiftRide Captain';

    const passengerProposedFare = Number(rideData?.offeredFare ?? rideData?.fare ?? 0);
    const isDirectInstantMatch =
      passengerProposedFare > 0 &&
      offeredFare <= passengerProposedFare &&
      !rideData?.driverId;

    if (isDirectInstantMatch) {
      const offerRef = existingOfferQuery.empty
        ? db.collection(APP_CONSTANTS.COLLECTIONS.RIDE_OFFERS).doc()
        : existingOfferQuery.docs[0].ref;

      const trackingToken =
        (rideData?.trackingToken as string | undefined) ||
        (rideData?.shareToken as string | undefined) ||
        randomBytes(16).toString('hex');

      let alreadyAcceptedBySelf = false;
      let resolvedAcceptedFare = offeredFare;

      await db.runTransaction(async (transaction) => {
        const freshRideDoc = await transaction.get(rideRef);
        if (!freshRideDoc.exists) {
          throw new HttpsError('not-found', 'Ride not found.');
        }
        const freshRideData = freshRideDoc.data()!;
        const freshStatus = String(freshRideData.status || '').toUpperCase();
        if (freshStatus === 'ACCEPTED' && freshRideData.driverId === driver.uid) {
          alreadyAcceptedBySelf = true;
          resolvedAcceptedFare = Number(freshRideData.acceptedFare ?? offeredFare);
          return;
        }
        if (freshStatus !== 'REQUESTED' || freshRideData.driverId) {
          throw new HttpsError('failed-precondition', 'Ride is no longer open for offers.');
        }

        transaction.update(rideRef, {
          driverId: driver.uid,
          acceptedFare: offeredFare,
          commissionAmount:
            Math.round(offeredFare * APP_CONSTANTS.COMMISSION_RATE_YEAR_ONE * 10) / 10,
          status: 'ACCEPTED',
          trackingToken,
          shareToken: trackingToken,
          acceptedAt: FieldValue.serverTimestamp(),
        });

        transaction.set(
          offerRef,
          {
            rideId: data.rideId,
            riderId: freshRideData.riderId || '',
            driverId: driver.uid,
            driverName: resolvedDriverName,
            counterFare: offeredFare,
            fare: offeredFare,
            etaMinutes: data.etaMinutes || 5,
            driverRating: driverData.rating || 5.0,
            driverVerified: Boolean(driverData.isVerified || isVerifiedCaptain),
            isCnicVerified,
            isLicenseVerified,
            verificationTier: isVerifiedCaptain ? 'verified_captain' : 'cnic_verified',
            driverBadges: Array.isArray(driverData.badges) ? driverData.badges : [],
            vehicleInfo: {
              make: (effectiveDriverData.vehicleMake as string) || 'SwiftRide',
              model: (effectiveDriverData.vehicleModel as string) || 'Vehicle',
              plate: (effectiveDriverData.vehiclePlate as string) || 'SWIFT-101',
              color: (effectiveDriverData.vehicleColor as string) || 'Standard',
            },
            status: 'ACCEPTED',
            resolvedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
            ...(existingOfferQuery.empty ? { createdAt: FieldValue.serverTimestamp() } : {}),
          },
          { merge: true }
        );
      });

      if (alreadyAcceptedBySelf) {
        logger.info('[submitOffer] idempotent retry satisfied', {
          rideId: data.rideId,
          driverId: driver.uid,
          totalMs: Date.now() - startMs,
        });
        return {
          success: true,
          status: 'ACCEPTED',
          rideId: data.rideId,
          offerId: offerRef.id,
          agreedFare: resolvedAcceptedFare,
          acceptedFare: resolvedAcceptedFare,
          idempotentRetry: true,
        };
      }

      // Expire other PENDING offers outside transaction
      const otherOffers = await db
        .collection(APP_CONSTANTS.COLLECTIONS.RIDE_OFFERS)
        .where('rideId', '==', data.rideId)
        .where('status', '==', 'PENDING')
        .get();
      if (!otherOffers.empty) {
        const batch = db.batch();
        otherOffers.forEach((doc) => {
          if (doc.id !== offerRef.id) {
            batch.update(doc.ref, { status: 'EXPIRED' });
          }
        });
        await batch.commit();
      }

      const sideEffects: Array<{ label: string; promise: Promise<unknown> }> = [
        {
          label: 'rtdb_ride_tracking',
          promise: withBoundedTimeout(
            rtdb.ref(`${APP_CONSTANTS.RTDB_NODES.RIDE_TRACKING}/${data.rideId}`).set({
              driverId: driver.uid,
              status: 'ACCEPTED',
              timestamp: Date.now(),
              heading: 0,
              speed: 0,
            }),
            3500,
            'rtdb_ride_tracking'
          ),
        },
        {
          label: 'rtdb_public_tracking',
          promise: withBoundedTimeout(
            rtdb.ref(`public_tracking/${trackingToken}`).update({
              status: 'ACCEPTED',
              driverName: resolvedDriverName,
              vehicleModel: `${(effectiveDriverData.vehicleMake as string) || ''} ${(effectiveDriverData.vehicleModel as string) || ''}`.trim(),
              vehiclePlate: (effectiveDriverData.vehiclePlate as string) || '',
              etaMinutes: data.etaMinutes || 5,
              updatedAt: Date.now(),
            }),
            3500,
            'rtdb_public_tracking'
          ),
        },
      ];

      if (rideData?.riderId) {
        sideEffects.push({
          label: 'fcm_offer_accepted',
          promise: withBoundedTimeout(
            sendPushToUser(rideData.riderId as string, {
              title: 'Captain Matched!',
              body: `${resolvedDriverName} accepted your ride at PKR ${offeredFare.toFixed(0)}.`,
              type: 'OFFER_ACCEPTED',
              rideId: data.rideId,
              extraData: {
                offerId: offerRef.id,
                agreedFare: offeredFare.toString(),
              },
            }),
            3500,
            'fcm_offer_accepted'
          ),
        });
      }

      const settled = await Promise.allSettled(sideEffects.map((s) => s.promise));
      settled.forEach((outcome, index) => {
        if (outcome.status === 'rejected') {
          logger.warn('[submitOffer] non-critical side effect failed/timed out', {
            rideId: data.rideId,
            label: sideEffects[index].label,
            reason: outcome.reason instanceof Error ? outcome.reason.message : String(outcome.reason),
          });
        }
      });

      logger.info('[submitOffer] accepted', {
        rideId: data.rideId,
        offerId: offerRef.id,
        totalMs: Date.now() - startMs,
      });

      return {
        success: true,
        status: 'ACCEPTED',
        rideId: data.rideId,
        offerId: offerRef.id,
        agreedFare: offeredFare,
        acceptedFare: offeredFare,
      };
    }

    if (!existingOfferQuery.empty) {
      const existingDoc = existingOfferQuery.docs[0];
      await existingDoc.ref.update({
        counterFare: offeredFare,
        fare: offeredFare,
        driverName: resolvedDriverName,
        etaMinutes: data.etaMinutes || 5,
        updatedAt: FieldValue.serverTimestamp(),
      });
      const nowMs = Date.now();
      const createdMs = parseTimestampMillis(rideData?.createdAt) ?? nowMs;
      const maxExpiresMs =
        parseTimestampMillis(rideData?.maxExpiresAt) ??
        createdMs + HARD_MAX_RIDE_LIFETIME_MS;
      const leaseSec = Number(
        rideData?.inactivityTimeoutSec ?? DEFAULT_INACTIVITY_TIMEOUT_SEC
      );
      const nextExpiresMs = computeNextExpiresAtMs({
        nowMs,
        inactivityTimeoutSec: leaseSec,
        maxExpiresAtMs: maxExpiresMs,
      });
      await rideRef
        .update({
          lastDriverActivityAt: FieldValue.serverTimestamp(),
          expiresAt: Timestamp.fromMillis(nextExpiresMs),
        })
        .catch(() => {});
      return {
        success: true,
        status: 'PENDING',
        offerId: existingDoc.id,
        counterFare: offeredFare,
        fare: offeredFare,
        updated: true,
      };
    }

    const offerRef = db.collection(APP_CONSTANTS.COLLECTIONS.RIDE_OFFERS).doc();
    await offerRef.set({
      rideId: data.rideId,
      riderId: rideData?.riderId || '',
      driverId: driver.uid,
      driverName: resolvedDriverName,
      counterFare: offeredFare,
      fare: offeredFare,
      etaMinutes: data.etaMinutes || 5,
      driverRating: driverData.rating || 5.0,
      driverVerified: Boolean(driverData.isVerified || isVerifiedCaptain),
      isCnicVerified,
      isLicenseVerified,
      verificationTier: isVerifiedCaptain ? 'verified_captain' : 'cnic_verified',
      driverBadges: Array.isArray(driverData.badges) ? driverData.badges : [],
      vehicleInfo: {
        make: (effectiveDriverData.vehicleMake as string) || 'SwiftRide',
        model: (effectiveDriverData.vehicleModel as string) || 'Vehicle',
        plate: (effectiveDriverData.vehiclePlate as string) || 'SWIFT-101',
        color: (effectiveDriverData.vehicleColor as string) || 'Standard',
      },
      status: 'PENDING',
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });

    const nowMs = Date.now();
    const createdMs = parseTimestampMillis(rideData?.createdAt) ?? nowMs;
    const maxExpiresMs =
      parseTimestampMillis(rideData?.maxExpiresAt) ??
      createdMs + HARD_MAX_RIDE_LIFETIME_MS;
    const leaseSec = Number(
      rideData?.inactivityTimeoutSec ?? DEFAULT_INACTIVITY_TIMEOUT_SEC
    );
    const nextExpiresMs = computeNextExpiresAtMs({
      nowMs,
      inactivityTimeoutSec: leaseSec,
      maxExpiresAtMs: maxExpiresMs,
    });
    await rideRef
      .update({
        lastDriverActivityAt: FieldValue.serverTimestamp(),
        expiresAt: Timestamp.fromMillis(nextExpiresMs),
      })
      .catch(() => {});

    // Notify rider of incoming driver offer/counter-offer
    if (rideData?.riderId) {
      await withBoundedTimeout(
        sendPushToUser(rideData.riderId, {
          title: 'New Offer Received!',
          body: `${effectiveDriverData.vehicleMake ? String(effectiveDriverData.vehicleMake) + ' Captain' : 'A driver'} offered PKR ${offeredFare.toFixed(0)} for your ride.`,
          type: 'COUNTER_OFFER',
          rideId: data.rideId,
          extraData: {
            offerId: offerRef.id,
            counterFare: offeredFare.toString(),
          },
        }),
        3500,
        'fcm_counter_offer'
      ).catch((err) => {
        logger.warn('[submitOffer] counter-offer push timed out/failed', {
          rideId: data.rideId,
          reason: err instanceof Error ? err.message : String(err),
        });
      });
    }

    return {
      success: true,
      status: 'PENDING',
      offerId: offerRef.id,
      counterFare: offeredFare,
      fare: offeredFare,
    };
    } catch (err) {
      if (err instanceof HttpsError) {
        logger.warn('submitOffer rejected', {
          code: err.code,
          message: err.message,
          rideId:
            typeof (request.data as Record<string, unknown> | undefined)?.rideId === 'string'
              ? (request.data as Record<string, unknown>).rideId
              : null,
          driverId: request.auth?.uid ?? null,
        });
      }
      throw err;
    }
  }
);
