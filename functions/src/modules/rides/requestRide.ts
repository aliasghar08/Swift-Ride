import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { logger } from 'firebase-functions/v2';
import { FieldValue, Timestamp } from 'firebase-admin/firestore';
import { randomBytes } from 'crypto';
import { db } from '../../config/firebase';
import { APP_CONSTANTS, calculateSuggestedFare } from '../../config/constants';
import { assertAuthenticated } from '../../middleware/auth';
import { validateInput, GeoLocationSchema } from '../../middleware/validation';
import { getVehiclePoolingProfile } from './recalculateSharedFares';
import {
  DEFAULT_INACTIVITY_TIMEOUT_SEC,
  HARD_MAX_RIDE_LIFETIME_MS,
} from './inactivityTimeout';
import { z } from 'zod';

const RideStopSchema = z.object({
  stopIndex: z.number().int().min(0).max(2).optional(),
  location: GeoLocationSchema,
  status: z.enum(['pending', 'arrived', 'completed', 'skipped']).optional().default('pending'),
  waitDurationSec: z.number().int().min(0).optional().default(0),
});

const CargoDetailsSchema = z.object({
  title: z.string().min(1).max(120),
  category: z.string().min(1).max(60).optional().default('Documents'),
  weightKg: z.number().finite().min(0.1).max(25.0),
  weightTier: z.enum(['LIGHT_0_5', 'MEDIUM_5_12', 'HEAVY_12_20', 'HEAVY_12_25']).optional(),
  sizePreset: z.enum(['FLYER', 'SHOEBOX', 'MEDIUM_CARTON', 'TRUNK_BOX']).optional().default('SHOEBOX'),
  speedMode: z.enum(['DIRECT_EXPRESS', 'ROUTE_SAVER_BATCH']).optional().default('DIRECT_EXPRESS'),
  isFragile: z.boolean().optional().default(false),
  acceptedContentDeclaration: z.boolean().optional().default(true),
  notes: z.string().max(300).nullable().optional(),
  recipientName: z.string().min(1).max(100),
  recipientPhone: z.string().min(5).max(30),
  senderName: z.string().max(100).nullable().optional(),
  senderPhone: z.string().max(30).nullable().optional(),
  payer: z.enum(['SENDER', 'RECIPIENT']).optional().default('SENDER'),
  packagePhotoUrl: z.string().max(1000).nullable().optional(),
});

const RequestRideSchema = z.object({
  pickup: GeoLocationSchema,
  dropoff: GeoLocationSchema,
  offeredFare: z.number().finite().min(50),
  distanceKm: z.number().finite().nonnegative(),
  durationMin: z.number().finite().nonnegative(),
  vehicleType: z.string().optional().default('car'),
  bookedSeats: z.number().int().min(1).max(6).optional().default(1),
  isAutoNegotiateEnabled: z.boolean().optional().default(false),
  maxAutoAcceptFare: z.number().finite().min(50).nullable().optional(),
  femaleDriverOnly: z.boolean().optional().default(false),
  riderGender: z.string().optional(),
  stops: z.array(RideStopSchema).max(3).optional().default([]),
  bookingType: z.enum(['ride', 'cargo']).optional().default('ride'),
  cargoDetails: CargoDetailsSchema.nullable().optional(),
  isScheduled: z.boolean().optional().default(false),
  scheduledAt: z.string().nullable().optional(),
  isIntercity: z.boolean().optional().default(false),
  corridorTag: z.string().max(80).nullable().optional(),
  pickupNote: z.string().max(120).nullable().optional(),
});

let isWarmInstance = false;

