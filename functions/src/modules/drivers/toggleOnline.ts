import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { db, rtdb, auth } from '../../config/firebase';
import { APP_CONSTANTS, REQUIRE_DRIVER_VERIFICATION } from '../../config/constants';
import { VERIFICATION_POLICY } from '../../config/verificationPolicy';
import { assertAuthenticated } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { z } from 'zod';

const ToggleOnlineSchema = z.object({
  isOnline: z.boolean(),
  femalePassengersOnly: z.boolean().optional(),
  currentLocation: z
    .object({
      lat: z.number().min(-90).max(90),
      lng: z.number().min(-180).max(180),
      geohash: z.string().min(1).max(12),
    })
    .optional(),
});

function withTimeout<T>(promise: Promise<T>, ms: number, label: string): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`${label} timed out after ${ms}ms`)), ms);
    promise.then(
      (val) => {
        clearTimeout(timer);
        resolve(val);
      },
      (err) => {
        clearTimeout(timer);
        reject(err);
      }
    );
  });
}

export const toggleOnline = onCall(
  {
    region: APP_CONSTANTS.REGION,
    enforceAppCheck: false,
    timeoutSeconds: 60,
    memory: '512MiB',
  },
  async (request) => {
    const caller = await assertAuthenticated(request);
    const data = validateInput(ToggleOnlineSchema, request.data);

    const userRef = db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(caller.uid);
    const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(caller.uid);
    const [userDoc, driverDoc] = await Promise.all([userRef.get(), driverRef.get()]);

    // 1. Permanently promote to dual-role ('both') + hasBeenOnlineAsDriver: true
    //    without ever downgrading existing 'both' or 'admin' accounts.
    if (!userDoc.exists) {
      await Promise.allSettled([
        userRef.set({
          phone: request.auth?.token?.phone_number || '',
          fullName: 'SwiftRide Driver',
          role: 'both',
          hasBeenOnlineAsDriver: true,
          rating: 5.0,
          totalRides: 0,
          fcmTokens: [],
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        }),
        auth.setCustomUserClaims(caller.uid, { role: 'both', hasBeenOnlineAsDriver: true }),
      ]);
    } else {
      const existingRole = userDoc.data()?.role;
      const nextRole = existingRole === 'admin' ? 'admin' : 'both';
      if (existingRole !== nextRole || userDoc.data()?.hasBeenOnlineAsDriver !== true) {
        await Promise.allSettled([
          userRef.update({
            role: nextRole,
            hasBeenOnlineAsDriver: true,
            updatedAt: FieldValue.serverTimestamp(),
          }),
          existingRole !== 'admin'
            ? auth.setCustomUserClaims(caller.uid, { role: 'both', hasBeenOnlineAsDriver: true })
            : Promise.resolve(),
        ]);
      }
    }

    // 2. Ensure driver profile exists, has registered vehicle details, and is verified

    if (!driverDoc.exists) {
      if (data.isOnline) {
        throw new HttpsError(
          'failed-precondition',
          'Please enter your vehicle details before going online.'
        );
      }
      return { success: false, isOnline: false };
    }

    const driverData = driverDoc.data();
    if (data.isOnline && (driverData?.status === 'banned' || driverData?.isSuspended === true)) {
      throw new HttpsError(
        'permission-denied',
        'Your driver account is suspended. Please contact support.'
      );
    }

    const isVerified = driverData?.isVerified === true;
    const frontStatus = String(driverData?.cnicFrontStatus || '').toUpperCase();
    const backStatus = String(driverData?.cnicBackStatus || '').toUpperCase();
    const bothSidesStatusVerified = frontStatus === 'VERIFIED' && backStatus === 'VERIFIED';
    let isCnicVerified =
      String(driverData?.cnicStatus || '').toLowerCase() === 'verified' ||
      isVerified ||
      bothSidesStatusVerified;

    if (bothSidesStatusVerified && String(driverData?.cnicStatus || '').toLowerCase() !== 'verified') {
      await driverRef.set(
        {
          cnicStatus: 'verified',
          cnicRejectionReason: null,
          cnicVerifiedAt: driverData?.cnicVerifiedAt ?? FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true }
      );
    }

    if (!isCnicVerified && data.isOnline) {
      const [frontSnap, backSnap] = await Promise.all([
        driverRef.collection('documents').doc('CNIC_FRONT').get(),
        driverRef.collection('documents').doc('CNIC_BACK').get(),
      ]);
      const frontVerified = String(frontSnap.data()?.status || '').toUpperCase() === 'VERIFIED';
      const backVerified = String(backSnap.data()?.status || '').toUpperCase() === 'VERIFIED';
      if (frontVerified && backVerified) {
        isCnicVerified = true;
        await driverRef.set(
          {
            cnicStatus: 'verified',
            cnicFrontStatus: 'VERIFIED',
            cnicBackStatus: 'VERIFIED',
            cnicRejectionReason: null,
            cnicVerifiedAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
          },
          { merge: true }
        );
      }
    }
    const isLicenseVerified = driverData?.licenseStatus === 'verified';
    const completedRides = Number(driverData?.totalRides ?? 0);
    const firstOnlineRaw = driverData?.firstOnlineAt;
    const firstOnlineMs = firstOnlineRaw?.toMillis ? firstOnlineRaw.toMillis() : null;
    const elapsedDays = firstOnlineMs != null ? (Date.now() - firstOnlineMs) / (1000 * 60 * 60 * 24) : 0;
    const isLicenseGraceExpired =
      VERIFICATION_POLICY.ENABLE_LICENSE_GRACE_PERIOD &&
      !isLicenseVerified &&
      (completedRides >= VERIFICATION_POLICY.LICENSE_GRACE_MAX_RIDES ||
        (firstOnlineMs != null && elapsedDays >= VERIFICATION_POLICY.LICENSE_GRACE_MAX_DAYS));

    const hasActiveVehicle = Boolean(driverData?.activeVehicleId);
    const plate = (driverData?.vehiclePlate || '').trim().toUpperCase();
    const make = (driverData?.vehicleMake || '').trim();
    const model = (driverData?.vehicleModel || '').trim();
    const year = Number(driverData?.vehicleYear);

    const dummyPlates = ['SWIFT-101', 'ABC-1234', 'AAA-0000', 'XXX-1234', 'ABC-1111', '000-0000', 'TEST-123'];
    const pakPlatePattern = /^[A-Z]{2,4}-[0-9]{1,4}(-[A-Z0-9]{1,4})?$/;
    const currentMaxYear = new Date().getFullYear() + 1;

    const hasValidVehicle = Boolean(
      plate &&
      !dummyPlates.includes(plate) &&
      pakPlatePattern.test(plate) &&
      make.length >= 2 &&
      model.length >= 2 &&
      !isNaN(year) &&
      year >= 1995 &&
      year <= currentMaxYear
    );

    if (
      (REQUIRE_DRIVER_VERIFICATION || VERIFICATION_POLICY.REQUIRE_CNIC_TO_GO_ONLINE) &&
      data.isOnline &&
      !isCnicVerified
    ) {
      throw new HttpsError(
        'failed-precondition',
        'Mandatory CNIC verification required before going online or bidding.'
      );
    }

    if (data.isOnline && isLicenseGraceExpired) {
      throw new HttpsError(
        'failed-precondition',
        'LICENSE_GRACE_EXPIRED: Your 15-ride / 14-day grace period has ended. Please upload your Driving License to go online.'
      );
    }

    if (data.isOnline && (!hasValidVehicle || (REQUIRE_DRIVER_VERIFICATION && !hasActiveVehicle))) {
      throw new HttpsError(
        'failed-precondition',
        'Please select or register an active Pakistani vehicle in My Garage before going online.'
      );
    }

    if (data.femalePassengersOnly === true) {
      const isFemale = driverData?.gender?.toLowerCase() === 'female';
      if (!isFemale || !isVerified) {
        throw new HttpsError(
          'permission-denied',
          'Women Passengers Only mode is exclusively available for verified female drivers.'
        );
      }
    }

    const firestoreUpdate = driverRef.update({
      isOnline: data.isOnline,
      ...(data.isOnline && !driverData?.firstOnlineAt ? { firstOnlineAt: FieldValue.serverTimestamp() } : {}),
      ...(data.femalePassengersOnly !== undefined ? { femalePassengersOnly: data.femalePassengersOnly } : {}),
      ...(data.currentLocation
        ? {
            currentLocation: {
              ...data.currentLocation,
              lastSeenAt: FieldValue.serverTimestamp(),
            },
          }
        : {}),
      updatedAt: FieldValue.serverTimestamp(),
    });

    // 3. Update RTDB live driver locations (bounded timeout so RTDB blips never stall Firestore)
    const rtdbUpdate = (
      data.isOnline && data.currentLocation
        ? rtdb.ref(`${APP_CONSTANTS.RTDB_NODES.DRIVER_LOCATIONS}/${caller.uid}`).set({
            lat: data.currentLocation.lat,
            lng: data.currentLocation.lng,
            heading: 0,
            speed: 0,
            isOnline: true,
            timestamp: Date.now(),
          })
        : rtdb.ref(`${APP_CONSTANTS.RTDB_NODES.DRIVER_LOCATIONS}/${caller.uid}/isOnline`).set(false)
    );

    const [fsRes, rtdbRes] = await Promise.allSettled([
      firestoreUpdate,
      withTimeout(rtdbUpdate, 4000, 'RTDB driver_locations update'),
    ]);

    if (fsRes.status === 'rejected') {
      throw fsRes.reason;
    }
    if (rtdbRes.status === 'rejected') {
      console.warn('[toggleOnline] Non-fatal RTDB sync warning:', rtdbRes.reason);
    }

    return {
      success: true,
      driverId: caller.uid,
      isOnline: data.isOnline,
    };
  }
);
