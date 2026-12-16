import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../../config/firebase';
import { logger } from '../../config/ai';

export type VerificationAuditDecision =
  | 'VERIFIED'
  | 'REJECTED'
  | 'MANUAL_VERIFIED'
  | 'MANUAL_REJECTED';

export interface VerificationAuditEntry {
  driverId: string;
  docType: string;
  decision: VerificationAuditDecision;
  verificationMode: string;
  confidence?: number | null;
  extractedFields?: Record<string, unknown> | null;
  rejectionReason?: string | null;
  summary?: string | null;
  actorUid?: string | null;
  source?: string;
  storagePath?: string | null;
  downloadUrl?: string | null;
}

function cleanUndefined(value: unknown): unknown {
  if (value === undefined) return undefined;
  if (value === null || typeof value !== 'object') return value;
  if (Array.isArray(value)) {
    return value.map(cleanUndefined).filter((v) => v !== undefined);
  }
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(value as Record<string, unknown>)) {
    if (v !== undefined) {
      out[k] = cleanUndefined(v);
    }
  }
  return out;
}

/**
 * Appends an immutable audit record to `verification_audit_logs` for every AI
 * or manual driver verification event. Never throws so primary verification
 * flows remain resilient.
 */
export async function recordVerificationAuditLog(
  entry: VerificationAuditEntry
): Promise<string | null> {
  try {
    const payload = cleanUndefined({
      driverId: entry.driverId,
      docType: entry.docType,
      decision: entry.decision,
      verificationMode: entry.verificationMode,
      confidence: entry.confidence ?? null,
      extractedFields: entry.extractedFields ?? null,
      rejectionReason: entry.rejectionReason ?? null,
      summary: entry.summary ?? null,
      actorUid: entry.actorUid ?? 'system_ai',
      source: entry.source ?? 'verifyDriverDocument',
      storagePath: entry.storagePath ?? null,
      downloadUrl: entry.downloadUrl ?? null,
      createdAt: FieldValue.serverTimestamp(),
    }) as Record<string, unknown>;

    const ref = await db.collection('verification_audit_logs').add(payload);
    return ref.id;
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : String(err);
    logger.error(
      { err: message, driverId: entry.driverId, docType: entry.docType },
      'Failed to write verification_audit_logs entry'
    );
    return null;
  }
}
