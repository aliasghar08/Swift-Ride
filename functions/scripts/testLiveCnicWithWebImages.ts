import * as fs from 'fs';
import * as path from 'path';
import * as admin from 'firebase-admin';

const PROJECT_ID = 'swift-ride-5ab75';
const STORAGE_BUCKET = `${PROJECT_ID}.firebasestorage.app`;
const WEB_API_KEY = process.env.FIREBASE_WEB_API_KEY || 'AIzaSyA43Ral7l47XFAVOl1Q4hBbMp5uV8DEGeg';
const ENDPOINT = `https://us-central1-${PROJECT_ID}.cloudfunctions.net/verifyDriverDocument`;
const CNIC_DETECTOR_URL = 'https://cnic-detector-113634488038.us-central1.run.app/predict';
const SAMPLE_DIR = '/tmp/swiftride_web_cnic_test';
const TEST_EMAIL = 'test_web_cnic_probe@swiftride.test';

interface SampleImage {
  path: string;
  mime: string;
  source: string;
}

function prepareSamples(): {
  front: SampleImage;
  back: SampleImage;
  nonCnic: SampleImage;
} {
  const repoRoot = process.cwd();
  const frontPath = path.join(SAMPLE_DIR, 'cnic_front.jpg');
  const backPath = path.join(SAMPLE_DIR, 'cnic_back.jpg');
  const nonCnicPath = path.join(SAMPLE_DIR, 'non_cnic_control.jpg');

  const front: SampleImage = fs.existsSync(frontPath)
    ? { path: frontPath, mime: 'image/jpeg', source: 'local-nadra-specimen (/tmp/swiftride_web_cnic_test/cnic_front.jpg)' }
    : {
        path: path.join(repoRoot, 'ml_pipeline/dist/preview_samples/01_snic_front_upright.png'),
        mime: 'image/png',
        source: 'local-nadra-specimen (fallback)',
      };

  const back: SampleImage = fs.existsSync(backPath)
    ? { path: backPath, mime: 'image/jpeg', source: 'local-nadra-specimen (/tmp/swiftride_web_cnic_test/cnic_back.jpg)' }
    : {
        path: path.join(repoRoot, 'ml_pipeline/dist/preview_samples/04_cnic_back_upright.png'),
        mime: 'image/png',
        source: 'local-nadra-specimen (fallback)',
      };

  const nonCnic: SampleImage = fs.existsSync(nonCnicPath)
    ? { path: nonCnicPath, mime: 'image/jpeg', source: 'https://picsum.photos/800/600.jpg' }
    : {
        path: path.join(repoRoot, 'ml_pipeline/dist/preview_samples/12_non_cnic_receipt.png'),
        mime: 'image/png',
        source: 'local-non-cnic-control (fallback)',
      };

  return { front, back, nonCnic };
}

async function uploadToFirebaseStorage(
  idToken: string,
  storagePath: string,
  filePath: string,
  contentType: string
): Promise<{ status: number; downloadUrl: string }> {
  const encodedName = encodeURIComponent(storagePath);
  const uri = `https://firebasestorage.googleapis.com/v0/b/${STORAGE_BUCKET}/o?uploadType=media&name=${encodedName}`;
  const bytes = fs.readFileSync(filePath);
  const resp = await fetch(uri, {
    method: 'POST',
    headers: {
      'Content-Type': contentType,
      Authorization: `Firebase ${idToken}`,
    },
    body: bytes,
  });
  const text = await resp.text();
  if (resp.status !== 200) {
    throw new Error(`Storage upload failed (${resp.status}) for ${storagePath}: ${text.slice(0, 300)}`);
  }
  const parsed = JSON.parse(text) as { downloadTokens?: string };
  const token = (parsed.downloadTokens || '').split(',').map((s) => s.trim()).filter(Boolean)[0];
  const downloadUrl = token
    ? `https://firebasestorage.googleapis.com/v0/b/${STORAGE_BUCKET}/o/${encodedName}?alt=media&token=${token}`
    : `https://firebasestorage.googleapis.com/v0/b/${STORAGE_BUCKET}/o/${encodedName}?alt=media`;
  return { status: resp.status, downloadUrl };
}

