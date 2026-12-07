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
    maybeSingle: vi.fn().mockResolvedValue(result),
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

  beforeEach(() => {
    vi.resetAllMocks();
    profileQuery = createQuery({
      data: { id: userId, role: 'CUSTOMER', is_active: true },
      error: null,
    });
    ordersQuery = createQuery({
      data: { id: orderId, user_id: userId, status: 'pending_payment' },
      error: null,
    });
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => (
      table === 'profiles' ? profileQuery : ordersQuery
    ));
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
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => (
      table === 'profiles' ? profileQuery : ordersQuery
    ));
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
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => (
      table === 'profiles' ? profileQuery : ordersQuery
    ));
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
    (supabaseAdmin!.from as ReturnType<typeof vi.fn>).mockImplementation((table: string) => (
      table === 'profiles' ? profileQuery : ordersQuery
    ));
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
    expect(supabaseAdmin!.rpc).toHaveBeenCalledWith('cancel_pending_order', {
      p_order_id: orderId,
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
});
