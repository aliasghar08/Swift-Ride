import { onDocumentCreated } from 'firebase-functions/v2/firestore';
import { FieldValue } from 'firebase-admin/firestore';
import { db, rtdb } from '../config/firebase';
import { APP_CONSTANTS, REQUIRE_DRIVER_VERIFICATION } from '../config/constants';
import { isDriverCnicCleared } from '../config/verificationPolicy';
import {
  notifyDriversOfRide,
  notifyDriverOfPoolDetour,
  sendNotificationToUser,
} from '../modules/notifications';
import { resolveCityFootprint } from '../utils/cityFootprint';
import { getVehiclePoolingProfile } from '../modules/rides/recalculateSharedFares';
import { computePoolLowerBoundKm } from '../utils/poolDpOptimizer';
import { BinaryHeap } from '../utils/binaryHeap';
import * as geofire from 'geofire-common';

export function partitionPriorityFavoriteDrivers(
  topDriverIds: string[],
  favoriteDriverIds: string[]
): { favoriteTopIds: string[]; regularTopIds: string[] } {
  const favSet = new Set(favoriteDriverIds);
  const favoriteTopIds: string[] = [];
  const regularTopIds: string[] = [];
  for (const id of topDriverIds) {
    if (favSet.has(id)) {
      favoriteTopIds.push(id);
    } else {
      regularTopIds.push(id);
    }
  }
  return { favoriteTopIds, regularTopIds };
}