async function callCnicDetector(label: string, filePath: string, mimeType: string) {
  const b64 = fs.readFileSync(filePath).toString('base64');
  const resp = await fetch(CNIC_DETECTOR_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ imageBase64: b64, mimeType }),
  });
  const text = await resp.text();
  if (!resp.ok) {
    throw new Error(`cnic-detector ${label} failed (${resp.status}): ${text.slice(0, 300)}`);
  }
  const data = JSON.parse(text) as Record<string, unknown>;
  console.log(`   [cnic-detector ${label}]`, JSON.stringify({
    predictedClass: data.predictedClass,
    confidence: data.confidence,
    detectedRotationDeg: data.detectedRotationDeg,
    ocrConfidence: data.ocrConfidence,
    extractedFields: data.extractedFields,
  }));
  return data;
}

async function callVerifyDriverDocument(
  idToken: string,
  driverId: string,
  docType: string,
  filePath: string,
  mimeType: string,
  downloadUrl?: string,
  storagePath?: string
) {
  const b64 = fs.readFileSync(filePath).toString('base64');
  const resp = await fetch(ENDPOINT, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${idToken}`,
    },
    body: JSON.stringify({
      data: {
        driverId,
        docType,
        imageBase64: b64,
        mimeType,
        downloadUrl,
        storagePath,
        force: true,
      },
    }),
  });
  const text = await resp.text();
  let json: Record<string, unknown> = {};
  try {
    json = JSON.parse(text) as Record<string, unknown>;
  } catch {
    throw new Error(`HTTP ${resp.status} non-JSON response: ${text.slice(0, 300)}`);
  }
  return { httpStatus: resp.status, body: json };
}

async function main() {
  if (!admin.apps.length) {
    admin.initializeApp({ projectId: PROJECT_ID, storageBucket: STORAGE_BUCKET });
  }
  const db = admin.firestore();
  const auth = admin.auth();
  const bucket = admin.storage().bucket();

  console.log('1. Preparing test images from /tmp/swiftride_web_cnic_test/...');
  const samples = prepareSamples();
  console.log('   Front   :', samples.front.source);
  console.log('   Back    :', samples.back.source);
  console.log('   Non-CNIC:', samples.nonCnic.source);

  let uid = '';
  const uploadedPaths: string[] = [];
  try {
    const tempPassword = `Probe_${Date.now()}_!Aa1`;
    try {
      const existing = await auth.getUserByEmail(TEST_EMAIL);
      uid = existing.uid;
      await auth.updateUser(uid, { password: tempPassword, emailVerified: true });
    } catch {
      const created = await auth.createUser({
        email: TEST_EMAIL,
        password: tempPassword,
        emailVerified: true,
        displayName: 'Web CNIC Probe Driver',
      });
      uid = created.uid;
    }

    const tokenResp = await fetch(
      `https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=${WEB_API_KEY}`,
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          email: TEST_EMAIL,
          password: tempPassword,
          returnSecureToken: true,
        }),
      }
    );
    const tokenData = (await tokenResp.json()) as { idToken?: string };
    if (!tokenData.idToken) {
      throw new Error(`Failed to exchange ID token: ${JSON.stringify(tokenData)}`);
    }
    const idToken = tokenData.idToken;
    console.log(`\n2. Authenticated temp driver uid=${uid}`);

    // Auth & Storage Upload Check (Verifies 403 fix)
    console.log('\n3. Testing Firebase Storage upload (403 fix check)...');
    const frontStoragePath = `drivers/${uid}/documents/CNIC_FRONT.jpg`;
    const backStoragePath = `drivers/${uid}/documents/CNIC_BACK.jpg`;
    const frontUpload = await uploadToFirebaseStorage(idToken, frontStoragePath, samples.front.path, samples.front.mime);
    uploadedPaths.push(frontStoragePath);
    console.log('   CNIC_FRONT upload HTTP:', frontUpload.status, 'url:', frontUpload.downloadUrl.slice(0, 80) + '...');

    const backUpload = await uploadToFirebaseStorage(idToken, backStoragePath, samples.back.path, samples.back.mime);
    uploadedPaths.push(backStoragePath);
    console.log('   CNIC_BACK  upload HTTP:', backUpload.status, 'url:', backUpload.downloadUrl.slice(0, 80) + '...');

    // Direct cnic-detector Cloud Run Check
    console.log('\n4. Testing direct cnic-detector Cloud Run inference...');
    await callCnicDetector('front', samples.front.path, samples.front.mime);
    await callCnicDetector('back', samples.back.path, samples.back.mime);
    await callCnicDetector('non_cnic', samples.nonCnic.path, samples.nonCnic.mime);

    // Case 1: CNIC Front
    console.log('\n5. Testing Case 1: CNIC Front -> live verifyDriverDocument...');
    const frontRes = await callVerifyDriverDocument(
      idToken,
      uid,
      'cnic_front',
      samples.front.path,
      samples.front.mime,
      frontUpload.downloadUrl,
      frontStoragePath
    );
    const frontPayload = (frontRes.body.result || frontRes.body) as Record<string, unknown>;
    const frontResult = (frontPayload.result || {}) as Record<string, unknown>;
    console.log('   HTTP:', frontRes.httpStatus, 'status:', frontResult.status, 'mode:', frontResult.verificationMode);
    console.log('   Extracted:', JSON.stringify(frontResult.extractedFields));

    const frontDocSnap = await db.collection('drivers').doc(uid).collection('documents').doc('CNIC_FRONT').get();
    console.log('   Firestore CNIC_FRONT exists:', frontDocSnap.exists, 'status:', frontDocSnap.data()?.status);

    // Case 2: CNIC Back
    console.log('\n6. Testing Case 2: CNIC Back -> live verifyDriverDocument...');
    const backRes = await callVerifyDriverDocument(
      idToken,
      uid,
      'cnic_back',
      samples.back.path,
      samples.back.mime,
      backUpload.downloadUrl,
      backStoragePath
    );
    const backPayload = (backRes.body.result || backRes.body) as Record<string, unknown>;
    const backResult = (backPayload.result || {}) as Record<string, unknown>;
    console.log('   HTTP:', backRes.httpStatus, 'status:', backResult.status, 'mode:', backResult.verificationMode);

    const backDocSnap = await db.collection('drivers').doc(uid).collection('documents').doc('CNIC_BACK').get();
    console.log('   Firestore CNIC_BACK exists:', backDocSnap.exists, 'status:', backDocSnap.data()?.status);

    // Case 3: Non-CNIC Control
    console.log('\n7. Testing Case 3: Non-CNIC Control -> live verifyDriverDocument...');
    const nonRes = await callVerifyDriverDocument(
      idToken,
      uid,
      'cnic_front',
      samples.nonCnic.path,
      samples.nonCnic.mime
    );
    const nonPayload = (nonRes.body.result || nonRes.body) as Record<string, unknown>;
    const nonResult = (nonPayload.result || {}) as Record<string, unknown>;
    console.log('   HTTP:', nonRes.httpStatus, 'status:', nonResult.status, 'isPakistaniCnic:', nonResult.isPakistaniCnic);

    if (frontRes.httpStatus !== 200 || backRes.httpStatus !== 200 || nonRes.httpStatus !== 200) {
      throw new Error('Expected HTTP 200 from all 3 verifyDriverDocument calls');
    }
    if (!frontDocSnap.exists || !backDocSnap.exists) {
      throw new Error('Expected CNIC_FRONT and CNIC_BACK documents in Firestore');
    }
    if (nonResult.status !== 'REJECTED') {
      throw new Error(`Expected Non-CNIC control to be REJECTED, got ${String(nonResult.status)}`);
    }

    console.log('\nPASS: Full live E2E probe (Storage 200 + cnic-detector + verifyDriverDocument + Firestore) succeeded.');
  } finally {
    console.log('\n8. Cleaning up temporary Storage objects, Firestore docs, Auth user, and /tmp/swiftride_web_cnic_test/...');
    for (const p of uploadedPaths) {
      await bucket.file(p).delete({ ignoreNotFound: true }).catch(() => {});
    }
    if (uid) {
      const docsSnap = await db.collection('drivers').doc(uid).collection('documents').get();
      for (const d of docsSnap.docs) {
        await d.ref.delete();
      }
      await db.collection('drivers').doc(uid).delete().catch(() => {});
      await auth.deleteUser(uid).catch(() => {});
    }
    fs.rmSync(SAMPLE_DIR, { recursive: true, force: true });
    console.log('   Cleanup complete.');
  }
}

main().catch((err) => {
  console.error('LIVE E2E FAILED:', err);
  process.exit(1);
});
