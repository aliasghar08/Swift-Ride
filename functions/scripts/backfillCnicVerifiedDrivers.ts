import * as admin from 'firebase-admin';

admin.initializeApp({ projectId: 'swift-ride-5ab75' });
const db = admin.firestore();

async function main() {
  const apply = process.argv.includes('--apply');
  const snap = await db.collection('drivers').get();

  const toUpdate: Array<{
    uid: string;
    patch: Record<string, unknown>;
    reason: string;
  }> = [];

  for (const doc of snap.docs) {
    const d = doc.data();
    const cnicStatus = String(d.cnicStatus ?? '').trim().toLowerCase();
    const front = String(d.cnicFrontStatus ?? '').trim().toLowerCase();
    const back = String(d.cnicBackStatus ?? '').trim().toLowerCase();
    const verificationStatusUpper = String(d.verificationStatus ?? '').trim().toUpperCase();
    const isRejectedOrReview =
      cnicStatus === 'rejected' ||
      cnicStatus === 'needs_review' ||
      d.cnicEditNeedsReview === true ||
      verificationStatusUpper === 'NEEDS_REVIEW' ||
      verificationStatusUpper === 'REJECTED';
    const isCnicVerified =
      !isRejectedOrReview &&
      (cnicStatus === 'verified' || (front === 'verified' && back === 'verified'));
    const isLicenseVerified = String(d.licenseStatus ?? '').trim().toLowerCase() === 'verified';

    const needsVerificationFix =
      isCnicVerified &&
      (d.isVerified !== true ||
        String(d.verificationStatus ?? '').toUpperCase() !== 'VERIFIED' ||
        cnicStatus !== 'verified' ||
        d.isVerifiedCaptain !== isLicenseVerified);

    const isBikeWithCarFlag =
      String(d.vehicleType ?? '').toLowerCase() === 'bike' && d.acceptsStandardCarRides === true;

    if (!needsVerificationFix && !isBikeWithCarFlag) continue;

    const patch: Record<string, unknown> = {
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    };
    const reasons: string[] = [];

    if (needsVerificationFix) {
      patch.cnicStatus = 'verified';
      patch.isVerified = true;
      patch.verificationStatus = 'VERIFIED';
      patch.isVerifiedCaptain = isLicenseVerified;
      patch.rejectionReason = null;
      reasons.push(`isVerified=${d.isVerified}->true,verificationStatus=${d.verificationStatus}->VERIFIED`);
    }
    if (isBikeWithCarFlag) {
      patch.acceptsStandardCarRides = false;
      reasons.push('bike:acceptsStandardCarRides=true->false');
    }

    toUpdate.push({ uid: doc.id, patch, reason: reasons.join('; ') });
  }

  console.log(`[backfillCnicVerifiedDrivers] Mode: ${apply ? 'APPLY' : 'DRY-RUN'}`);
  console.log(`Scanned drivers: ${snap.size}, Affected drivers: ${toUpdate.length}`);
  for (const item of toUpdate) {
    console.log(`  - ${item.uid}: ${item.reason}`);
  }

  if (apply && toUpdate.length > 0) {
    let batch = db.batch();
    let count = 0;
    for (const item of toUpdate) {
      batch.set(db.collection('drivers').doc(item.uid), item.patch, { merge: true });
      count++;
      if (count % 400 === 0) {
        await batch.commit();
        batch = db.batch();
      }
    }
    await batch.commit();
    console.log(`Applied updates to ${toUpdate.length} driver documents.`);
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
