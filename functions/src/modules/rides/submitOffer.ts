import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../../config/firebase';
import { APP_CONSTANTS, REQUIRE_DRIVER_VERIFICATION } from '../../config/constants';
import { VERIFICATION_POLICY } from '../../config/verificationPolicy';
import { assertRole } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { sendPushToUser } from '../notifications';
import { z } from 'zod';

const SubmitOfferSchema = z.object({
  rideId: z.string().min(1),
  counterFare: z.number().finite().min(50),
  etaMinutes: z.number().finite().nonnegative().optional(),
});

export const submitOffer = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: true },
  async (request) => {
    const driver = await assertRole(request, ['driver', 'admin']);
    const data = validateInput(SubmitOfferSchema, request.data);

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
    if (rideData?.riderId === driver.uid) {
      throw new HttpsError(
        'failed-precondition',
        'You cannot bid on your own passenger request. Use a second driver account to test.'
      );
    }
    if (rideData?.status !== 'REQUESTED') {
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

    const isCnicVerified = driverData.cnicStatus === 'verified';
    const isLicenseVerified = driverData.licenseStatus === 'verified';
    const isVerifiedCaptain = isCnicVerified && isLicenseVerified;

    if (
      (REQUIRE_DRIVER_VERIFICATION || VERIFICATION_POLICY.REQUIRE_CNIC_TO_GO_ONLINE) &&
      !isCnicVerified
    ) {
      throw new HttpsError(
        'failed-precondition',
        'Mandatory CNIC verification required before going online or bidding.'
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

    if (REQUIRE_DRIVER_VERIFICATION && !driverData.activeVehicleId) {
      throw new HttpsError(
        'failed-precondition',
        'Please select an active vehicle in My Garage before submitting offers.'
      );
    }

    if (driverData.status === 'banned' || driverData.isSuspended === true) {
      throw new HttpsError('permission-denied', 'Your driver account is suspended.');
    }

    const plate = driverData.vehiclePlate;
    if (!plate || plate === 'SWIFT-101' || plate === 'ABC-1234' || (!driverData.vehicleType && !driverData.vehicleMake)) {
      throw new HttpsError('failed-precondition', 'Please configure your vehicle details before submitting offers.');
    }

    // Women-Only mode offer submission gates
    if (rideData.femaleDriverOnly === true) {
      const isFemaleDriver = driverData.gender?.toLowerCase() === 'female' && driverData.isVerified === true;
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
      const vType = String(driverData.vehicleType || '').toLowerCase();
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

    if (!existingOfferQuery.empty) {
      const existingDoc = existingOfferQuery.docs[0];
      await existingDoc.ref.update({
        counterFare: data.counterFare,
        etaMinutes: data.etaMinutes || 5,
        updatedAt: FieldValue.serverTimestamp(),
      });
      return {
        success: true,
        offerId: existingDoc.id,
        counterFare: data.counterFare,
        updated: true,
      };
    }

    const offerRef = db.collection(APP_CONSTANTS.COLLECTIONS.RIDE_OFFERS).doc();
    await offerRef.set({
      rideId: data.rideId,
      riderId: rideData.riderId || '',
      driverId: driver.uid,
      counterFare: data.counterFare,
      etaMinutes: data.etaMinutes || 5,
      driverRating: driverData.rating || 5.0,
      driverVerified: Boolean(driverData.isVerified || isVerifiedCaptain),
      isCnicVerified,
      isLicenseVerified,
      verificationTier: isVerifiedCaptain ? 'verified_captain' : 'cnic_verified',
      driverBadges: Array.isArray(driverData.badges) ? driverData.badges : [],
      vehicleInfo: {
        make: driverData.vehicleMake || 'SwiftRide',
        model: driverData.vehicleModel || 'Vehicle',
        plate: driverData.vehiclePlate || 'SWIFT-101',
        color: driverData.vehicleColor || 'Standard',
      },
      status: 'PENDING',
      createdAt: FieldValue.serverTimestamp(),
    });

    // Notify rider of incoming driver offer/counter-offer
    if (rideData.riderId) {
      await sendPushToUser(rideData.riderId, {
        title: 'New Offer Received!',
        body: `${driverData.vehicleMake ? driverData.vehicleMake + ' Captain' : 'A driver'} offered Rs ${data.counterFare.toFixed(0)} for your ride.`,
        type: 'COUNTER_OFFER',
        rideId: data.rideId,
        extraData: {
          offerId: offerRef.id,
          counterFare: data.counterFare.toString(),
        },
      });
    }

    return {
      success: true,
      offerId: offerRef.id,
      counterFare: data.counterFare,
    };
  }
);
