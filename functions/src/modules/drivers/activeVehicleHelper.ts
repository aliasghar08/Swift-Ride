import { FieldValue, Firestore } from 'firebase-admin/firestore';
import { APP_CONSTANTS } from '../../config/constants';
import { normalizePakistaniPlate } from '../ai/documentSchemas';

export type CanonicalVehicleType = 'bike' | 'rikshaw' | 'car' | 'sevenSeater';

export type ActiveVehicleResolutionAction =
  | 'already_valid'
  | 'adopted_active'
  | 'adopted_first'
  | 'migrated_legacy';

export interface ResolvedActiveVehicle {
  vehicleId: string;
  vehicleType: CanonicalVehicleType;
  makeModel: string;
  vehicleMake: string;
  vehicleModel: string;
  plateNumber: string;
  color: string;
  modelYear: number;
  hasAc: boolean;
  seats: number;
  vehicleCount: number;
  action: ActiveVehicleResolutionAction;
  driverRootFields: Record<string, unknown>;
}

export function normalizeVehicleType(raw: unknown): CanonicalVehicleType | null {
  if (typeof raw !== 'string') return null;
  const cleaned = raw.trim().toLowerCase();
  if (cleaned === 'bike' || cleaned === 'motorcycle' || cleaned === 'motorbike') {
    return 'bike';
  }
  if (cleaned === 'rikshaw' || cleaned === 'rickshaw' || cleaned === 'auto') {
    return 'rikshaw';
  }
  if (cleaned === 'car' || cleaned === 'sedan' || cleaned === 'hatchback' || cleaned === 'ride_mini') {
    return 'car';
  }
  if (cleaned === 'sevenseater' || cleaned === 'seven_seater' || cleaned === '7seater' || cleaned === 'van' || cleaned === 'suv') {
    return 'sevenSeater';
  }
  return null;
}

export function normalizeSeatsAndAc(
  vehicleType: CanonicalVehicleType,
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

export function splitMakeAndModel(makeModel: string): { vehicleMake: string; vehicleModel: string } {
  const parts = makeModel.trim().split(/\s+/).filter(Boolean);
  if (parts.length === 0) {
    return { vehicleMake: 'SwiftRide', vehicleModel: 'Vehicle' };
  }
  if (parts.length === 1) {
    return { vehicleMake: parts[0], vehicleModel: parts[0] };
  }
  return {
    vehicleMake: parts[0],
    vehicleModel: parts.slice(1).join(' '),
  };
}

export function buildRootMirrorPatch(
  vehicleId: string | null,
  vehicleCount: number,
  v: {
    vehicleType: CanonicalVehicleType;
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
    ...(v.vehicleType === 'bike' ? { acceptsStandardCarRides: false } : {}),
    updatedAt: FieldValue.serverTimestamp(),
  };
}

function buildResolvedFromVehicleDoc(
  vehicleId: string,
  data: Record<string, unknown>,
  vehicleCount: number,
  action: ActiveVehicleResolutionAction
): ResolvedActiveVehicle {
  const vehicleType = normalizeVehicleType(data.vehicleType) ?? 'car';
  const makeModel =
    (typeof data.makeModel === 'string' && data.makeModel.trim()) ||
    `${String(data.vehicleMake || '').trim()} ${String(data.vehicleModel || '').trim()}`.trim() ||
    'SwiftRide Vehicle';
  const { vehicleMake, vehicleModel } = splitMakeAndModel(makeModel);
  const plateNumber =
    normalizePakistaniPlate(String(data.plateNumber ?? data.vehiclePlate ?? '')) ||
    String(data.plateNumber ?? data.vehiclePlate ?? '').trim().toUpperCase();
  const color = (typeof data.color === 'string' && data.color.trim()) || 'Standard';
  const rawYear = Number(data.modelYear ?? data.year ?? 2020);
  const currentMaxYear = new Date().getFullYear() + 1;
  const modelYear =
    Number.isFinite(rawYear) && rawYear >= 1995 && rawYear <= currentMaxYear
      ? Math.trunc(rawYear)
      : 2020;
  const { seats, hasAc } = normalizeSeatsAndAc(
    vehicleType,
    typeof data.hasAc === 'boolean' ? data.hasAc : undefined,
    typeof data.seats === 'number' ? data.seats : undefined
  );

  const driverRootFields: Record<string, unknown> = {
    activeVehicleId: vehicleId,
    vehicleCount,
    vehicleType,
    vehicleMake,
    vehicleModel,
    vehiclePlate: plateNumber,
    vehicleColor: color,
    vehicleYear: modelYear,
    hasAc,
    seats,
    ...(vehicleType === 'bike' ? { acceptsStandardCarRides: false } : {}),
  };

  return {
    vehicleId,
    vehicleType,
    makeModel,
    vehicleMake,
    vehicleModel,
    plateNumber,
    color,
    modelYear,
    hasAc,
    seats,
    vehicleCount,
    action,
    driverRootFields,
  };
}

function getTimestampMillis(raw: unknown): number {
  if (raw && typeof (raw as { toMillis?: () => number }).toMillis === 'function') {
    return (raw as { toMillis: () => number }).toMillis();
  }
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    return raw;
  }
  return 0;
}

