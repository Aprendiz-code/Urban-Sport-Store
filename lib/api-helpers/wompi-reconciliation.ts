import { createHash } from 'node:crypto';
import { fetchWompiReadWithRetry, retryIdempotentRpc } from './wompi-retries.ts';
import { getWompiRuntimeConfig, type WompiRuntimeConfig } from './runtime-config.ts';
import { supabaseAdmin } from './supabase.ts';

export type WompiReconciliationStatus = 'applied' | 'duplicate' | 'stale' | 'review_required' | 'expired';

export type WompiReconciliationResult = {
  status: WompiReconciliationStatus;
  paymentAttemptId: string | null;
  orderId: string | null;
  providerSessionId: string | null;
  transactionId: string | null;
  reason: string | null;
};

function isUuid(value: unknown): value is string {
  return typeof value === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

function isSafeProviderId(value: unknown): value is string {
  return typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

export function validateOfficialWompiTransaction(
  transaction: unknown,
  transactionId: string,
  providerSessionId: string,
  expectedAmount: number,
  expectedCurrency: string,
): { status: 'approved' | 'pending' | 'rejected' | 'error' | 'voided' | 'expired'; amountInCents: number } | null {
  if (!transaction || typeof transaction !== 'object') return null;
  const data = transaction as Record<string, unknown>;
  if (data.id !== transactionId) return null;
  if (data.payment_link_id !== providerSessionId) return null;
  if (!Number.isSafeInteger(data.amount_in_cents) || Number(data.amount_in_cents) <= 0) return null;
  if (Number(data.amount_in_cents) !== Math.round(expectedAmount * 100)) return null;
  if (data.currency !== expectedCurrency) return null;

  const statuses = ['APPROVED', 'PENDING', 'DECLINED', 'ERROR', 'VOIDED', 'EXPIRED'] as const;
  if (typeof data.status !== 'string' || !statuses.includes(data.status as typeof statuses[number])) return null;

  const mapped = data.status === 'DECLINED'
    ? 'rejected'
    : data.status === 'APPROVED'
      ? 'approved'
      : data.status === 'PENDING'
        ? 'pending'
        : data.status === 'EXPIRED'
          ? 'expired'
          : data.status.toLowerCase() as 'error' | 'voided';

  return { status: mapped, amountInCents: Number(data.amount_in_cents) };
}

async function fetchOfficialTransaction(config: WompiRuntimeConfig, transactionId: string): Promise<
  | { kind: 'found'; data: Record<string, unknown> }
  | { kind: 'not_found' }
  | { kind: 'unavailable' }
> {
  try {
    const response = await fetchWompiReadWithRetry(
      `${config.apiBaseUrl}/transactions/${encodeURIComponent(transactionId)}`,
      {
        method: 'GET',
        headers: { Authorization: `Bearer ${config.privateKey}`, Accept: 'application/json' },
        redirect: 'error',
      },
      5000,
    );
    if (response.status === 404) return { kind: 'not_found' };
    if (!response.ok) return { kind: 'unavailable' };
    const payload = await response.json() as { data?: unknown };
    return payload.data && typeof payload.data === 'object'
      ? { kind: 'found', data: payload.data as Record<string, unknown> }
      : { kind: 'unavailable' };
  } catch {
    return { kind: 'unavailable' };
  }
}

export async function reconcilePendingWompiAttempt(input: {
  attemptId?: string;
  orderId?: string;
  providerSessionId?: string;
  transactionId?: string;
}): Promise<WompiReconciliationResult> {
  if (!supabaseAdmin) {
    return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'payment_database_unavailable' };
  }

  let config: WompiRuntimeConfig;
  try {
    config = getWompiRuntimeConfig();
  } catch {
    return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'wompi_configuration_invalid' };
  }

  let attemptQuery = supabaseAdmin
    .from('payment_attempts')
    .select('id,order_id,provider_session_id,transaction_id,status,session_state,provider_session_expires_at,expected_amount,currency')
    .in('status', ['created', 'pending'])
    .in('session_state', ['ready', 'outcome_unknown']);

  if (input.attemptId) {
    if (!isUuid(input.attemptId)) return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'invalid_attempt_id' };
    attemptQuery = attemptQuery.eq('id', input.attemptId);
  }
  if (input.orderId) {
    if (!isUuid(input.orderId)) return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'invalid_order_id' };
    attemptQuery = attemptQuery.eq('order_id', input.orderId);
  }
  if (input.providerSessionId) {
    if (!isSafeProviderId(input.providerSessionId)) return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'invalid_provider_session_id' };
    attemptQuery = attemptQuery.eq('provider_session_id', input.providerSessionId);
  }

  const { data: attempts, error } = await attemptQuery.limit(25);
  if (error) {
    return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'attempt_lookup_failed' };
  }
  if (!Array.isArray(attempts) || attempts.length === 0) {
    return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'attempt_not_found' };
  }

  for (const attempt of attempts) {
    const attemptId = typeof attempt.id === 'string' ? attempt.id : null;
    const orderId = typeof attempt.order_id === 'string' ? attempt.order_id : null;
    const providerSessionId = typeof attempt.provider_session_id === 'string' ? attempt.provider_session_id : null;
    if (!attemptId || !orderId || !providerSessionId) continue;

    let transactionId = typeof attempt.transaction_id === 'string' && isSafeProviderId(attempt.transaction_id)
      ? attempt.transaction_id
      : typeof input.transactionId === 'string' && isSafeProviderId(input.transactionId)
        ? input.transactionId
        : null;

    let official: Record<string, unknown> | null = null;
    let officialLookupKind: 'found' | 'not_found' | 'unavailable' | 'not_attempted' = 'not_attempted';
    if (transactionId) {
      const lookup = await fetchOfficialTransaction(config, transactionId);
      officialLookupKind = lookup.kind;
      if (lookup.kind === 'found') official = lookup.data;
    } else {
      officialLookupKind = 'unavailable';
    }

    if (!official || !transactionId) {
      const localExpiry = typeof attempt.provider_session_expires_at === 'string'
        && Date.parse(attempt.provider_session_expires_at) <= Date.now();
      const shouldExpireLocally = (!transactionId && localExpiry)
        || (officialLookupKind === 'not_found' && localExpiry);

      if (shouldExpireLocally) {
        const expiration = await retryIdempotentRpc(() => supabaseAdmin.rpc('expire_wompi_payment_session', {
          p_attempt_id: attemptId,
          p_provider_session_id: providerSessionId,
          p_order_id: orderId,
          p_reason: 'session_expired',
        }));
        if (!expiration.error
          && typeof expiration.data === 'object'
          && expiration.data
          && 'status' in expiration.data
          && ['applied', 'duplicate'].includes(String((expiration.data as { status: unknown }).status))) {
          return { status: 'expired', paymentAttemptId: attemptId, orderId, providerSessionId, transactionId, reason: 'session_expired' };
        }
      }
      continue;
    }

    const expectedAmount = Number(attempt.expected_amount);
    const expectedCurrency = typeof attempt.currency === 'string' ? attempt.currency : 'COP';
    const validated = validateOfficialWompiTransaction(official, transactionId, providerSessionId, expectedAmount, expectedCurrency);
    if (!validated) {
      return { status: 'stale', paymentAttemptId: attemptId, orderId, providerSessionId, transactionId, reason: 'official_transaction_mismatch' };
    }

    const fingerprint = createHash('sha256')
      .update(`reconcile:${providerSessionId}:${transactionId}:${validated.status}:${validated.amountInCents}:COP`)
      .digest('hex');

    if (validated.status === 'expired') {
      const expiration = await retryIdempotentRpc(() => supabaseAdmin.rpc('expire_wompi_payment_session', {
        p_attempt_id: attemptId,
        p_provider_session_id: providerSessionId,
        p_order_id: orderId,
        p_reason: 'transaction_expired',
      }));
      if (!expiration.error
        && typeof expiration.data === 'object'
        && expiration.data
        && 'status' in expiration.data
        && ['applied', 'duplicate'].includes(String((expiration.data as { status: unknown }).status))) {
        return { status: 'expired', paymentAttemptId: attemptId, orderId, providerSessionId, transactionId, reason: 'transaction_expired' };
      }
      continue;
    }

    const reconciliation = await retryIdempotentRpc(() => supabaseAdmin.rpc(
      'process_verified_wompi_event_by_provider_session',
      {
        p_event_fingerprint: fingerprint,
        p_provider_event_id: null,
        p_provider_session_id: providerSessionId,
        p_transaction_id: transactionId,
        p_event_type: 'transaction.updated',
        p_provider_status: validated.status,
        p_amount: validated.amountInCents / 100,
        p_currency: 'COP',
        p_received_at: new Date().toISOString(),
        p_provider_transaction_reference: typeof official.reference === 'string' ? official.reference : null,
        p_expected_user_id: null,
        p_expected_order_id: orderId,
      },
    ));

    if (reconciliation.error) continue;
    const status = typeof reconciliation.data === 'object' && reconciliation.data && 'status' in reconciliation.data
      ? String((reconciliation.data as { status: unknown }).status)
      : null;
    if (status && ['applied', 'duplicate', 'stale', 'review_required'].includes(status)) {
      return { status: status as WompiReconciliationStatus, paymentAttemptId: attemptId, orderId, providerSessionId, transactionId, reason: null };
    }
  }

  return { status: 'stale', paymentAttemptId: null, orderId: null, providerSessionId: null, transactionId: null, reason: 'no_reconciliation_available' };
}
