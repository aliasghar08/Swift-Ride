import * as admin from 'firebase-admin';
import { db, messaging } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';

export interface SwiftRidePushPayload {
  title: string;
  body: string;
  type:
    | 'NEW_RIDE_REQUEST'
    | 'COUNTER_OFFER'
    | 'OFFER_ACCEPTED'
    | 'DRIVER_ARRIVED'
    | 'SAFETY_ALERT'
    | 'RIDE_REQUEST'
    | 'RIDE_STATUS_UPDATE'
    | 'NEW_CHAT_MESSAGE'
    | 'EN_ROUTE_POOL_REQUEST'
    | 'SOS';
  rideId: string;
  extraData?: Record<string, string>;
}

export interface PushDispatchResult {
  sentCount: number;
  failureCount: number;
}

function extractTokensFromDoc(data: FirebaseFirestore.DocumentData | undefined): string[] {
  if (!data) return [];
  const collected: string[] = [];
  if (Array.isArray(data.fcmTokens)) {
    for (const raw of data.fcmTokens) {
      if (typeof raw === 'string' && raw.trim().length > 0) {
        collected.push(raw.trim());
      }
    }
  }
  if (typeof data.fcmToken === 'string' && data.fcmToken.trim().length > 0) {
    collected.push(data.fcmToken.trim());
  }
  return collected;
}

export async function resolveUserFcmTokens(uid: string): Promise<{
  tokens: string[];
  userData?: FirebaseFirestore.DocumentData;
  driverData?: FirebaseFirestore.DocumentData;
}> {
  const [userDoc, driverDoc] = await Promise.all([
    db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(uid).get(),
    db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(uid).get(),
  ]);
  const userData = userDoc.data();
  const driverData = driverDoc.data();
  const deduped = new Set<string>([
    ...extractTokensFromDoc(userData),
    ...extractTokensFromDoc(driverData),
  ]);
  return {
    tokens: Array.from(deduped),
    userData,
    driverData,
  };
}

export function buildPushMulticastMessage(
  tokens: string[],
  payload: SwiftRidePushPayload
): admin.messaging.MulticastMessage {
  return {
    tokens,
    notification: {
      title: payload.title,
      body: payload.body,
    },
    data: {
      type: payload.type,
      rideId: payload.rideId,
      click_action: 'FLUTTER_NOTIFICATION_CLICK',
      ...(payload.extraData ?? {}),
    },
    android: {
      priority: 'high',
      ttl: 60000,
      notification: {
        channelId: 'swift_ride_dispatch',
        sound: 'default',
        priority: 'max',
        visibility: 'public',
      },
    },
    apns: {
      headers: { 'apns-priority': '10' },
      payload: {
        aps: {
          sound: 'default',
          badge: 1,
          'content-available': 1,
        },
      },
    },
  };
}

export async function sendPushToUser(
  uid: string,
  payload: SwiftRidePushPayload
): Promise<PushDispatchResult> {
  try {
    const { tokens, userData, driverData } = await resolveUserFcmTokens(uid);
    if (tokens.length === 0) return { sentCount: 0, failureCount: 0 };

    const message = buildPushMulticastMessage(tokens, payload);
    const response = await messaging.sendEachForMulticast(message);

    // Prune expired/uninstalled tokens automatically from both users and drivers
    const invalidTokens: string[] = [];
    response.responses.forEach((res, idx) => {
      if (
        !res.success &&
        (res.error?.code === 'messaging/registration-token-not-registered' ||
          res.error?.code === 'messaging/invalid-registration-token')
      ) {
        invalidTokens.push(tokens[idx]);
      }
    });

    if (invalidTokens.length > 0) {
      const invalidSet = new Set(invalidTokens);
      const userRef = db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(uid);
      const userCleanup: Record<string, unknown> = {
        fcmTokens: admin.firestore.FieldValue.arrayRemove(...invalidTokens),
      };
      if (typeof userData?.fcmToken === 'string' && invalidSet.has(userData.fcmToken)) {
        userCleanup.fcmToken = admin.firestore.FieldValue.delete();
      }
      await userRef.update(userCleanup).catch(() => {});

      const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(uid);
      const driverCleanup: Record<string, unknown> = {
        fcmTokens: admin.firestore.FieldValue.arrayRemove(...invalidTokens),
      };
      if (typeof driverData?.fcmToken === 'string' && invalidSet.has(driverData.fcmToken)) {
        driverCleanup.fcmToken = admin.firestore.FieldValue.delete();
      }
      await driverRef.update(driverCleanup).catch(() => {});
    }

    return {
      sentCount: response.successCount,
      failureCount: response.failureCount,
    };
  } catch (err) {
    console.warn(`[PushNotification] Failed to send push to user ${uid}:`, err);
    return { sentCount: 0, failureCount: 0 };
  }
}