export const onRideCreated = onDocumentCreated(
  {
    document: `${APP_CONSTANTS.COLLECTIONS.RIDES}/{rideId}`,
    region: 'asia-south1',
    memory: '512MiB',
    timeoutSeconds: 300,
  },
  async (event) => {
    const snapshot = event.data;
    if (!snapshot) return;

    const rideData = snapshot.data();
    const rideId = event.params.rideId;

    if (rideData.status !== 'REQUESTED') return;

    const trackingToken =
      typeof rideData.trackingToken === 'string' && rideData.trackingToken.trim()
        ? rideData.trackingToken.trim()
        : null;
    if (trackingToken) {
      // Await bounded RTDB seeding so Cloud Run Gen 2 does not throttle the
      // container before public_tracking/{trackingToken} finishes writing.
      let timer: ReturnType<typeof setTimeout> | undefined;
      const rtdbWrite = rtdb
        .ref(`public_tracking/${trackingToken}`)
        .set({
          status: 'REQUESTED',
          bookingType: rideData.bookingType ?? 'ride',
          pickupAddress: rideData.pickup?.address ?? '',
          dropoffAddress: rideData.dropoff?.address ?? '',
          etaMinutes: Math.max(1, Math.round(Number(rideData.durationMin ?? 5))),
          updatedAt: Date.now(),
        });
      rtdbWrite.catch(() => {});
      await Promise.allSettled([
        Promise.race([
          rtdbWrite.finally(() => {
            if (timer) clearTimeout(timer);
          }),
          new Promise<void>((resolve) => {
            timer = setTimeout(resolve, 3500);
          }),
        ]),
      ]);
    }

    const pickupGeo = rideData.pickup?.geopoint;
    const dropoffGeo = rideData.dropoff?.geopoint;
    if (!pickupGeo) return;

    const center: [number, number] = [pickupGeo.latitude, pickupGeo.longitude];
    const cityFootprint = resolveCityFootprint(center[0], center[1]);
    const tier1RadiusKm = cityFootprint.dispatchTier1Km;
    const tier2RadiusKm = cityFootprint.dispatchTier2Km;

    const queryDriversWithinRadius = async (radiusKm: number) => {
      const bounds = geofire.geohashQueryBounds(center, radiusKm * 1000);
      const found: Array<{ id: string; distanceKm: number }> = [];
      const seenIds = new Set<string>();

      for (const b of bounds) {
        const buildBaseQuery = () => {
          let q = db
            .collection(APP_CONSTANTS.COLLECTIONS.DRIVERS)
            .where('isOnline', '==', true);

          if (REQUIRE_DRIVER_VERIFICATION) {
            q = q.where('isVerified', '==', true).where('cnicStatus', '==', 'verified');
          }
          return q;
        };

        const boundSnaps: FirebaseFirestore.QuerySnapshot[] = [];
        try {
          boundSnaps.push(
            await buildBaseQuery()
              .orderBy('currentLocation.geohash')
              .startAt(b[0])
              .endAt(b[1])
              .get()
          );
        } catch (err) {
          console.warn('Geohash query note (currentLocation.geohash):', err);
        }

        // Fallback for driver docs storing top-level `geohash`
        try {
          boundSnaps.push(
            await buildBaseQuery()
              .orderBy('geohash')
              .startAt(b[0])
              .endAt(b[1])
              .get()
          );
        } catch (_) {}

        for (const snap of boundSnaps) {
          for (const doc of snap.docs) {
            if (seenIds.has(doc.id)) continue;
            if (rideData.riderId && doc.id === rideData.riderId) continue;
            const dData = doc.data();

            // Seat capacity check (if driver vehicle specifies seats)
            const requestedSeats = Number(rideData.bookedSeats ?? 1);
            const driverSeats = Number(dData.seats ?? dData.maxSeats ?? dData.vehicle?.seats);
            if (Number.isFinite(driverSeats) && driverSeats > 0 && requestedSeats > driverSeats) {
              continue;
            }

            // Women-Only mode dispatch rules:
            if (rideData.femaleDriverOnly === true) {
              if (dData.gender?.toLowerCase() !== 'female' || !isDriverCnicCleared(dData)) {
                continue;
              }
            }
            if (dData.femalePassengersOnly === true) {
              if (rideData.riderGender?.toLowerCase() !== 'female') {
                continue;
              }
            }

            const reqType = (rideData.vehicleType || '').toLowerCase();
            const dVehicleType = (dData.vehicleType || dData.vehicle?.type || '').toLowerCase();

            // Cargo eligibility matching (acceptsCargo, maxCargoWeightKg, TRUNK_BOX gate)
            if (rideData.bookingType === 'cargo') {
              if (dData.acceptsCargo === false) continue;
              const cargoWeight = Number(rideData.cargoDetails?.weightKg ?? 0);
              const sizePreset = String(rideData.cargoDetails?.sizePreset || 'SHOEBOX');
              const isBike = dVehicleType.includes('bike');
              if (sizePreset === 'TRUNK_BOX' && isBike) continue;
              const rawMax = Number(dData.maxCargoWeightKg);
              const hasRack = dData.hasDeliveryRack === true;
              const driverMaxWeight =
                Number.isFinite(rawMax) && rawMax > 0
                  ? Math.min(rawMax, 25)
                  : isBike
                    ? (hasRack ? 15 : 10)
                    : 25;
              if (cargoWeight <= 0 || cargoWeight > driverMaxWeight) continue;
            }

            // Vehicle compatibility matching:

            const isRideSevenSeater =
              reqType === 'sevenseater' ||
              reqType === 'seven_seater' ||
              reqType === '7seater' ||
              reqType === 'van' ||
              reqType === 'mpv';
            const isDriverSevenSeater =
              dVehicleType === 'sevenseater' ||
              dVehicleType === 'seven_seater' ||
              dVehicleType === '7seater' ||
              dVehicleType === 'van' ||
              dVehicleType === 'mpv';

            if (isRideSevenSeater) {
              if (!isDriverSevenSeater) continue;
            } else if (
              reqType === 'car' ||
              reqType === 'car_economy' ||
              reqType === 'car_ac' ||
              reqType === 'comfort' ||
              reqType === 'sedan'
            ) {
              const isDriverCar =
                dVehicleType === 'car' ||
                dVehicleType === 'sedan' ||
                dVehicleType === 'car_economy' ||
                dVehicleType === 'car_ac' ||
                dVehicleType === 'comfort';

              if (!isDriverCar) {
                if (isDriverSevenSeater) {
                  if (dData.acceptsStandardCarRides === false) continue;
                } else if (dVehicleType) {
                  continue;
                }
              }
            } else if (reqType && dVehicleType) {
              if (reqType.includes('bike') && !dVehicleType.includes('bike')) continue;
              if (reqType.includes('rik') && !dVehicleType.includes('rik')) continue;
            }

            const lat = dData.currentLocation?.lat;
            const lng = dData.currentLocation?.lng;
            if (lat !== undefined && lng !== undefined) {
              // Greedy rectangular bounding-box pre-filter before Haversine
              const latDelta = radiusKm / 110.574;
              const lngDelta = radiusKm / (111.32 * Math.max(0.2, Math.cos((center[0] * Math.PI) / 180)));
              if (Math.abs(lat - center[0]) > latDelta || Math.abs(lng - center[1]) > lngDelta) {
                continue;
              }
              const distanceInKm = geofire.distanceBetween([lat, lng], center);
              if (distanceInKm <= radiusKm) {
                seenIds.add(doc.id);
                found.push({ id: doc.id, distanceKm: distanceInKm });
              }
            }
          }
        }
      }
      return found;
    };

    // Progressive two-tier geohash dispatch (Tier 1 -> Tier 2; 15 km for scheduled/intercity)
    const effectiveTier2RadiusKm =
      rideData.isIntercity === true || rideData.isScheduled === true
        ? Math.max(tier2RadiusKm, 15)
        : tier2RadiusKm;
    let dispatchTier = 1;
    let dispatchRadiusKm = tier1RadiusKm;
    let matchingDrivers = await queryDriversWithinRadius(tier1RadiusKm);
    if (matchingDrivers.length < 5 && effectiveTier2RadiusKm > tier1RadiusKm) {
      dispatchTier = 2;
      dispatchRadiusKm = effectiveTier2RadiusKm;
      matchingDrivers = await queryDriversWithinRadius(effectiveTier2RadiusKm);
    }

    // 3. Select top K nearest drivers via bounded Max-Heap in O(N log K)
    const topDrivers = BinaryHeap.topK(
      matchingDrivers,
      APP_CONSTANTS.MAX_BROADCAST_DRIVERS,
      (a, b) => a.distanceKm - b.distanceKm
    );
    const topDriverIds = topDrivers.map((d) => d.id);

    // 4. Send FCM notifications to matching drivers
    const totalSeats = getVehiclePoolingProfile(rideData.vehicleType || 'car').maxPassengerSeats;
    const bookedSeats = rideData.bookedSeats ?? 1;

    const stopsCount = Array.isArray(rideData.stops) ? rideData.stops.length : 0;
    const pickupSummary = stopsCount > 0
      ? `${rideData.pickup.address} (${stopsCount} stop${stopsCount > 1 ? 's' : ''})`
      : rideData.pickup.address;

    const cargoMeta =
      rideData.bookingType === 'cargo' && rideData.cargoDetails
        ? {
            weightKg: Number(rideData.cargoDetails.weightKg ?? 1),
            sizePreset: rideData.cargoDetails.sizePreset as string | undefined,
            isFragile: rideData.cargoDetails.isFragile === true,
          }
        : undefined;

    // 3b. Priority head-start dispatch for online Favorite Captains
    let favoriteDriverIds: string[] = [];
    if (rideData.riderId) {
      try {
        const riderDoc = await db
          .collection(APP_CONSTANTS.COLLECTIONS.USERS)
          .doc(rideData.riderId)
          .get();
        const rawFavs = riderDoc.data()?.favoriteDriverIds;
        if (Array.isArray(rawFavs)) {
          favoriteDriverIds = rawFavs.map((id) => String(id));
        }
      } catch (_) {}
    }
    const { favoriteTopIds, regularTopIds } = partitionPriorityFavoriteDrivers(
      topDriverIds,
      favoriteDriverIds
    );

    let pushSentCount = 0;
    if (favoriteTopIds.length > 0) {
      const favResults = await Promise.allSettled(
        favoriteTopIds.map((favId) =>
          sendNotificationToUser(favId, {
            title: 'Favorite Passenger Request ⭐',
            body: `${pickupSummary} • PKR ${Math.round(rideData.offeredFare)} (5s priority head-start)`,
            data: {
              rideId,
              type: 'FAVORITE_PASSENGER_REQUEST',
              priorityHeadStart: 'true',
            },
          })
        )
      );
      for (const r of favResults) {
        if (r.status === 'fulfilled') {
          pushSentCount += r.value.sentCount;
        }
      }
    }

    pushSentCount += await notifyDriversOfRide(
      regularTopIds,
      rideId,
      pickupSummary,
      rideData.offeredFare,
      bookedSeats,
      totalSeats,
      cargoMeta,
      rideData.dropoff?.address,
      rideData.vehicleType,
      rideData.distanceKm
    );

    // Write live propagation telemetry onto rides/{rideId} for Passenger UI stepper
    await snapshot.ref.set(
      {
        notifiedDriverCount: topDriverIds.length,
        pushSentCount,
        dispatchTier,
        dispatchRadiusKm,
        lastPropagatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true }
    );

    console.log(
      `Dispatched ride request ${rideId} to ${topDriverIds.length} nearby drivers within ${APP_CONSTANTS.MATCHING_INITIAL_RADIUS_KM}km.`
    );

    // 5. En-Route Corridor Matching (Dynamic Seat Pooling)
    // Skip dynamic seat pooling when the ride has intermediate transit stops.
    if (stopsCount === 0 && totalSeats >= 2 && dropoffGeo) {
      try {
        const activeRidesSnap = await db
          .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
          .where('status', 'in', ['ACCEPTED', 'DRIVER_ARRIVED', 'IN_PROGRESS'])
          .limit(20)
          .get();

        const dropoffCoord: [number, number] = [dropoffGeo.latitude, dropoffGeo.longitude];

        for (const aDoc of activeRidesSnap.docs) {
          const aRide = aDoc.data();
          if (!aRide.driverId || aDoc.id === rideId) continue;

          // Check remaining capacity on the active vehicle
          const activeBooked = aRide.bookedSeats ?? 1;
          const activeVehicleSeats = getVehiclePoolingProfile(aRide.vehicleType || 'car').maxPassengerSeats;
          const activeRemaining = aRide.remainingSeats ?? Math.max(0, activeVehicleSeats - activeBooked);

          if (activeRemaining < bookedSeats) continue;

          // Driver location
          const dLat = aRide.driverLocation?.lat;
          const dLng = aRide.driverLocation?.lng;
          const driverCoord: [number, number] =
            dLat !== undefined && dLng !== undefined
              ? [dLat, dLng]
              : aRide.pickup?.geopoint
              ? [aRide.pickup.geopoint.latitude, aRide.pickup.geopoint.longitude]
              : center;

          const existingDropoffGeo = aRide.dropoff?.geopoint;
          if (!existingDropoffGeo) continue;
          const existingDropoffCoord: [number, number] = [
            existingDropoffGeo.latitude,
            existingDropoffGeo.longitude,
          ];

          const poolProfile = getVehiclePoolingProfile(aRide.vehicleType, cityFootprint.name);
          // Greedy O(1) triangular-inequality lower-bound pruning before detour math
          const lowerBoundKm = computePoolLowerBoundKm(
            driverCoord,
            center,
            dropoffCoord,
            existingDropoffCoord,
          );
          if (poolProfile.maxPassengerSeats < 2 || lowerBoundKm > poolProfile.maxDetourKm) {
            continue;
          }

          // Haversine Detour Calculation:
          // Added Detour = dist(Driver, NewPickup) + dist(NewPickup, NewDropoff) + dist(NewDropoff, ExistingDropoff) - dist(Driver, ExistingDropoff)
          const distDriverToNewPickup = geofire.distanceBetween(driverCoord, center);
          const distNewPickupToNewDrop = geofire.distanceBetween(center, dropoffCoord);
          const distNewDropToExistingDrop = geofire.distanceBetween(dropoffCoord, existingDropoffCoord);
          const distDirect = geofire.distanceBetween(driverCoord, existingDropoffCoord);

          const addedDetourKm = Math.max(
            0,
            distDriverToNewPickup + distNewPickupToNewDrop + distNewDropToExistingDrop - distDirect
          );
          const sharedOverlapKm = Math.max(
            0,
            distDirect - Math.max(0, distDriverToNewPickup + distNewDropToExistingDrop)
          );

          if (
            poolProfile.maxPassengerSeats >= 2 &&
            addedDetourKm <= poolProfile.maxDetourKm &&
            sharedOverlapKm >= poolProfile.minOverlapKm
          ) {
            await notifyDriverOfPoolDetour(aRide.driverId, {
              rideId,
              parentRideId: aDoc.id,
              detourKm: addedDetourKm,
              extraEarningsPkr: rideData.offeredFare,
              pickupAddress: rideData.pickup.address,
              dropoffAddress: rideData.dropoff.address,
              bookedSeats,
            });
            console.log(
              `Dispatched en-route pool offer for ride ${rideId} to driver ${aRide.driverId} (detour: ${addedDetourKm.toFixed(2)} km)`
            );
          }
        }
      } catch (poolErr) {
        console.warn('En-route pool matching note:', poolErr);
      }
    }
  }
);
