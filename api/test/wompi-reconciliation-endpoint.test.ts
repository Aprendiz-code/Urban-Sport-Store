import { beforeEach, describe, expect, it, vi } from 'vitest';

const reconciliationMocks = vi.hoisted(() => ({
  reconcile: vi.fn(),
}));

vi.mock('../../lib/api-helpers/wompi-reconciliation.js', () => ({
  reconcilePendingWompiAttempt: reconciliationMocks.reconcile,
}));

import handler from '../payments/reconcile-wompi.js';

function makeResponse() {
  return {
    statusCode: 200,
    headers: {} as Record<string, string>,
    body: '',
    setHeader(name: string, value: string) { this.headers[name] = value; },
    end(body = '') { this.body = body; },
  };
}

describe('Wompi reconciliation endpoint', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    process.env.WOMPI_RECONCILIATION_SECRET = 'test-reconciliation-secret';
  });

  it('rejects requests without the shared secret', async () => {
    const res = makeResponse();

    await handler({ method: 'POST', headers: {}, body: {} }, res);

    expect(res.statusCode).toBe(401);
    expect(reconciliationMocks.reconcile).not.toHaveBeenCalled();
  });

  it('rejects unknown body fields', async () => {
    const res = makeResponse();

    await handler({
      method: 'POST',
      headers: { 'x-wompi-reconcile-secret': 'test-reconciliation-secret' },
      body: { privateKey: 'do-not-forward' },
    }, res);

    expect(res.statusCode).toBe(400);
    expect(reconciliationMocks.reconcile).not.toHaveBeenCalled();
  });

  it('accepts only allowed reconciliation identifiers', async () => {
    reconciliationMocks.reconcile.mockResolvedValue({
      status: 'stale',
      paymentAttemptId: null,
      orderId: null,
      providerSessionId: null,
      transactionId: null,
      reason: 'attempt_not_found',
    });
    const res = makeResponse();

    await handler({
      method: 'POST',
      headers: { 'x-wompi-reconcile-secret': 'test-reconciliation-secret' },
      body: { providerSessionId: 'link_test_1' },
    }, res);

    expect(res.statusCode).toBe(200);
    expect(reconciliationMocks.reconcile).toHaveBeenCalledWith({
      attemptId: undefined,
      orderId: undefined,
      providerSessionId: 'link_test_1',
      transactionId: undefined,
    });
  });
});