export async function sendPushToDrivers(
  driverIds: string[],
  payload: SwiftRidePushPayload
): Promise<number> {
  const results = await Promise.all(
    driverIds.map((driverId) => sendPushToUser(driverId, payload))
  );
  return results.reduce((sum, r) => sum + r.sentCount, 0);
}

// Backward-compatible wrapper for existing triggers
export async function sendNotificationToUser(
  userId: string,
  payload: { title: string; body: string; data?: Record<string, string> }
): Promise<PushDispatchResult> {
  const typeStr = (payload.data?.type as any) || 'RIDE_STATUS_UPDATE';
  const rideIdStr = payload.data?.rideId || '';
  return sendPushToUser(userId, {
    title: payload.title,
    body: payload.body,
    type: typeStr,
    rideId: rideIdStr,
    extraData: payload.data,
  });
}

export async function notifyDriversOfRide(
  driverIds: string[],
  rideId: string,
  pickupAddress: string,
  offeredFare: number,
  bookedSeats: number = 1,
  totalSeats: number = 4,
  cargoMeta?: { weightKg: number; sizePreset?: string; isFragile?: boolean },
  dropoffAddress?: string,
  vehicleType?: string,
  distanceKm?: number
): Promise<number> {
  if (driverIds.length === 0) return 0;
  const emptySeats = Math.max(0, totalSeats - bookedSeats);
  if (!cargoMeta && emptySeats <= 0) return 0;

  const fareRounded = Math.round(offeredFare);
  const vehicleLabel = vehicleType ? vehicleType.toUpperCase() : 'RIDE';
  const title = cargoMeta
    ? `New Cargo • ${cargoMeta.weightKg} kg • PKR ${fareRounded}`
    : `New ${vehicleLabel} Request • PKR ${fareRounded}`;

  const routeSegment = dropoffAddress
    ? `${pickupAddress} -> ${dropoffAddress}`
    : pickupAddress;
  const distanceSegment =
    typeof distanceKm === 'number' && Number.isFinite(distanceKm) && distanceKm > 0
      ? ` (${distanceKm.toFixed(1)} km)`
      : '';
  const body = cargoMeta
    ? `${routeSegment}${distanceSegment}${cargoMeta.sizePreset ? ` • ${cargoMeta.sizePreset}` : ''}`
    : `${routeSegment}${distanceSegment} • ${emptySeats} seat${emptySeats === 1 ? '' : 's'} needed`;

  const payload: SwiftRidePushPayload = {
    title,
    body,
    type: 'NEW_RIDE_REQUEST',
    rideId,
    extraData: {
      fare: fareRounded.toString(),
      offeredFare: offeredFare.toString(),
      pickupAddress,
      ...(dropoffAddress ? { dropoffAddress } : {}),
      bookedSeats: bookedSeats.toString(),
      totalSeats: totalSeats.toString(),
      emptySeats: emptySeats.toString(),
      ...(cargoMeta
        ? {
            bookingType: 'cargo',
            weightKg: cargoMeta.weightKg.toString(),
          }
        : {}),
    },
  };

  return sendPushToDrivers(driverIds, payload);
}

export async function notifyDriverOfPoolDetour(
  driverId: string,
  poolData: {
    rideId: string;
    parentRideId: string;
    detourKm: number;
    extraEarningsPkr: number;
    pickupAddress: string;
    dropoffAddress: string;
    bookedSeats: number;
  }
): Promise<void> {
  const title = `En-Route Co-Rider Offer! (+PKR ${poolData.extraEarningsPkr.toFixed(0)})`;
  const body = `Pickup on your way: ${poolData.pickupAddress} • +${poolData.detourKm.toFixed(1)} km detour (${poolData.bookedSeats} seat${poolData.bookedSeats > 1 ? 's' : ''})`;

  const payload: SwiftRidePushPayload = {
    title,
    body,
    type: 'EN_ROUTE_POOL_REQUEST',
    rideId: poolData.rideId,
    extraData: {
      parentRideId: poolData.parentRideId,
      detourKm: poolData.detourKm.toFixed(2),
      extraEarningsPkr: poolData.extraEarningsPkr.toFixed(0),
      pickupAddress: poolData.pickupAddress,
      dropoffAddress: poolData.dropoffAddress,
      bookedSeats: poolData.bookedSeats.toString(),
    },
  };

  await sendPushToUser(driverId, payload);
}