export const requestRide = onCall(
  {
    region: APP_CONSTANTS.REGION,
    enforceAppCheck: false,
    memory: '512MiB',
    timeoutSeconds: 60,
  },
  async (request) => {
    const startMs = Date.now();
    const coldStart = !isWarmInstance;
    isWarmInstance = true;

    const authStartMs = Date.now();
    const caller = await assertAuthenticated(request);
    const authMs = Date.now() - authStartMs;
    const data = validateInput(RequestRideSchema, request.data);

    let parsedScheduledAt: Date | null = null;
    if (data.isScheduled) {
      if (!data.scheduledAt) {
        throw new HttpsError('invalid-argument', 'scheduledAt is required for scheduled rides.');
      }
      const ms = Date.parse(data.scheduledAt);
      if (!Number.isFinite(ms)) {
        throw new HttpsError('invalid-argument', 'Invalid scheduledAt timestamp.');
      }
      const nowMs = Date.now();
      const minMs = nowMs + 25 * 60 * 1000;
      const maxMs = nowMs + 7 * 24 * 60 * 60 * 1000;
      if (ms < minMs || ms > maxMs) {
        throw new HttpsError(
          'invalid-argument',
          'Scheduled rides must be between 30 minutes and 7 days from now.'
        );
      }
      parsedScheduledAt = new Date(ms);
    }
    const isIntercity = data.isIntercity || data.distanceKm >= 35;

    if (data.bookingType === 'cargo') {
      if (!data.cargoDetails || data.cargoDetails.weightKg <= 0 || data.cargoDetails.weightKg > 25) {
        throw new HttpsError(
          'invalid-argument',
          'Swift Cargo requires valid cargoDetails with weightKg between 0.1 kg and 25.0 kg.'
        );
      }
      if (
        data.cargoDetails.speedMode === 'ROUTE_SAVER_BATCH' &&
        (data.cargoDetails.weightKg > 5 ||
          data.cargoDetails.isFragile ||
          !['FLYER', 'SHOEBOX'].includes(data.cargoDetails.sizePreset ?? 'SHOEBOX'))
      ) {
        throw new HttpsError(
          'invalid-argument',
          'Route Saver Batch is restricted to non-fragile Flyer/Shoebox parcels up to 5.0 kg.'
        );
      }
    }

    // Enforce vehicle seat capacity bounds
    const vType = (data.vehicleType || 'car').toLowerCase();
    const maxCapacity = getVehiclePoolingProfile(vType).maxPassengerSeats;
    const bookedSeats = data.bookedSeats ?? 1;
    if (bookedSeats > maxCapacity) {
      throw new HttpsError(
        'invalid-argument',
        `Booked seats (${bookedSeats}) exceeds maximum capacity of ${maxCapacity} for ${vType}.`
      );
    }

    // Fetch user profile to verify gender if femaleDriverOnly is requested
    const readsStartMs = Date.now();
    const userDoc = await db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(caller.uid).get();
    const readsMs = Date.now() - readsStartMs;
    const userProfileGender = userDoc.data()?.gender?.toLowerCase();

    if (data.femaleDriverOnly) {
      if (userProfileGender && userProfileGender !== 'female') {
        throw new HttpsError(
          'failed-precondition',
          'Women-Only ride matching is exclusively for female passengers.'
        );
      }
      // If gender was specified in the request or user profile, save it
      if (!userProfileGender && data.riderGender?.toLowerCase() === 'female') {
        await userDoc.ref.set(
          {
            gender: 'female',
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
      }
    }

    const effectiveRiderGender = data.riderGender || userProfileGender || (data.femaleDriverOnly ? 'female' : null);

    // Generate 4-digit verification PIN (and Delivery OTP for cargo)
    const pin = Math.floor(1000 + Math.random() * 9000).toString();
    const deliveryOtp =
      data.bookingType === 'cargo'
        ? Math.floor(1000 + Math.random() * 9000).toString()
        : null;
    const suggestedFare = calculateSuggestedFare(data.distanceKm, data.durationMin);

    const normalizedStops = (data.stops ?? []).map((s, idx) => ({
      stopIndex: idx,
      location: s.location,
      status: 'pending' as const,
      waitDurationSec: 0,
    }));
    const effectiveBookedSeats =
      normalizedStops.length > 0 && maxCapacity >= 2 ? maxCapacity : bookedSeats;

    const cleanPickupNote = data.pickupNote?.trim().slice(0, 80) || '';
    const trackingToken = randomBytes(16).toString('hex');
    const rideRef = db.collection(APP_CONSTANTS.COLLECTIONS.RIDES).doc();
    const nowMs = Date.now();
    const ridePayload = {
      riderId: caller.uid,
      driverId: null,
      status: 'REQUESTED',
      pickup: data.pickup,
      ...(cleanPickupNote ? { pickupNote: cleanPickupNote } : {}),
      dropoff: data.dropoff,
      offeredFare: data.offeredFare,
      suggestedFare,
      acceptedFare: null,
      distanceKm: data.distanceKm,
      durationMin: data.durationMin,
      vehicleType: data.vehicleType,
      bookedSeats: effectiveBookedSeats,
      isAutoNegotiateEnabled: data.isAutoNegotiateEnabled,
      maxAutoAcceptFare: data.maxAutoAcceptFare ?? null,
      femaleDriverOnly: data.femaleDriverOnly,
      riderGender: effectiveRiderGender,
      commissionAmount: Math.round(data.offeredFare * APP_CONSTANTS.COMMISSION_RATE_YEAR_ONE * 10) / 10, // 2% commission
      paymentIntentId: null,
      paymentStatus: 'pending',
      safetyFlags: [],
      shareToken: trackingToken,
      trackingToken,
      pin,
      isScheduled: data.isScheduled,
      scheduledAt: parsedScheduledAt ? parsedScheduledAt.toISOString() : null,
      isIntercity,
      corridorTag: data.corridorTag ?? null,
      bookingType: data.bookingType,
      ...(data.bookingType === 'cargo' && data.cargoDetails
        ? {
            cargoDetails: {
              ...data.cargoDetails,
              pickupPin: pin,
              deliveryOtp,
            },
          }
        : {}),
      ...(normalizedStops.length > 0
        ? { stops: normalizedStops, currentStopIndex: 0, isShared: false }
        : { isShared: false }),
      ttlSeconds: DEFAULT_INACTIVITY_TIMEOUT_SEC,
      inactivityTimeoutSec: DEFAULT_INACTIVITY_TIMEOUT_SEC,
      expiresAt: Timestamp.fromMillis(nowMs + DEFAULT_INACTIVITY_TIMEOUT_SEC * 1000),
      maxExpiresAt: Timestamp.fromMillis(nowMs + HARD_MAX_RIDE_LIFETIME_MS),
      lastPassengerActivityAt: FieldValue.serverTimestamp(),
      lastDriverActivityAt: null,
      notifiedDriverCount: 0,
      dispatchTier: 1,
      dispatchRadiusKm: 5,
      lastPropagatedAt: null,
      declinedByDrivers: [],
      viewedByDrivers: [],
      createdAt: FieldValue.serverTimestamp(),
      completedAt: null,
    };

    const writeStartMs = Date.now();
    await rideRef.set(ridePayload);
    const writeMs = Date.now() - writeStartMs;

    logger.info('[requestRide] timing', {
      rideId: rideRef.id,
      coldStart,
      authMs,
      readsMs,
      writeMs,
      totalMs: Date.now() - startMs,
    });

    return {
      success: true,
      rideId: rideRef.id,
      pin,
      deliveryOtp,
      trackingToken,
      bookingType: data.bookingType,
      suggestedFare,
      offeredFare: data.offeredFare,
    };
  }
);
