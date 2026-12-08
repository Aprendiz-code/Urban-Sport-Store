import { beforeEach, describe, expect, it, vi } from 'vitest';

const shippingHandlers = vi.hoisted(() => ({
  destinations: vi.fn(),
  estimate: vi.fn(),
  quotes: vi.fn(),
  rates: vi.fn(),
}));

vi.mock('../../lib/api-helpers/shipping/destinations.ts', () => ({ default: shippingHandlers.destinations }));
vi.mock('../../lib/api-helpers/shipping/estimate.ts', () => ({ default: shippingHandlers.estimate }));
vi.mock('../../lib/api-helpers/shipping/quotes.ts', () => ({ default: shippingHandlers.quotes }));
vi.mock('../../lib/api-helpers/shipping/rates.ts', () => ({ default: shippingHandlers.rates }));

import handler from '../shipping.js';

function response() {
  return {
    statusCode: 200,
    headers: {} as Record<string, string>,
    body: '',
    setHeader(name: string, value: string) { this.headers[name] = value; },
    end(body: string) { this.body = body; },
  };
}

describe('GET/POST /api/shipping router', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it.each([
    ['destinations', 'GET'],
    ['estimate', 'POST'],
    ['quotes', 'POST'],
    ['rates', 'GET'],
    ['rates', 'POST'],
    ['rates', 'PATCH'],
  ])('dispatches the %s resource for %s without changing the request', async (resource, method) => {
    const req = { method, query: { resource }, headers: {}, body: {} };
    const res = response();

    await handler(req, res);

    const selectedHandler = shippingHandlers[resource as keyof typeof shippingHandlers];
    expect(selectedHandler).toHaveBeenCalledOnce();
    expect(selectedHandler).toHaveBeenCalledWith(req, res);
    for (const [name, candidate] of Object.entries(shippingHandlers)) {
      if (name !== resource) expect(candidate).not.toHaveBeenCalled();
    }
  });

  it.each([undefined, 'unknown'])('returns 404 for an invalid resource: %s', async (resource) => {
    const res = response();

    await handler({ method: 'GET', query: { resource } }, res);

    expect(res.statusCode).toBe(404);
    expect(Object.values(shippingHandlers).every((candidate) => !candidate.mock.calls.length)).toBe(true);
  });
});

describe('shipping Vercel rewrites', () => {
  it.each([
    ['destinations', '/api/shipping/destinations', '/api/shipping?resource=destinations'],
    ['quotes', '/api/shipping/quotes', '/api/shipping?resource=quotes'],
    ['rates', '/api/shipping/rates', '/api/shipping?resource=rates'],
  ])('preserves the %s public path through the consolidated handler', async (resource, source, destination) => {
    const { readFileSync } = await import('node:fs');
    const config = JSON.parse(readFileSync(new URL('../../vercel.json', import.meta.url), 'utf8'));

    expect(config.rewrites).toContainEqual({ source, destination });
  });

  it('preserves the estimate public path through the quotes handler', async () => {
    const { readFileSync } = await import('node:fs');
    const config = JSON.parse(readFileSync(new URL('../../vercel.json', import.meta.url), 'utf8'));

    expect(config.rewrites).toContainEqual({
      source: '/api/shipping/estimate',
      destination: '/api/shipping/quotes?resource=estimate',
    });
  });
});