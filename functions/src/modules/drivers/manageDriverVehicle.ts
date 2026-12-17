import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../../config/firebase';
import { APP_CONSTANTS } from '../../config/constants';
import { assertRole } from '../../middleware/auth';
import { validateInput } from '../../middleware/validation';
import { normalizePakistaniPlate } from '../ai/documentSchemas';
import { z } from 'zod';

const VehicleTypeSchema = z.enum(['bike', 'rikshaw', 'car', 'sevenSeater']);

const VehiclePayloadSchema = z.object({
  vehicleType: VehicleTypeSchema,
  makeModel: z.string().trim().min(2).max(80),
  plateNumber: z.string().trim().min(3).max(20),
  color: z.string().trim().min(2).max(40),
  colorHex: z.string().trim().max(16).optional(),
  modelYear: z.number().int().min(1995).max(new Date().getFullYear() + 1),
  hasAc: z.boolean().optional(),
  seats: z.number().int().min(1).max(8).optional(),
  registrationDocUrl: z.string().url().nullable().optional(),
});

const ManageDriverVehicleSchema = z.object({
  operation: z.enum(['add', 'update', 'setActive', 'delete']),
  vehicleId: z.string().min(1).optional(),
  vehicle: VehiclePayloadSchema.optional(),
});

const ACTIVE_RIDE_STATUSES = ['ACCEPTED', 'DRIVER_ARRIVED', 'ARRIVED', 'IN_PROGRESS'];
const MAX_VEHICLES_PER_DRIVER = 5;

function normalizeSeatsAndAc(
  vehicleType: z.infer<typeof VehicleTypeSchema>,
  requestedHasAc?: boolean,
  requestedSeats?: number
): { seats: number; hasAc: boolean } {
  switch (vehicleType) {
    case 'bike':
      return { seats: 1, hasAc: false };
    case 'rikshaw': {
      const seats = requestedSeats === 3 ? 3 : 2;
      return { seats, hasAc: false };
    }
    case 'car':
      return { seats: 4, hasAc: Boolean(requestedHasAc) };
    case 'sevenSeater':
      return { seats: 6, hasAc: requestedHasAc !== false };
  }
}

function splitMakeAndModel(makeModel: string): { vehicleMake: string; vehicleModel: string } {
  const parts = makeModel.trim().split(/\s+/);
  if (parts.length <= 1) {
    return { vehicleMake: parts[0] || makeModel, vehicleModel: parts[0] || makeModel };
  }
  return {
    vehicleMake: parts[0],
    vehicleModel: parts.slice(1).join(' '),
  };
}

function buildRootMirrorPatch(
  vehicleId: string | null,
  vehicleCount: number,
  v: {
    vehicleType: z.infer<typeof VehicleTypeSchema>;
    makeModel: string;
    plateNumber: string;
    color: string;
    modelYear: number;
    hasAc: boolean;
    seats: number;
  } | null
): Record<string, unknown> {
  if (!vehicleId || !v) {
    return {
      activeVehicleId: null,
      vehicleCount,
      updatedAt: FieldValue.serverTimestamp(),
    };
  }
  const { vehicleMake, vehicleModel } = splitMakeAndModel(v.makeModel);
  return {
    activeVehicleId: vehicleId,
    vehicleCount,
    vehicleType: v.vehicleType,
    vehicleMake,
    vehicleModel,
    vehiclePlate: v.plateNumber,
    vehicleColor: v.color,
    vehicleYear: v.modelYear,
    hasAc: v.hasAc,
    seats: v.seats,
    updatedAt: FieldValue.serverTimestamp(),
  };
}

async function assertNoActiveRide(driverId: string): Promise<void> {
  const activeRideSnap = await db
    .collection(APP_CONSTANTS.COLLECTIONS.RIDES)
    .where('driverId', '==', driverId)
    .where('status', 'in', ACTIVE_RIDE_STATUSES)
    .limit(1)
    .get();

  if (!activeRideSnap.empty) {
    throw new HttpsError(
      'failed-precondition',
      'Finish your active ride before switching or removing vehicles.'
    );
  }
}

