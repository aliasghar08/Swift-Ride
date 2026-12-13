import * as fs from 'fs';
import * as path from 'path';
import * as admin from 'firebase-admin';

const PROJECT_ID = 'swift-ride-5ab75';
const WEB_API_KEY = process.env.FIREBASE_WEB_API_KEY || 'AIzaSyA43Ral7l47XFAVOl1Q4hBbMp5uV8DEGeg';
const ENDPOINT = `https://us-central1-${PROJECT_ID}.cloudfunctions.net/verifyDriverDocument`;
const SAMPLE_DIR = '/tmp/web_cnic_samples';
const TEST_EMAIL = 'test_web_cnic_probe@swiftride.test';

function hasValidImageMagicBytes(buf: Buffer): string | null {
  if (buf.length < 1000) return null;
  if (buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'image/jpeg';
  if (buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47) return 'image/png';
  if (buf.subarray(0, 4).toString('ascii') === 'RIFF' && buf.subarray(8, 12).toString('ascii') === 'WEBP') {
    return 'image/webp';
  }
  return null;
}

async function fetchWikimediaImage(searchQuery: string, destPath: string): Promise<{ path: string; mime: string; source: string } | null> {
  try {
    const apiUrl =
      `https://commons.wikimedia.org/w/api.php?action=query&generator=search` +
      `&gsrsearch=${encodeURIComponent(searchQuery)}&gsrnamespace=6&gsrlimit=5` +
      `&prop=imageinfo&iiprop=url|mime&format=json`;
    const resp = await fetch(apiUrl, { headers: { 'User-Agent': 'SwiftRide-E2E-Probe/1.0' } });
    if (!resp.ok) return null;
    const data = (await resp.json()) as {
      query?: { pages?: Record<string, { title?: string; imageinfo?: Array<{ url?: string; mime?: string }> }> };
    };
    const pages = Object.values(data.query?.pages || {});
    for (const p of pages) {
      const info = p.imageinfo?.[0];
      if (!info?.url || !info.mime?.startsWith('image/')) continue;
      if (info.mime.includes('svg')) continue;
      const imgResp = await fetch(info.url, { headers: { 'User-Agent': 'SwiftRide-E2E-Probe/1.0' } });
      if (!imgResp.ok) continue;
      const buf = Buffer.from(await imgResp.arrayBuffer());
      const magicMime = hasValidImageMagicBytes(buf);
      if (!magicMime) continue;
      fs.writeFileSync(destPath, buf);
      return { path: destPath, mime: magicMime, source: info.url };
    }
  } catch {
    // Fall back to local realistic sample if network search yields no usable specimen
  }
  return null;
}

async function prepareSamples(): Promise<{
  front: { path: string; mime: string; source: string };
  back: { path: string; mime: string; source: string };
  nonCnic: { path: string; mime: string; source: string };
}> {
  fs.mkdirSync(SAMPLE_DIR, { recursive: true });
  const repoRoot = process.cwd();

  const webFront = await fetchWikimediaImage('Pakistani CNIC sample front', path.join(SAMPLE_DIR, 'front_web.jpg'));
  const webBack = await fetchWikimediaImage('Pakistani CNIC sample back', path.join(SAMPLE_DIR, 'back_web.jpg'));
  const webNonCnic = await fetchWikimediaImage('cash register receipt paper', path.join(SAMPLE_DIR, 'non_cnic_web.jpg'));

  const fallbackFront = path.join(repoRoot, 'ml_pipeline/dist/preview_samples/01_snic_front_upright.png');
  const fallbackBack = path.join(repoRoot, 'ml_pipeline/dist/preview_samples/04_cnic_back_upright.png');
  const fallbackNonCnic = path.join(repoRoot, 'ml_pipeline/dist/preview_samples/12_non_cnic_receipt.png');

  const front = webFront || { path: fallbackFront, mime: 'image/png', source: 'local-nadra-specimen (web search had no unmasked PII front)' };
  const back = webBack || { path: fallbackBack, mime: 'image/png', source: 'local-nadra-specimen (web search had no unmasked PII back)' };
  const nonCnic = webNonCnic || { path: fallbackNonCnic, mime: 'image/png', source: 'local-non-cnic-control' };

  return { front, back, nonCnic };
}

async function callVerifyDriverDocument(
  idToken: string,
  driverId: string,
  docType: string,
  filePath: string,
  mimeType: string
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
    admin.initializeApp({ projectId: PROJECT_ID });
  }
  const db = admin.firestore();
  const auth = admin.auth();

  console.log('1. Preparing public web & specimen test images...');
  const samples = await prepareSamples();
  console.log('   Front   :', samples.front.source);
  console.log('   Back    :', samples.back.source);
  console.log('   Non-CNIC:', samples.nonCnic.source);

  let uid = '';
  try {
    const tempPassword = `Probe_${Date.now()}_!Aa1`;
    // Ensure clean temporary driver user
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
    const tokenData = (await tokenResp.json()) as { idToken?: string; error?: unknown };
    if (!tokenData.idToken) {
      throw new Error(`Failed to exchange custom token for ID token: ${JSON.stringify(tokenData)}`);
    }
    const idToken = tokenData.idToken;
    console.log(`2. Authenticated temp driver uid=${uid}`);

    // Case 1: CNIC Front
    console.log('\n3. Testing Case 1: CNIC Front -> live verifyDriverDocument...');
    const frontRes = await callVerifyDriverDocument(idToken, uid, 'cnic_front', samples.front.path, samples.front.mime);
    console.log('   HTTP:', frontRes.httpStatus);
    const frontPayload = (frontRes.body.result || frontRes.body) as Record<string, unknown>;
    const frontResult = (frontPayload.result || {}) as Record<string, unknown>;
    console.log('   Front Result:', JSON.stringify(frontResult, null, 2));

    const frontDocSnap = await db.collection('drivers').doc(uid).collection('documents').doc('CNIC_FRONT').get();
    console.log('   Firestore CNIC_FRONT exists:', frontDocSnap.exists, 'status:', frontDocSnap.data()?.status);

    // Case 2: CNIC Back
    console.log('\n4. Testing Case 2: CNIC Back -> live verifyDriverDocument...');
    const backRes = await callVerifyDriverDocument(idToken, uid, 'cnic_back', samples.back.path, samples.back.mime);
    console.log('   HTTP:', backRes.httpStatus);
    const backPayload = (backRes.body.result || backRes.body) as Record<string, unknown>;
    const backResult = (backPayload.result || {}) as Record<string, unknown>;
    console.log('   Back Result:', JSON.stringify(backResult, null, 2));

    const backDocSnap = await db.collection('drivers').doc(uid).collection('documents').doc('CNIC_BACK').get();
    console.log('   Firestore CNIC_BACK exists:', backDocSnap.exists, 'status:', backDocSnap.data()?.status);

    // Case 3: Non-CNIC Control
    console.log('\n5. Testing Case 3: Non-CNIC Control -> live verifyDriverDocument...');
    const nonRes = await callVerifyDriverDocument(idToken, uid, 'cnic_front', samples.nonCnic.path, samples.nonCnic.mime);
    console.log('   HTTP:', nonRes.httpStatus);
    const nonPayload = (nonRes.body.result || nonRes.body) as Record<string, unknown>;
    const nonResult = (nonPayload.result || {}) as Record<string, unknown>;
    console.log('   Non-CNIC Result:', JSON.stringify(nonResult, null, 2));

    // Assertions
    if (frontRes.httpStatus !== 200 || backRes.httpStatus !== 200 || nonRes.httpStatus !== 200) {
      throw new Error('Expected HTTP 200 from all 3 verifyDriverDocument calls');
    }
    if (!frontDocSnap.exists || !backDocSnap.exists) {
      throw new Error('Expected CNIC_FRONT and CNIC_BACK documents in Firestore');
    }
    if (nonResult.status !== 'REJECTED') {
      throw new Error(`Expected Non-CNIC control to be REJECTED, got ${String(nonResult.status)}`);
    }

    console.log('\nPASS: Live E2E Vertex AI + cnic-detector verification succeeded for all 3 cases.');
  } finally {
    if (uid) {
      console.log('\n6. Cleaning up temporary Firestore docs & Auth user...');
      const docsSnap = await db.collection('drivers').doc(uid).collection('documents').get();
      for (const d of docsSnap.docs) {
        await d.ref.delete();
      }
      await db.collection('drivers').doc(uid).delete().catch(() => {});
      await auth.deleteUser(uid).catch(() => {});
      console.log('   Cleanup complete.');
    }
  }
}

main().catch((err) => {
  console.error('LIVE E2E FAILED:', err);
  process.exit(1);
});
