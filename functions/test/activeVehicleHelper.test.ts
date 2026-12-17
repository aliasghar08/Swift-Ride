import { describe, it, expect } from 'vitest';
import { resolveOrMigrateActiveVehicle } from '../src/modules/drivers/activeVehicleHelper';

type DocMap = Map<string, Record<string, unknown>>;

function createMockFirestore(initial: Record<string, Record<string, unknown>> = {}) {
  const store: DocMap = new Map();
  for (const [k, v] of Object.entries(initial)) {
    store.set(k, { ...v });
  }

  function makeDocRef(path: string): any {
    return {
      id: path.split('/').pop()!,
      path,
      async get() {
        const data = store.get(path);
        return {
          id: path.split('/').pop()!,
          exists: data !== undefined,
          data: () => (data ? { ...data } : undefined),
        };
      },
      collection(sub: string) {
        return makeColRef(`${path}/${sub}`);
      },
    };
  }

  function makeColRef(colPath: string): any {
    return {
      path: colPath,
      doc(id: string) {
        return makeDocRef(`${colPath}/${id}`);
      },
      async get() {
        const prefix = `${colPath}/`;
        const docs: any[] = [];
        for (const [k, v] of store.entries()) {
          if (k.startsWith(prefix) && !k.slice(prefix.length).includes('/')) {
            const docId = k.slice(prefix.length);
            docs.push({
              id: docId,
              exists: true,
              ref: makeDocRef(k),
              data: () => ({ ...v }),
            });
          }
        }
        return { empty: docs.length === 0, size: docs.length, docs };
      },
    };
  }

  const db: any = {
    collection(name: string) {
      return makeColRef(name);
    },
    async runTransaction<T>(fn: (tx: any) => Promise<T>): Promise<T> {
      const tx = {
        async get(target: any) {
          return target.get();
        },
        set(ref: any, data: Record<string, unknown>, opts?: { merge?: boolean }) {
          const prev = opts?.merge ? store.get(ref.path) ?? {} : {};
          store.set(ref.path, { ...prev, ...data });
        },
        update(ref: any, data: Record<string, unknown>) {
          const prev = store.get(ref.path) ?? {};
          store.set(ref.path, { ...prev, ...data });
        },
      };
      return fn(tx);
    },
    _store: store,
  };

  return db;
}

describe('resolveOrMigrateActiveVehicle', () => {
  it('returns already_valid when activeVehicleId exists and points to a /vehicles doc', async () => {
    const uid = 'drv_valid';
    const db = createMockFirestore({
      [`drivers/${uid}`]: {
        activeVehicleId: 'veh_1',
        vehicleCount: 1,
        vehicleType: 'car',
        vehiclePlate: 'LEA-2021',
      },
      [`drivers/${uid}/vehicles/veh_1`]: {
        vehicleType: 'car',
        makeModel: 'Toyota Corolla',
        plateNumber: 'LEA-2021',
        color: 'White',
        modelYear: 2021,
        hasAc: true,
        seats: 4,
        isActive: true,
      },
    });

    const res = await resolveOrMigrateActiveVehicle(db, uid, db._store.get(`drivers/${uid}`));
    expect(res).not.toBeNull();
    expect(res!.action).toBe('already_valid');
    expect(res!.vehicleId).toBe('veh_1');
    expect(res!.plateNumber).toBe('LEA-2021');
  });

  it('adopts existing /vehicles doc when activeVehicleId is missing', async () => {
    const uid = 'drv_missing_id';
    const db = createMockFirestore({
      [`drivers/${uid}`]: {
        vehicleType: 'rikshaw',
      },
      [`drivers/${uid}/vehicles/veh_r1`]: {
        vehicleType: 'rikshaw',
        makeModel: 'Sazgar Auto',
        plateNumber: 'KHI-456',
        color: 'Green',
        modelYear: 2022,
        hasAc: false,
        seats: 2,
        isActive: true,
      },
    });

    const res = await resolveOrMigrateActiveVehicle(db, uid, db._store.get(`drivers/${uid}`));
    expect(res).not.toBeNull();
    expect(res!.action).toBe('adopted_active');
    expect(res!.vehicleId).toBe('veh_r1');
    expect(db._store.get(`drivers/${uid}`)?.activeVehicleId).toBe('veh_r1');
    expect(db._store.get(`drivers/${uid}`)?.vehicleCount).toBe(1);
  });

  it('auto-migrates legacy flat root bike fields idempotently without duplicates', async () => {
    const uid = '3TREASA09JOpC5AVwv0M35mDDtB3';
    const db = createMockFirestore({
      [`drivers/${uid}`]: {
        vehicleType: 'bike',
        vehicleMake: 'Honda',
        vehicleModel: 'CD 70',
        vehiclePlate: 'JGB-292',
        vehicleColor: 'Red',
        vehicleYear: 2022,
        seats: 1,
        acceptsStandardCarRides: true,
      },
    });

    const first = await resolveOrMigrateActiveVehicle(db, uid, db._store.get(`drivers/${uid}`));
    expect(first).not.toBeNull();
    expect(first!.action).toBe('migrated_legacy');
    expect(first!.vehicleId).toBe('legacy_JGB292');
    expect(first!.vehicleType).toBe('bike');
    expect(first!.driverRootFields.acceptsStandardCarRides).toBe(false);

    const driverDoc = db._store.get(`drivers/${uid}`);
    expect(driverDoc?.activeVehicleId).toBe('legacy_JGB292');
    expect(driverDoc?.acceptsStandardCarRides).toBe(false);

    // Second call must be idempotent and never create a duplicate vehicle doc
    const second = await resolveOrMigrateActiveVehicle(db, uid, driverDoc);
    expect(second).not.toBeNull();
    expect(second!.action).toBe('already_valid');
    expect(second!.vehicleId).toBe('legacy_JGB292');

    const vehicleKeys = [...db._store.keys()].filter((k) =>
      k.startsWith(`drivers/${uid}/vehicles/`)
    );
    expect(vehicleKeys).toEqual([`drivers/${uid}/vehicles/legacy_JGB292`]);
  });

  it('returns null when no valid vehicle exists anywhere (NO_VEHICLE_CONFIGURED)', async () => {
    const uid = 'drv_empty';
    const db = createMockFirestore({
      [`drivers/${uid}`]: {
        cnicStatus: 'verified',
      },
    });

    const res = await resolveOrMigrateActiveVehicle(db, uid, db._store.get(`drivers/${uid}`));
    expect(res).toBeNull();
  });
});
