import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('../../lib/api-helpers/supabase.js', () => ({
  supabaseAdmin: {
    auth: { getUser: vi.fn() },
    from: vi.fn(),
    rpc: vi.fn(),
  },
}));

import { supabaseAdmin } from '../../lib/api-helpers/supabase.js';
import handler from '../orders/[id]/cancel.js';

const orderId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const userId = 'user-1';

function createQuery(result: { data: unknown; error: unknown }) {
  const query: any = {
    select: vi.fn(() => query),
    eq: vi.fn(() => query),
    order: vi.fn(() => query),
    maybeSingle: vi.fn().mockResolvedValue(result),
    then: (resolve: (value: typeof result) => unknown) => Promise.resolve(result).then(resolve),
  };
  return query;
}

function makeResponse() {
  return {
    statusCode: 200,
    headers: {} as Record<string, string>,
    body: '',
    setHeader(name: string, value: string) { this.headers[name] = value; },
    end(body: string) { this.body = body; },
  };
}

function makeRequest(authorization = 'Bearer test-access-token') {
  return {
    method: 'POST',
    headers: authorization ? { authorization } : {},
    query: { id: orderId },
  };
}

describe('pending order cancellation endpoint', () => {
  let profileQuery: ReturnType<typeof createQuery>;
  let ordersQuery: ReturnType<typeof createQuery>;
  let attemptsQuery: ReturnType<typeof createQuery>;
  const providerAttempt = {
    id: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    reference: 'attempt-ref-1',
    status: 'created',
    session_state: 'ready',
    session_created_at: '2026-12-07T10:00:00.000Z',
    expected_amount: '1000.00',
    transaction_id: null,
    provider_session_id: 'link-test-123',
    provider_session_type: 'payment_link',
  };

  beforeEach(() => {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
    vi.resetAllMocks();
    profileQuery = createQuery({
      data: { id: userId, role: 'CUSTOMER', is_active: true },
      error: null,
    });
    ordersQuery = createQuery({
      data: { id: orderId, user_id: userId, status: 'pending_payment' },
      error: null,
    });
    attemptsQuery = createQuery({ data: [], error: null });
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => {
      if (table === 'profiles') return profileQuery;
      if (table === 'orders') return ordersQuery;
      return attemptsQuery;
    });
    (supabaseAdmin!.auth.getUser as ReturnType<typeof vi.fn>).mockResolvedValue({
      data: { user: { id: userId } },
      error: null,
    });
  });

  it('does not access orders or invoke the RPC without a session', async () => {
    const res = makeResponse();

    await handler(makeRequest(''), res);

    expect(res.statusCode).toBe(401);
    expect(supabaseAdmin!.from).not.toHaveBeenCalled();
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('does not access orders or invoke the RPC for an inactive user', async () => {
    profileQuery = createQuery({
      data: { id: userId, role: 'CUSTOMER', is_active: false },
      error: null,
    });
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => {
      if (table === 'profiles') return profileQuery;
      if (table === 'orders') return ordersQuery;
      return attemptsQuery;
    });
    const res = makeResponse();

    await handler(makeRequest(), res);

    expect(res.statusCode).toBe(403);
    expect(supabaseAdmin!.from).toHaveBeenCalledWith('profiles');
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('does not invoke the RPC when the order belongs to another user', async () => {
    ordersQuery = createQuery({
      data: { id: orderId, user_id: 'another-user', status: 'pending_payment' },
      error: null,
    });
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => {
      if (table === 'profiles') return profileQuery;
      if (table === 'orders') return ordersQuery;
      return attemptsQuery;
    });
    const res = makeResponse();

    await handler(makeRequest(), res);

    expect(res.statusCode).toBe(404);
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('rejects a non-pending order without side effects', async () => {
    ordersQuery = createQuery({
      data: { id: orderId, user_id: userId, status: 'payment_review' },
      error: null,
    });
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => {
      if (table === 'profiles') return profileQuery;
      if (table === 'orders') return ordersQuery;
      return attemptsQuery;
    });
    const res = makeResponse();

    await handler(makeRequest(), res);

    expect(res.statusCode).toBe(409);
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('calls the RPC only after verifying the authenticated user owns the pending order', async () => {
    (supabaseAdmin!.rpc as ReturnType<typeof vi.fn>).mockResolvedValue({
      data: { id: orderId, status: 'cancelled' },
      error: null,
    });
    const res = makeResponse();

    await handler(makeRequest(), res);

    expect(supabaseAdmin!.auth.getUser).toHaveBeenCalledWith('test-access-token');
    expect(profileQuery.eq).toHaveBeenCalledWith('id', userId);
    expect(supabaseAdmin!.from).toHaveBeenCalledWith('orders');
    expect(ordersQuery.select).toHaveBeenCalledWith('id,user_id,status');
    expect(ordersQuery.eq).toHaveBeenCalledWith('id', orderId);
    expect(supabaseAdmin!.from).toHaveBeenCalledWith('payment_attempts');
    expect(supabaseAdmin!.rpc).toHaveBeenCalledWith('cancel_pending_order', {
      p_order_id: orderId,
      p_user_id: userId,
      p_provider_verifications: [],
    });
    expect(JSON.parse(res.body)).toMatchObject({
      ok: true,
      data: { order: { id: orderId, status: 'cancelled' } },
    });
  });

  it('returns a controlled error instead of success when the RPC fails', async () => {
    (supabaseAdmin!.rpc as ReturnType<typeof vi.fn>).mockResolvedValue({
      data: null,
      error: { code: 'PGRST202' },
    });
    const res = makeResponse();

    await handler(makeRequest(), res);

    expect(res.statusCode).toBe(503);
    expect(JSON.parse(res.body)).toMatchObject({ ok: false });
  });

  it('disables the Payment Link, exhausts transaction pages, and passes fresh proof to the RPC', async () => {
    attemptsQuery = createQuery({ data: [providerAttempt], error: null });
    vi.stubEnv('WOMPI_ENVIRONMENT', 'sandbox');
    vi.stubEnv('WOMPI_API_BASE_URL', 'https://sandbox.wompi.co/v1');
    vi.stubEnv('WOMPI_PUBLIC_KEY', 'pub_test_unit');
    vi.stubEnv('WOMPI_PRIVATE_KEY', 'prv_test_unit');
    const transactionPageResponse = (page: number, start: number, count: number) => new Response(JSON.stringify({
      data: Array.from({ length: count }, (_, index) => ({
        id: `transaction-${start + index}`,
        payment_link_id: 'link-test-123',
        status: 'DECLINED',
        currency: 'COP',
        amount_in_cents: 100000,
      })),
      meta: { page, page_size: 100, total_results: 101 },
    }), { status: 200 });
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(new Response('{}', { status: 200 }))
      .mockResolvedValueOnce(new Response(JSON.stringify({ data: { id: 'link-test-123', active: false } }), { status: 200 }))
      .mockResolvedValueOnce(transactionPageResponse(1, 0, 100))
      .mockResolvedValueOnce(transactionPageResponse(2, 100, 1))
      .mockResolvedValueOnce(new Response(JSON.stringify({ data: { id: 'link-test-123', active: false } }), { status: 200 }));
    vi.stubGlobal('fetch', fetchMock);
    const stageLogger = vi.spyOn(console, 'info').mockImplementation(() => undefined);
    (supabaseAdmin!.rpc as ReturnType<typeof vi.fn>).mockResolvedValue({
      data: { status: 'cancelled', id: orderId, released_reservations: 0 }, error: null,
    });

    const res = makeResponse();
    await handler(makeRequest(), res);

    expect(fetchMock).toHaveBeenCalledTimes(5);
    expect(fetchMock.mock.calls[0][0]).toBe('https://sandbox.wompi.co/v1/payment_links/link-test-123');
    expect(JSON.parse(fetchMock.mock.calls[0][1].body)).toEqual({ active: false });
    expect(String(fetchMock.mock.calls[2][0])).toContain('/transactions?');
    expect(new URL(String(fetchMock.mock.calls[2][0])).searchParams.get('page')).toBe('1');
    expect(new URL(String(fetchMock.mock.calls[3][0])).searchParams.get('page')).toBe('2');
    expect(supabaseAdmin!.rpc).toHaveBeenCalledWith('cancel_pending_order', expect.objectContaining({
      p_order_id: orderId,
      p_user_id: userId,
      p_provider_verifications: [expect.objectContaining({
        provider_session_id: 'link-test-123',
        reference: 'attempt-ref-1',
        link_active: false,
        transactions_terminal: true,
      })],
    }));
    expect(res.statusCode).toBe(200);
    const stageLogs = stageLogger.mock.calls.map(([, fields]) => fields);
    expect(stageLogs.map((fields) => fields.stage)).toEqual([
      'deactivate_link',
      'verify_link_before_scan',
      'list_transactions',
      'verify_link_after_scan',
    ]);
    for (const fields of stageLogs) {
      const expectedKeys = [
        'attempt_id', 'duration_ms', 'http_status', 'link_id',
        'order_id', 'provider_error_code', 'stage', 'validation_failure',
      ];
      if (fields.stage === 'list_transactions') {
        expectedKeys.push('pagination_shape', 'pagination_keys');
      }
      expect(Object.keys(fields).sort()).toEqual(expectedKeys.sort());
      expect(fields).toMatchObject({
        http_status: 200,
        provider_error_code: null,
        validation_failure: null,
        link_id: 'link-test-123',
        order_id: orderId,
        attempt_id: providerAttempt.id,
      });
      expect(fields.duration_ms).toEqual(expect.any(Number));
    }
    expect(stageLogs.find((fields) => fields.stage === 'list_transactions'))
      .toMatchObject({
        pagination_shape: 'valid',
        pagination_keys: {
          root: ['data', 'meta'],
          meta: ['page', 'page_size', 'total_results'],
        },
      });
  });

  it('does not call the RPC when Wompi still reports an active Payment Link', async () => {
    attemptsQuery = createQuery({ data: [providerAttempt], error: null });
    vi.stubEnv('WOMPI_ENVIRONMENT', 'sandbox');
    vi.stubEnv('WOMPI_API_BASE_URL', 'https://sandbox.wompi.co/v1');
    vi.stubEnv('WOMPI_PUBLIC_KEY', 'pub_test_unit');
    vi.stubEnv('WOMPI_PRIVATE_KEY', 'prv_test_unit');
    vi.stubGlobal('fetch', vi.fn()
      .mockResolvedValueOnce(new Response('{}', { status: 200 }))
      .mockResolvedValueOnce(new Response(JSON.stringify({ data: { id: 'link-test-123', active: true } }), { status: 200 })));

    const res = makeResponse();
    await handler(makeRequest(), res);

    expect(res.statusCode).toBe(409);
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });

  it('does not cancel while a Wompi transaction remains PENDING', async () => {
    attemptsQuery = createQuery({ data: [providerAttempt], error: null });
    vi.stubEnv('WOMPI_ENVIRONMENT', 'sandbox');
    vi.stubEnv('WOMPI_API_BASE_URL', 'https://sandbox.wompi.co/v1');
    vi.stubEnv('WOMPI_PUBLIC_KEY', 'pub_test_unit');
    vi.stubEnv('WOMPI_PRIVATE_KEY', 'prv_test_unit');
    vi.stubGlobal('fetch', vi.fn()
      .mockResolvedValueOnce(new Response('{}', { status: 200 }))
      .mockResolvedValueOnce(new Response(JSON.stringify({ data: { id: 'link-test-123', active: false } }), { status: 200 }))
      .mockResolvedValueOnce(new Response(JSON.stringify({
        data: [{
          payment_link_id: 'link-test-123',
          status: 'PENDING',
          currency: 'COP',
          amount_in_cents: 100000,
        }],
        meta: { page: 1, page_size: 100, total_results: 1 },
      }), { status: 200 })));

    const res = makeResponse();
    await handler(makeRequest(), res);

    expect(res.statusCode).toBe(409);
    expect(supabaseAdmin!.rpc).not.toHaveBeenCalled();
  });
});