export const manageDriverVehicle = onCall(
  { region: APP_CONSTANTS.REGION, enforceAppCheck: false },
  async (request) => {
    const caller = await assertRole(request, ['driver', 'both', 'admin']);
    const data = validateInput(ManageDriverVehicleSchema, request.data);
    const driverId = caller.uid;

    const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(driverId);
    const vehiclesCol = driverRef.collection('vehicles');

    if (data.operation === 'setActive' || data.operation === 'delete') {
      if (!data.vehicleId) {
        throw new HttpsError('invalid-argument', 'vehicleId is required for this operation.');
      }
      await assertNoActiveRide(driverId);
    }

    if (data.operation === 'add') {
      if (!data.vehicle) {
        throw new HttpsError('invalid-argument', 'vehicle payload is required for add.');
      }
      const plateNumber = normalizePakistaniPlate(data.vehicle.plateNumber);
      if (!plateNumber) {
        throw new HttpsError(
          'invalid-argument',
          'Invalid Pakistani registration plate format (e.g. LEA-2021).'
        );
      }
      const { seats, hasAc } = normalizeSeatsAndAc(
        data.vehicle.vehicleType,
        data.vehicle.hasAc,
        data.vehicle.seats
      );

      const result = await db.runTransaction(async (tx) => {
        const existingSnap = await tx.get(vehiclesCol);
        if (existingSnap.size >= MAX_VEHICLES_PER_DRIVER) {
          throw new HttpsError(
            'resource-exhausted',
            `You can register at most ${MAX_VEHICLES_PER_DRIVER} vehicles in My Garage.`
          );
        }

        const duplicate = existingSnap.docs.some(
          (doc) => (doc.data().plateNumber || '').toUpperCase() === plateNumber
        );
        if (duplicate) {
          throw new HttpsError('already-exists', `Vehicle ${plateNumber} is already in your garage.`);
        }

        const isFirst = existingSnap.empty;
        const newRef = vehiclesCol.doc();
        const vehicleData = {
          vehicleType: data.vehicle!.vehicleType,
          makeModel: data.vehicle!.makeModel.trim(),
          plateNumber,
          color: data.vehicle!.color.trim(),
          colorHex: data.vehicle!.colorHex || '#1E293B',
          year: data.vehicle!.modelYear,
          modelYear: data.vehicle!.modelYear,
          hasAc,
          seats,
          registrationDocUrl: data.vehicle!.registrationDocUrl ?? null,
          isVehicleVerified: Boolean(data.vehicle!.registrationDocUrl),
          isActive: isFirst,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        };

        tx.set(newRef, vehicleData);
        const newCount = existingSnap.size + 1;
        if (isFirst) {
          tx.set(
            driverRef,
            buildRootMirrorPatch(newRef.id, newCount, {
              vehicleType: vehicleData.vehicleType,
              makeModel: vehicleData.makeModel,
              plateNumber: vehicleData.plateNumber,
              color: vehicleData.color,
              modelYear: vehicleData.modelYear,
              hasAc: vehicleData.hasAc,
              seats: vehicleData.seats,
            }),
            { merge: true }
          );
        } else {
          tx.set(driverRef, { vehicleCount: newCount, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
        }

        return { vehicleId: newRef.id, isActive: isFirst, vehicleCount: newCount };
      });

      return { success: true, operation: 'add', ...result };
    }

    if (data.operation === 'update') {
      if (!data.vehicleId || !data.vehicle) {
        throw new HttpsError('invalid-argument', 'vehicleId and vehicle payload are required for update.');
      }
      const plateNumber = normalizePakistaniPlate(data.vehicle.plateNumber);
      if (!plateNumber) {
        throw new HttpsError(
          'invalid-argument',
          'Invalid Pakistani registration plate format (e.g. LEA-2021).'
        );
      }
      const { seats, hasAc } = normalizeSeatsAndAc(
        data.vehicle.vehicleType,
        data.vehicle.hasAc,
        data.vehicle.seats
      );

      await db.runTransaction(async (tx) => {
        const existingSnap = await tx.get(vehiclesCol);
        const targetDoc = existingSnap.docs.find((d) => d.id === data.vehicleId);
        if (!targetDoc) {
          throw new HttpsError('not-found', 'Vehicle not found in your garage.');
        }

        const duplicate = existingSnap.docs.some(
          (d) => d.id !== data.vehicleId && (d.data().plateNumber || '').toUpperCase() === plateNumber
        );
        if (duplicate) {
          throw new HttpsError('already-exists', `Another vehicle already uses plate ${plateNumber}.`);
        }

        const updatedFields = {
          vehicleType: data.vehicle!.vehicleType,
          makeModel: data.vehicle!.makeModel.trim(),
          plateNumber,
          color: data.vehicle!.color.trim(),
          colorHex: data.vehicle!.colorHex || targetDoc.data().colorHex || '#1E293B',
          year: data.vehicle!.modelYear,
          modelYear: data.vehicle!.modelYear,
          hasAc,
          seats,
          registrationDocUrl:
            data.vehicle!.registrationDocUrl !== undefined
              ? data.vehicle!.registrationDocUrl
              : targetDoc.data().registrationDocUrl ?? null,
          updatedAt: FieldValue.serverTimestamp(),
        };

        tx.update(targetDoc.ref, updatedFields);

        if (targetDoc.data().isActive === true) {
          tx.set(
            driverRef,
            buildRootMirrorPatch(targetDoc.id, existingSnap.size, {
              vehicleType: updatedFields.vehicleType,
              makeModel: updatedFields.makeModel,
              plateNumber: updatedFields.plateNumber,
              color: updatedFields.color,
              modelYear: updatedFields.modelYear,
              hasAc: updatedFields.hasAc,
              seats: updatedFields.seats,
            }),
            { merge: true }
          );
        }
      });

      return { success: true, operation: 'update', vehicleId: data.vehicleId };
    }

    if (data.operation === 'setActive') {
      const targetId = data.vehicleId!;
      await db.runTransaction(async (tx) => {
        const existingSnap = await tx.get(vehiclesCol);
        const targetDoc = existingSnap.docs.find((d) => d.id === targetId);
        if (!targetDoc) {
          throw new HttpsError('not-found', 'Vehicle not found in your garage.');
        }

        for (const doc of existingSnap.docs) {
          const shouldBeActive = doc.id === targetId;
          if (doc.data().isActive !== shouldBeActive) {
            tx.update(doc.ref, { isActive: shouldBeActive, updatedAt: FieldValue.serverTimestamp() });
          }
        }

        const v = targetDoc.data();
        tx.set(
          driverRef,
          buildRootMirrorPatch(targetId, existingSnap.size, {
            vehicleType: v.vehicleType,
            makeModel: v.makeModel,
            plateNumber: v.plateNumber,
            color: v.color,
            modelYear: v.modelYear ?? v.year,
            hasAc: Boolean(v.hasAc),
            seats: Number(v.seats || 4),
          }),
          { merge: true }
        );
      });

      return { success: true, operation: 'setActive', activeVehicleId: targetId };
    }

    // operation === 'delete'
    const targetId = data.vehicleId!;
    const deleteResult = await db.runTransaction(async (tx) => {
      const driverSnap = await tx.get(driverRef);
      const existingSnap = await tx.get(vehiclesCol);
      const targetDoc = existingSnap.docs.find((d) => d.id === targetId);
      if (!targetDoc) {
        throw new HttpsError('not-found', 'Vehicle not found in your garage.');
      }

      const wasActive = targetDoc.data().isActive === true;
      if (wasActive && driverSnap.data()?.isOnline === true) {
        throw new HttpsError(
          'failed-precondition',
          'Go offline or switch to another vehicle before deleting your active vehicle.'
        );
      }

      tx.delete(targetDoc.ref);
      const remaining = existingSnap.docs.filter((d) => d.id !== targetId);
      const newCount = remaining.length;

      if (wasActive && remaining.length > 0) {
        const nextDoc = remaining[0];
        const nv = nextDoc.data();
        tx.update(nextDoc.ref, { isActive: true, updatedAt: FieldValue.serverTimestamp() });
        tx.set(
          driverRef,
          buildRootMirrorPatch(nextDoc.id, newCount, {
            vehicleType: nv.vehicleType,
            makeModel: nv.makeModel,
            plateNumber: nv.plateNumber,
            color: nv.color,
            modelYear: nv.modelYear ?? nv.year,
            hasAc: Boolean(nv.hasAc),
            seats: Number(nv.seats || 4),
          }),
          { merge: true }
        );
        return { deletedVehicleId: targetId, activeVehicleId: nextDoc.id, vehicleCount: newCount };
      }

      if (wasActive) {
        tx.set(driverRef, buildRootMirrorPatch(null, 0, null), { merge: true });
        return { deletedVehicleId: targetId, activeVehicleId: null, vehicleCount: 0 };
      }

      tx.set(driverRef, { vehicleCount: newCount, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
      return {
        deletedVehicleId: targetId,
        activeVehicleId: driverSnap.data()?.activeVehicleId ?? null,
        vehicleCount: newCount,
      };
    });

    return { success: true, operation: 'delete', ...deleteResult };
  }
);
