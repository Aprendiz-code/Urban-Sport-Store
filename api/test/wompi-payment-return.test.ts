import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const userClientMocks = vi.hoisted(() => ({ createClient: vi.fn() }));

vi.mock('../../lib/api-helpers/supabase.ts', () => ({
  supabaseAdmin: {
    auth: { getUser: vi.fn() },
    from: vi.fn(),
    rpc: vi.fn(),
  },
}));

vi.mock('../../lib/api-helpers/admin.js', () => ({
  requireActiveProfile: vi.fn().mockResolvedValue(undefined),
}));

vi.mock('@supabase/supabase-js', () => ({
  createClient: userClientMocks.createClient,
}));

import { supabaseAdmin } from '../../lib/api-helpers/supabase.ts';
import handler from '../orders/[id].js';

const orderId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const userId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const transactionId = 'wompi-transaction-123';
const paymentLinkId = 'wompi-link-123';
const fetchMock = vi.fn();
let currentOrderStatus = 'paid';
let userOrderQuery: ReturnType<typeof makeOrderQuery>;

function makeResponse() {
  return {
    statusCode: 200,
    headers: {} as Record<string, string>,
    body: '',
    setHeader(name: string, value: string) { this.headers[name] = value; },
    end(body: string) { this.body = body; },
  };
}

function makeOrderQuery() {
  const query: any = {
    select: vi.fn(() => query),
    eq: vi.fn(() => query),
    maybeSingle: vi.fn().mockResolvedValue({
      data: {
        id: orderId,
        status: currentOrderStatus,
        payment_status: currentOrderStatus === 'paid' ? 'paid' : 'pending',
      },
      error: null,
    }),
  };
  return query;
}

function providerResponse(overrides: Record<string, unknown> = {}) {
  return new Response(JSON.stringify({ data: {
    id: transactionId,
    payment_link_id: paymentLinkId,
    amount_in_cents: 12_000_000,
    currency: 'COP',
    status: 'APPROVED',
    reference: 'wompi-reference',
    ...overrides,
  } }), { status: 200, headers: { 'Content-Type': 'application/json' } });
}

function request(body: unknown = { transactionId }) {
  return {
    method: 'POST',
    headers: { authorization: 'Bearer buyer-session-token' },
    query: { id: orderId, action: 'payment-status' },
    body,
  };
}

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

