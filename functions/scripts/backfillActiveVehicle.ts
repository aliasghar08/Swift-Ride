import * as admin from 'firebase-admin';
import { resolveOrMigrateActiveVehicle } from '../src/modules/drivers/activeVehicleHelper';

admin.initializeApp({ projectId: 'swift-ride-5ab75' });
const db = admin.firestore();

function maskPlate(plate: string): string {
  const parts = plate.split('-');
  if (parts.length <= 1) {
    return plate.length > 2 ? `${plate.slice(0, 2)}***` : '***';
  }
  return `${parts[0]}-${parts.slice(1).map((p) => '*'.repeat(p.length)).join('-')}`;
}

async function main() {
  const apply = process.argv.includes('--apply');
  const snap = await db.collection('drivers').get();

  const summary = {
    scanned: snap.size,
    alreadyValid: 0,
    adoptedActive: 0,
    adoptedFirst: 0,
    migratedLegacy: 0,
    noVehicle: 0,
  };

  const affected: Array<{
    uid: string;
    action: string;
    vehicleId: string;
    vehicleType: string;
    maskedPlate: string;
  }> = [];

  for (const doc of snap.docs) {
    const res = await resolveOrMigrateActiveVehicle(db, doc.id, doc.data(), {
      dryRun: !apply,
    });

    if (!res) {
      summary.noVehicle++;
      continue;
    }

    switch (res.action) {
      case 'already_valid':
        summary.alreadyValid++;
        break;
      case 'adopted_active':
        summary.adoptedActive++;
        affected.push({
          uid: doc.id,
          action: res.action,
          vehicleId: res.vehicleId,
          vehicleType: res.vehicleType,
          maskedPlate: maskPlate(res.plateNumber),
        });
        break;
      case 'adopted_first':
        summary.adoptedFirst++;
        affected.push({
          uid: doc.id,
          action: res.action,
          vehicleId: res.vehicleId,
          vehicleType: res.vehicleType,
          maskedPlate: maskPlate(res.plateNumber),
        });
        break;
      case 'migrated_legacy':
        summary.migratedLegacy++;
        affected.push({
          uid: doc.id,
          action: res.action,
          vehicleId: res.vehicleId,
          vehicleType: res.vehicleType,
          maskedPlate: maskPlate(res.plateNumber),
        });
        break;
    }
  }

  console.log(`[backfillActiveVehicle] Mode: ${apply ? 'APPLY' : 'DRY-RUN'}`);
  console.log(JSON.stringify(summary, null, 2));
  for (const item of affected) {
    console.log(
      `  - ${item.uid}: action=${item.action} vehicleId=${item.vehicleId} type=${item.vehicleType} plate=${item.maskedPlate}`
    );
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
