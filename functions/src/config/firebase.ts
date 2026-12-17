import * as admin from 'firebase-admin';
import Stripe from 'stripe';

const DEFAULT_RTDB_URL = 'https://swift-ride-5ab75-default-rtdb.asia-southeast1.firebasedatabase.app';

function resolveDatabaseUrl(): string {
  if (process.env.FIREBASE_DATABASE_URL) {
    return process.env.FIREBASE_DATABASE_URL;
  }
  if (process.env.FIREBASE_CONFIG) {
    try {
      const parsed = JSON.parse(process.env.FIREBASE_CONFIG) as { databaseURL?: string };
      if (parsed.databaseURL) return parsed.databaseURL;
    } catch {
      // Ignore malformed FIREBASE_CONFIG and fall back to project RTDB URL.
    }
  }
  return DEFAULT_RTDB_URL;
}

const resolvedDatabaseUrl = resolveDatabaseUrl();
if (!process.env.FIREBASE_DATABASE_URL) {
  process.env.FIREBASE_DATABASE_URL = resolvedDatabaseUrl;
}

if (!admin.apps.length) {
  admin.initializeApp({
    credential: admin.credential.applicationDefault(),
    projectId: process.env.GCLOUD_PROJECT || 'swift-ride-5ab75',
    databaseURL: resolvedDatabaseUrl,
  });
}

export const db = admin.firestore();
export const rtdb = admin.database();
export const auth = admin.auth();
export const storage = admin.storage();
export const messaging = admin.messaging();

const stripeSecretKey = process.env.STRIPE_SECRET_KEY || 'sk_test_placeholder_swiftride_development';
export const stripe = new Stripe(stripeSecretKey, {
  apiVersion: '2024-06-20' as Stripe.LatestApiVersion,
});