describe('POST /api/orders/:id/payment-status', () => {
  beforeEach(() => {
    vi.resetAllMocks();
    currentOrderStatus = 'paid';
    vi.stubEnv('VERCEL_ENV', 'preview');
    vi.stubEnv('SUPABASE_URL', 'https://sandbox-project.supabase.co');
    vi.stubEnv('SUPABASE_ANON_KEY', 'anon-unit-test');
    vi.stubEnv('WOMPI_ENVIRONMENT', 'sandbox');
    vi.stubEnv('WOMPI_API_BASE_URL', 'https://sandbox.wompi.co/v1');
    vi.stubEnv('WOMPI_PUBLIC_KEY', 'pub_test_unit_test');
    vi.stubEnv('WOMPI_PRIVATE_KEY', 'prv_test_unit_test');
    vi.stubEnv('WOMPI_PAYMENT_SESSIONS_ENABLED', 'true');
    (supabaseAdmin!.auth.getUser as ReturnType<typeof vi.fn>).mockResolvedValue({
      data: { user: { id: userId } },
      error: null,
    });
    (supabaseAdmin as any).from = vi.fn(() => makeOrderQuery());
    const profileQuery: any = {
      select: vi.fn(() => profileQuery),
      eq: vi.fn(() => profileQuery),
      maybeSingle: vi.fn().mockResolvedValue({
        data: { id: userId, is_active: true },
        error: null,
      }),
    };
    userOrderQuery = makeOrderQuery();
    const userClient = {
      auth: { getUser: vi.fn().mockResolvedValue({ data: { user: { id: userId } }, error: null }) },
      from: vi.fn((table: string) => table === 'profiles' ? profileQuery : userOrderQuery),
    };
    userClientMocks.createClient.mockReturnValue(userClient);
    (supabaseAdmin!.rpc as ReturnType<typeof vi.fn>).mockImplementation(async (name: string) => {
      if (name === 'lookup_payment_link_session') {
        return { data: {
          status: 'matched',
          expected_amount: '120000',
          currency: 'COP',
          transaction_id: null,
        }, error: null };
      }
      if (name === 'process_verified_wompi_event_by_provider_session') {
        return { data: { status: 'applied' }, error: null };
      }
      throw new Error('Unexpected RPC');
    });
    fetchMock.mockReset();
    fetchMock.mockResolvedValue(providerResponse());
    vi.stubGlobal('fetch', fetchMock);
  });

  it('does not contact auth, Wompi, or the database while the payment switch is absent', async () => {
    vi.stubEnv('WOMPI_PAYMENT_SESSIONS_ENABLED', undefined);
    const res = makeResponse();

    await handler(request(), res);

    expect(res.statusCode).toBe(503);
    expect(supabaseAdmin!.auth.getUser).not.toHaveBeenCalled();
    expect(fetchMock).not.toHaveBeenCalled();
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('blocks a user outside the Production allowlist before querying Wompi', async () => {
    vi.stubEnv('VERCEL_ENV', 'production');
    vi.stubEnv('SUPABASE_URL_PRODUCTION', 'https://production-project.supabase.co');
    vi.stubEnv('WOMPI_ENVIRONMENT', 'production');
    vi.stubEnv('WOMPI_API_BASE_URL_PRODUCTION', 'https://production.wompi.co/v1');
    vi.stubEnv('WOMPI_PUBLIC_KEY_PRODUCTION', 'pub_prod_synthetic-test');
    vi.stubEnv('WOMPI_PRIVATE_KEY_PRODUCTION', 'prv_prod_synthetic-test');
    vi.stubEnv('WOMPI_PAYMENT_SESSIONS_ALLOWED_USER_ID', 'cccccccc-cccc-4ccc-8ccc-cccccccccccc');
    const res = makeResponse();

    await handler(request(), res);

    expect(res.statusCode).toBe(403);
    expect(fetchMock).not.toHaveBeenCalled();
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('queries Wompi with the server private key and reconciles the verified transaction', async () => {
    const res = makeResponse();

    await handler(request(), res);

    expect(res.statusCode).toBe(200);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(fetchMock).toHaveBeenCalledWith(
      `https://sandbox.wompi.co/v1/transactions/${transactionId}`,
      expect.objectContaining({
        method: 'GET',
        redirect: 'error',
        headers: {
          Authorization: 'Bearer prv_test_unit_test',
          Accept: 'application/json',
        },
      }),
    );
    expect(supabaseAdmin!.rpc).toHaveBeenCalledOnce();
    expect(supabaseAdmin!.rpc).toHaveBeenCalledWith(
      'process_verified_wompi_event_by_provider_session', expect.objectContaining({
        p_provider_session_id: paymentLinkId,
        p_transaction_id: transactionId,
        p_provider_status: 'approved',
        p_amount: 120000,
        p_currency: 'COP',
        p_expected_user_id: userId,
        p_expected_order_id: orderId,
      }));
    expect(JSON.parse(res.body).data).toEqual({
      status: 'paid',
      orderStatus: 'paid',
      reconciliation: 'applied',
    });
  });

  it('retries a transient Wompi GET once without creating another payment link', async () => {
    fetchMock.mockRejectedValueOnce(new Error('temporary network failure'));
    const res = makeResponse();

    await handler(request(), res);

    expect(res.statusCode).toBe(200);
    expect(fetchMock).toHaveBeenCalledTimes(2);
    expect(supabaseAdmin!.rpc).toHaveBeenCalledTimes(1);
    expect(supabaseAdmin!.rpc).toHaveBeenCalledWith(
      'process_verified_wompi_event_by_provider_session',
      expect.anything(),
    );
  });

  it('retries an idempotent reconciliation RPC without duplicating effects', async () => {
    (supabaseAdmin!.rpc as ReturnType<typeof vi.fn>).mockResolvedValueOnce({
      data: null,
      error: { code: 'TEMPORARY_DATABASE_ERROR' },
    });
    const res = makeResponse();

    await handler(request(), res);

    expect(res.statusCode).toBe(200);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(supabaseAdmin!.rpc).toHaveBeenCalledTimes(2);
    expect(supabaseAdmin!.rpc).toHaveBeenNthCalledWith(
      1,
      'process_verified_wompi_event_by_provider_session',
      expect.anything(),
    );
    expect(supabaseAdmin!.rpc).toHaveBeenNthCalledWith(
      2,
      'process_verified_wompi_event_by_provider_session',
      expect.anything(),
    );
  });

  it('rejects client-supplied payment status and amount fields', async () => {
    const res = makeResponse();

    await handler(request({ transactionId, status: 'APPROVED', amount_in_cents: 1 }), res);

    expect(res.statusCode).toBe(400);
    expect(fetchMock).not.toHaveBeenCalled();
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('rejects a provider amount mismatch before recording a verified event', async () => {
    currentOrderStatus = 'pending_payment';
    userOrderQuery.maybeSingle.mockResolvedValue({
      data: { id: orderId, status: 'pending_payment', payment_status: 'pending' },
      error: null,
    });
    fetchMock.mockResolvedValueOnce(providerResponse({ amount_in_cents: 1 }));
    (supabaseAdmin!.rpc as ReturnType<typeof vi.fn>).mockResolvedValueOnce({
      data: { status: 'stale' },
      error: null,
    });
    const res = makeResponse();

    await handler(request(), res);

    expect(res.statusCode).toBe(200);
    expect(supabaseAdmin!.rpc).toHaveBeenCalledTimes(1);
    expect(supabaseAdmin!.rpc).toHaveBeenCalledWith(
      'process_verified_wompi_event_by_provider_session',
      expect.objectContaining({ p_amount: 0.01 }),
    );
    expect(JSON.parse(res.body).data).toEqual({
      status: 'pending',
      orderStatus: 'pending_payment',
      reconciliation: 'stale',
    });
  });

  it('does not accept an invalid Wompi transaction status', async () => {
    fetchMock.mockResolvedValueOnce(providerResponse({ status: 'UNKNOWN' }));
    const res = makeResponse();

    await handler(request(), res);

    expect(res.statusCode).toBe(502);
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });
});