/**
 * Self-healing active vehicle resolver for drivers/{uid}.
 *
 * Priority 1: driverData.activeVehicleId exists and points to an existing /vehicles/{id} doc.
 * Priority 2: /vehicles subcollection has docs -> adopt isActive===true or most recently updated.
 * Priority 3: /vehicles is empty, but flat root driverData has valid vehicleType + plate + make/model ->
 *             deterministically migrate into /vehicles/legacy_{plate} and mirror onto drivers/{uid}.
 * Priority 4: No valid vehicle anywhere -> returns null.
 */
export async function resolveOrMigrateActiveVehicle(
  db: Firestore,
  uid: string,
  driverData: Record<string, unknown> | undefined | null,
  options?: { dryRun?: boolean }
): Promise<ResolvedActiveVehicle | null> {
  if (!uid || !driverData) return null;
  const dryRun = options?.dryRun === true;

  const driverRef = db.collection(APP_CONSTANTS.COLLECTIONS.DRIVERS).doc(uid);
  const vehiclesCol = driverRef.collection('vehicles');

  // Priority 1: Valid activeVehicleId pointing to an existing vehicle doc
  const existingActiveId =
    typeof driverData.activeVehicleId === 'string' ? driverData.activeVehicleId.trim() : '';

  if (existingActiveId) {
    const activeDoc = await vehiclesCol.doc(existingActiveId).get();
    if (activeDoc.exists) {
      const vData = activeDoc.data() || {};
      const resolved = buildResolvedFromVehicleDoc(
        activeDoc.id,
        vData,
        Number(driverData.vehicleCount || 1),
        'already_valid'
      );
      if (
        !dryRun &&
        resolved.vehicleType === 'bike' &&
        driverData.acceptsStandardCarRides !== false
      ) {
        await driverRef.set(
          { acceptsStandardCarRides: false, updatedAt: FieldValue.serverTimestamp() },
          { merge: true }
        );
      }
      return resolved;
    }
  }

  // Priority 2: Adopt an existing doc from /drivers/{uid}/vehicles
  const vehiclesSnap = await vehiclesCol.get();
  if (!vehiclesSnap.empty) {
    const activeMarked = vehiclesSnap.docs.find((d) => d.data()?.isActive === true);
    const chosenDoc =
      activeMarked ??
      [...vehiclesSnap.docs].sort(
        (a, b) =>
          getTimestampMillis(b.data()?.updatedAt ?? b.data()?.createdAt) -
          getTimestampMillis(a.data()?.updatedAt ?? a.data()?.createdAt)
      )[0];

    const action: ActiveVehicleResolutionAction = activeMarked ? 'adopted_active' : 'adopted_first';
    const resolved = buildResolvedFromVehicleDoc(
      chosenDoc.id,
      chosenDoc.data() || {},
      vehiclesSnap.size,
      action
    );

    if (!dryRun) {
      await db.runTransaction(async (tx) => {
        const freshSnap = await tx.get(vehiclesCol);
        if (freshSnap.empty) return;
        const target = freshSnap.docs.find((d) => d.id === chosenDoc.id) ?? freshSnap.docs[0];
        for (const doc of freshSnap.docs) {
          const shouldBeActive = doc.id === target.id;
          if (doc.data()?.isActive !== shouldBeActive) {
            tx.update(doc.ref, {
              isActive: shouldBeActive,
              updatedAt: FieldValue.serverTimestamp(),
            });
          }
        }
        const targetResolved = buildResolvedFromVehicleDoc(
          target.id,
          target.data() || {},
          freshSnap.size,
          action
        );
        tx.set(
          driverRef,
          buildRootMirrorPatch(target.id, freshSnap.size, {
            vehicleType: targetResolved.vehicleType,
            makeModel: targetResolved.makeModel,
            plateNumber: targetResolved.plateNumber,
            color: targetResolved.color,
            modelYear: targetResolved.modelYear,
            hasAc: targetResolved.hasAc,
            seats: targetResolved.seats,
          }),
          { merge: true }
        );
      });
    }

    return resolved;
  }

  // Priority 3: Legacy flat root auto-migration
  const rawType = normalizeVehicleType(driverData.vehicleType);
  const plateNumber = normalizePakistaniPlate(
    typeof driverData.vehiclePlate === 'string' ? driverData.vehiclePlate : null
  );
  const make = typeof driverData.vehicleMake === 'string' ? driverData.vehicleMake.trim() : '';
  const model = typeof driverData.vehicleModel === 'string' ? driverData.vehicleModel.trim() : '';
  const combinedMakeModel =
    (typeof driverData.makeModel === 'string' && driverData.makeModel.trim()) ||
    `${make} ${model}`.trim();

  if (!rawType || !plateNumber || combinedMakeModel.length < 2) {
    // Priority 4: No valid vehicle anywhere
    return null;
  }

  const sanitizedPlateId = plateNumber.replace(/[^A-Z0-9]/g, '');
  const autoId = `legacy_${sanitizedPlateId}`;
  const color =
    (typeof driverData.vehicleColor === 'string' && driverData.vehicleColor.trim()) || 'Standard';
  const rawYear = Number(driverData.vehicleYear ?? driverData.modelYear ?? 2020);
  const currentMaxYear = new Date().getFullYear() + 1;
  const modelYear =
    Number.isFinite(rawYear) && rawYear >= 1995 && rawYear <= currentMaxYear
      ? Math.trunc(rawYear)
      : 2020;
  const { seats, hasAc } = normalizeSeatsAndAc(
    rawType,
    typeof driverData.hasAc === 'boolean' ? driverData.hasAc : undefined,
    typeof driverData.seats === 'number' ? driverData.seats : undefined
  );

  const migratedVehicleDoc = {
    vehicleType: rawType,
    makeModel: combinedMakeModel,
    plateNumber,
    color,
    colorHex: '#1E293B',
    year: modelYear,
    modelYear,
    hasAc,
    seats,
    registrationDocUrl:
      typeof driverData.registrationDocUrl === 'string' ? driverData.registrationDocUrl : null,
    isVehicleVerified: Boolean(driverData.registrationDocUrl || driverData.isVerified),
    isActive: true,
    migratedFromRoot: true,
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  };

  if (dryRun) {
    return buildResolvedFromVehicleDoc(autoId, migratedVehicleDoc, 1, 'migrated_legacy');
  }

  const resolvedFromTx = await db.runTransaction(async (tx) => {
    const freshSnap = await tx.get(vehiclesCol);
    if (!freshSnap.empty) {
      const existing =
        freshSnap.docs.find((d) => d.data()?.isActive === true) ?? freshSnap.docs[0];
      const existingResolved = buildResolvedFromVehicleDoc(
        existing.id,
        existing.data() || {},
        freshSnap.size,
        existing.data()?.isActive === true ? 'adopted_active' : 'adopted_first'
      );
      if (existing.data()?.isActive !== true) {
        tx.update(existing.ref, { isActive: true, updatedAt: FieldValue.serverTimestamp() });
      }
      tx.set(
        driverRef,
        buildRootMirrorPatch(existing.id, freshSnap.size, {
          vehicleType: existingResolved.vehicleType,
          makeModel: existingResolved.makeModel,
          plateNumber: existingResolved.plateNumber,
          color: existingResolved.color,
          modelYear: existingResolved.modelYear,
          hasAc: existingResolved.hasAc,
          seats: existingResolved.seats,
        }),
        { merge: true }
      );
      return existingResolved;
    }

    const targetRef = vehiclesCol.doc(autoId);
    tx.set(targetRef, migratedVehicleDoc);
    tx.set(
      driverRef,
      buildRootMirrorPatch(autoId, 1, {
        vehicleType: rawType,
        makeModel: combinedMakeModel,
        plateNumber,
        color,
        modelYear,
        hasAc,
        seats,
      }),
      { merge: true }
    );

    return buildResolvedFromVehicleDoc(autoId, migratedVehicleDoc, 1, 'migrated_legacy');
  });

  return resolvedFromTx;
}
