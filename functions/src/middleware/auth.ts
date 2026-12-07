import { CallableRequest, HttpsError } from 'firebase-functions/v2/https';
import { db } from '../config/firebase';
import { APP_CONSTANTS } from '../config/constants';

export interface AuthenticatedUser {
  uid: string;
  role: 'passenger' | 'rider' | 'driver' | 'both' | 'admin';
  phone?: string;
  email?: string;
}

export function assertHasToken(request: CallableRequest): { uid: string } {
  if (!request.auth || !request.auth.uid) {
    throw new HttpsError('unauthenticated', 'User must be authenticated to perform this operation.');
  }
  if (request.auth.token?.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('permission-denied', 'Anonymous sessions are not permitted.');
  }
  return { uid: request.auth.uid };
}

export async function assertAuthenticated(request: CallableRequest): Promise<AuthenticatedUser> {
  if (!request.auth || !request.auth.uid) {
    throw new HttpsError('unauthenticated', 'User must be authenticated to perform this operation.');
  }
  if (request.auth.token?.firebase?.sign_in_provider === 'anonymous') {
    throw new HttpsError('permission-denied', 'Anonymous sessions are not permitted.');
  }

  const uid = request.auth.uid;
  const userDoc = await db.collection(APP_CONSTANTS.COLLECTIONS.USERS).doc(uid).get();

  if (!userDoc.exists) {
    // Return minimal user if document creation is currently pending
    return { uid, role: 'passenger' };
  }

  const data = userDoc.data() || {};
  return {
    uid,
    role: data.role || 'passenger',
    phone: data.phone,
    email: data.email,
  };
}

export async function assertRole(
  request: CallableRequest,
  allowedRoles: Array<'passenger' | 'rider' | 'driver' | 'both' | 'admin'>
): Promise<AuthenticatedUser> {
  const user = await assertAuthenticated(request);
  const effectivePermitted =
    allowedRoles.includes(user.role) ||
    (user.role === 'both' &&
      (allowedRoles.includes('passenger') ||
        allowedRoles.includes('rider') ||
        allowedRoles.includes('driver')));
  if (!effectivePermitted) {
    throw new HttpsError(
      'permission-denied',
      `Operation restricted. User role '${user.role}' is not permitted.`
    );
  }
  return user;
}
