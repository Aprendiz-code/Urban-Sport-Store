import { beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  rpc: vi.fn(),
  attemptQuery: vi.fn(),
  fetchWithRetry: vi.fn(),
  retryRpc: vi.fn(),
}));

vi.mock('../../lib/api-helpers/supabase.js', () => ({
  supabaseAdmin: {
    from: vi.fn(() => ({
      select: mocks.attemptQuery,
    })),
    rpc: mocks.rpc,
  },
}));

vi.mock('../../lib/api-helpers/runtime-config.js', () => ({
  getWompiRuntimeConfig: vi.fn(() => ({
    mode: 'sandbox',
    eventEnvironment: 'test',
    apiBaseUrl: 'https://sandbox.wompi.co/v1',
    publicKey: 'pub_test_unit',
    privateKey: 'prv_test_unit',
  })),
}));

vi.mock('../../lib/api-helpers/wompi-retries.js', () => ({
  fetchWompiReadWithRetry: mocks.fetchWithRetry,
  retryIdempotentRpc: mocks.retryRpc,
}));

import {
  reconcilePendingWompiAttempt,
  validateOfficialWompiTransaction,
} from '../../lib/api-helpers/wompi-reconciliation.js';

const attemptId = '11111111-1111-4111-8111-111111111111';
const orderId = '22222222-2222-4222-8222-222222222222';
const providerSessionId = 'link_test_1';
const transactionId = 'tx_test_1';

function mockAttempt(overrides: Record<string, unknown> = {}) {
  const chain = {
    in: vi.fn(() => chain),
    eq: vi.fn(() => chain),
    limit: vi.fn().mockResolvedValue({
      data: [{
        id: attemptId,
        order_id: orderId,
        provider_session_id: providerSessionId,
        transaction_id: transactionId,
        status: 'pending',
        session_state: 'ready',
        provider_session_expires_at: '2099-01-01T00:00:00.000Z',
        expected_amount: 120000,
        currency: 'COP',
        ...overrides,
      }],
      error: null,
    }),
  };
  mocks.attemptQuery.mockReturnValue(chain);
}

describe('Wompi reconciliation safety', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('validates approved official transactions against amount, currency and payment link', () => {
    expect(validateOfficialWompiTransaction({
      id: transactionId,
      status: 'APPROVED',
      amount_in_cents: 12_000_000,
      currency: 'COP',
      payment_link_id: providerSessionId,
    }, transactionId, providerSessionId, 120000, 'COP')).toEqual({
      status: 'approved',
      amountInCents: 12_000_000,
    });
  });

  it('rejects official mismatches before reconciliation', () => {
    expect(validateOfficialWompiTransaction({
      id: transactionId,
      status: 'APPROVED',
      amount_in_cents: 1,
      currency: 'COP',
      payment_link_id: providerSessionId,
    }, transactionId, providerSessionId, 120000, 'COP')).toBeNull();

    expect(validateOfficialWompiTransaction({
      id: transactionId,
      status: 'APPROVED',
      amount_in_cents: 12_000_000,
      currency: 'USD',
      payment_link_id: providerSessionId,
    }, transactionId, providerSessionId, 120000, 'COP')).toBeNull();
  });

  it('expires an official EXPIRED transaction idempotently', async () => {
    mockAttempt();
    mocks.fetchWithRetry.mockResolvedValue(new Response(JSON.stringify({ data: {
      id: transactionId,
      status: 'EXPIRED',
      amount_in_cents: 12_000_000,
      currency: 'COP',
      payment_link_id: providerSessionId,
    } }), { status: 200 }));
    mocks.retryRpc.mockResolvedValue({ data: { status: 'applied' }, error: null });

    const result = await reconcilePendingWompiAttempt({ transactionId, providerSessionId });

    expect(result.status).toBe('expired');
    expect(result.paymentAttemptId).toBe(attemptId);
    expect(mocks.rpc).not.toHaveBeenCalled();
  });

  it('expires a local session once an official transaction lookup returns not found', async () => {
    mockAttempt({ transaction_id: 'tx_expired_1', provider_session_expires_at: '2020-01-01T00:00:00.000Z' });
    mocks.fetchWithRetry.mockResolvedValue(new Response(JSON.stringify({ data: null }), { status: 404 }));
    mocks.retryRpc.mockResolvedValue({ data: { status: 'applied' }, error: null });

    const result = await reconcilePendingWompiAttempt({ providerSessionId });

    expect(result.status).toBe('expired');
    expect(result.reason).toBe('session_expired');
  });

  it('does not expire a known transaction after a 5xx provider lookup', async () => {
    mockAttempt({ transaction_id: 'tx_known_1', provider_session_expires_at: '2020-01-01T00:00:00.000Z' });
    mocks.fetchWithRetry.mockResolvedValue(new Response('unavailable', { status: 503 }));

    const result = await reconcilePendingWompiAttempt({ providerSessionId });

    expect(result.status).toBe('stale');
    expect(result.reason).toBe('no_reconciliation_available');
  });

  it('does not report an expiry as successful when the RPC returns stale', async () => {
    mockAttempt({ transaction_id: null, provider_session_expires_at: '2020-01-01T00:00:00.000Z' });
    mocks.fetchWithRetry.mockResolvedValue(new Response(JSON.stringify({ data: null }), { status: 404 }));
    mocks.retryRpc.mockResolvedValue({ data: { status: 'stale', reason: 'order_not_pending' }, error: null });

    const result = await reconcilePendingWompiAttempt({ providerSessionId });

    expect(result.status).toBe('stale');
  });

  it('does not reconcile an unknown official transaction', async () => {
    mockAttempt();
    mocks.fetchWithRetry.mockResolvedValue(new Response(JSON.stringify({ data: null }), { status: 404 }));

    const result = await reconcilePendingWompiAttempt({ transactionId: 'unknown-tx' });

    expect(result.status).toBe('stale');
    expect(result.reason).toBe('no_reconciliation_available');
  });
});
