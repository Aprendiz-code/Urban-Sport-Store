import { beforeEach, describe, expect, it, vi } from 'vitest';
import { readFileSync } from 'node:fs';

const mocks = vi.hoisted(() => ({
  from: vi.fn(),
  getUser: vi.fn(),
  productRows: [] as any[],
  categoryRows: [] as any[],
  destinations: [] as any[],
  insertedQuote: null as any,
}));

vi.mock('../../lib/api-helpers/supabase.js', () => ({
  supabaseAdmin: {
    from: mocks.from,
    auth: { getUser: mocks.getUser },
  },
}));

vi.mock('../../lib/server/dane-divipola.js', () => ({
  listDaneShippingDestinations: vi.fn(async () => mocks.destinations),
  findDaneShippingDestination: vi.fn(async (code: string) => (
    mocks.destinations.find((destination: any) => destination.code === code) ?? null
  )),
}));

import handler from '../shipping/quotes.js';
import estimateHandler from '../shipping/estimate.js';
import destinationsHandler from '../shipping/destinations.js';

const productId = '11111111-1111-4111-8111-111111111111';
const secondProductId = '33333333-3333-4333-8333-333333333333';
const bogota = { code: '11001000', daneCode: '11001', department: 'Bogotá D.C.', municipality: 'Bogotá D.C.', type: 'Municipio' };
const medellin = { code: '05001000', daneCode: '05001', department: 'Antioquia', municipality: 'Medellín', type: 'Municipio' };
const otherDestination = { code: '66045000', daneCode: '66045', department: 'Risaralda', municipality: 'Apía', type: 'Municipio' };
const requestBody = {
  destinationCode: '11001000',
  address: {
    recipientName: 'Ana Gómez',
    addressLine1: 'Cra 15 #84-25',
    city: 'Bogotá D.C.',
    state: 'Bogotá D.C.',
    postalCode: '110221',
    country: 'CO',
    phone: '+57 311 234 5678',
  },
  items: [{ productId, quantity: 1 }],
};

const productRow = {
  id: productId,
  sku: 'STAGING-SYNTH-001',
  price: '30000',
  is_active: true,
  category_id: 'category-shoes',
  shipping_weight_grams: 1000,
  shipping_length_cm: 20,
  shipping_width_cm: 20,
  shipping_height_cm: 10,
  shipping_declared_value_cop: 30000,
  shipping_units_per_guide: 1,
};

function query(result: unknown) {
  const filters: Array<{ method: string; column: string; value: unknown }> = [];
  const filteredResult = () => {
    if (!result || typeof result !== 'object' || !Array.isArray((result as any).data)) return result;
    const rows = (result as any).data.filter((row: any) => filters.every(({ method, column, value }) => {
      if (method === 'eq') return row[column] === value;
      if (method === 'lte') return row[column] <= value;
      if (method === 'gte') return row[column] >= value;
      if (method === 'in') return Array.isArray(value) && value.includes(row[column]);
      return true;
    }));
    return { ...(result as any), data: rows };
  };
  const builder: any = {
    select: vi.fn(() => builder),
    eq: vi.fn((column: string, value: unknown) => { filters.push({ method: 'eq', column, value }); return builder; }),
    lte: vi.fn((column: string, value: unknown) => { filters.push({ method: 'lte', column, value }); return builder; }),
    gte: vi.fn((column: string, value: unknown) => { filters.push({ method: 'gte', column, value }); return builder; }),
    limit: vi.fn((_count: number) => builder),
    in: vi.fn((column: string, value: unknown[]) => { filters.push({ method: 'in', column, value }); return builder; }),
    insert: vi.fn((row: unknown) => { mocks.insertedQuote = row; return builder; }),
    maybeSingle: vi.fn(() => Promise.resolve(filteredResult())),
    then: (resolve: (value: unknown) => unknown) => Promise.resolve(filteredResult()).then(resolve),
  };
  return builder;
}

function response() {
  return {
    statusCode: 200,
    headers: {} as Record<string, string>,
    body: '',
    setHeader(name: string, value: string) { this.headers[name] = value; },
    end(body: string) { this.body = body; },
  };
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.insertedQuote = null;
  mocks.productRows = [{ ...productRow }];
  mocks.categoryRows = [{ id: 'category-shoes', name: 'Calzado' }];
  mocks.destinations = [bogota, medellin, otherDestination];
  mocks.getUser.mockResolvedValue({ data: { user: { id: 'user-1' } }, error: null });
  mocks.from.mockImplementation((table: string) => {
    if (table === 'profiles') return query({ data: { id: 'user-1', role: 'CUSTOMER', is_active: true }, error: null });
    if (table === 'products') return query({ data: mocks.productRows, error: null });
    if (table === 'categories') return query({ data: mocks.categoryRows, error: null });
    if (table === 'shipping_quotes') return query({ data: null, error: null });
    if (table === 'shipping_rates') return query({
      data: [
        {
          id: 'e2e00000-0000-4000-8000-000000000003', carrier: 'coordinadora',
          origin_code: '11001000', origin_city: 'Bogota', origin_department: 'Cundinamarca',
          destination_code: '11001000', destination_city: 'Bogota', destination_department: 'Cundinamarca',
          route_category: 'Local', min_billable_weight_grams: 1000, max_billable_weight_grams: 2000,
          base_rate_cop: 8474, handling_type: 'percentage', handling_value: 1,
          handling_basis: 'declared_value', handling_rounding: 'exact', estimated_delivery_business_days: 1,
          valid_from: '2026-12-01', valid_until: '2099-12-31', is_active: true,
        },
        {
          id: 'medellin-rate', carrier: 'coordinadora',
          origin_code: '11001000', origin_city: 'Bogota', origin_department: 'Cundinamarca',
          destination_code: '05001000', destination_city: 'Medellin', destination_department: 'Antioquia',
          route_category: 'National 1', min_billable_weight_grams: 1000, max_billable_weight_grams: 5000,
          base_rate_cop: 18012, handling_type: 'percentage', handling_value: 1,
          handling_basis: 'declared_value', handling_rounding: 'exact', estimated_delivery_business_days: 3,
          valid_from: '2026-12-01', valid_until: '2099-12-31', is_active: true,
        },
        {
          id: 'other-rate', carrier: 'coordinadora',
          origin_code: '11001000', origin_city: 'Bogota', origin_department: 'Cundinamarca',
          destination_code: '66045000', destination_city: 'Apia', destination_department: 'Risaralda',
          route_category: 'Other', min_billable_weight_grams: 1000, max_billable_weight_grams: 5000,
          base_rate_cop: 28196, handling_type: 'percentage', handling_value: 1,
          handling_basis: 'declared_value', handling_rounding: 'exact', estimated_delivery_business_days: 5,
          valid_from: '2026-12-01', valid_until: '2099-12-31', is_active: true,
        },
      ],
      error: null,
    });
    throw new Error(`Unexpected table: ${table}`);
  });
});

describe('POST /api/shipping/estimate', () => {
  it('dispatches the public estimate rewrite through the quotes function', async () => {
    const res = response();
    await handler({
      method: 'POST',
      url: '/api/shipping/quotes?resource=estimate',
      body: { destinationCode: medellin.code, items: [{ productId, quantity: 4 }] },
    }, res);

    expect(res.statusCode).toBe(200);
    expect(JSON.parse(res.body).data.estimate).toMatchObject({ amountCop: 25161, subtotalCop: 120000 });
  });

  it('estimates shipping without a session and uses server product prices', async () => {
    const res = response();
    await estimateHandler({ method: 'POST', body: { destinationCode: medellin.code, items: [{ productId, quantity: 4 }] } }, res);

    expect(res.statusCode).toBe(200);
    expect(JSON.parse(res.body).data.estimate).toMatchObject({
      amountCop: 25161,
      subtotalCop: 120000,
      zone: 'NACIONAL_1',
      billableWeightKg: 4,
      baseRateCop: 25061,
      insuranceCop: 100,
    });
  });

  it('rejects client-supplied prices instead of trusting them', async () => {
    const res = response();
    await estimateHandler({
      method: 'POST',
      body: { destinationCode: medellin.code, items: [{ productId, quantity: 1, unitPriceCop: 1 }] },
    }, res);
    expect(res.statusCode).toBe(400);
    expect(mocks.from).not.toHaveBeenCalled();
  });

  it('returns advisor-only without a price for a rural address', async () => {
    const res = response();
    await estimateHandler({
      method: 'POST',
      body: { destinationCode: medellin.code, ruralAddress: true, items: [{ productId, quantity: 1 }] },
    }, res);
    expect(res.statusCode).toBe(200);
    expect(JSON.parse(res.body).data).toMatchObject({ requiresAdvisor: true, estimate: null });
  });

  it('rewrites the public estimate route to the shared quotes function', () => {
    const vercelConfig = JSON.parse(readFileSync(new URL('../../vercel.json', import.meta.url), 'utf8'));
    expect(vercelConfig.rewrites).toContainEqual({
      source: '/api/shipping/estimate',
      destination: '/api/shipping/quotes?resource=estimate',
    });
  });
});

describe('POST /api/shipping/quotes', () => {
  it('persists a user-bound quote using server product, DANE and tariff data', async () => {
    const res = response();
    await handler({
      method: 'POST',
      headers: { authorization: 'Bearer session' },
      body: {
        ...requestBody,
        destinationCode: medellin.code,
        address: { ...requestBody.address, city: medellin.municipality, state: medellin.department },
        items: [{ productId, quantity: 4 }],
      },
    }, res);

    const payload = JSON.parse(res.body);
    expect(res.statusCode).toBe(201);
    expect(payload.data.quote).toMatchObject({
      provider: 'coordinadora',
      calculatedBy: 'urban_sport_store',
      currency: 'COP',
      amountCop: 25161,
      subtotalCop: 120000,
      zone: 'NACIONAL_1',
      billableWeightKg: 4,
      baseRateCop: 25061,
      insuranceCop: 100,
      coverage: { covered: true, originCode: '11001000', destinationCode: medellin.code },
      destination: medellin,
      estimatedDelivery: { minBusinessDays: 2, maxBusinessDays: 5 },
    });
    expect(mocks.insertedQuote).toMatchObject({
      user_id: 'user-1',
      carrier: 'coordinadora',
      currency: 'COP',
      amount_cop: 25161,
      rate_id: null,
      status: 'issued',
      address_snapshot: { ...requestBody.address, city: medellin.municipality, state: medellin.department },
      items_snapshot: [{ productId, quantity: 4 }],
    });
    expect(mocks.insertedQuote.rate_snapshot.pricingModel).toBe('urban_sport_store_tariffs_v1');
    expect(mocks.insertedQuote.products_snapshot).toEqual([
      expect.objectContaining({ realWeightGrams: 1000, unitWeightGrams: 1000 }),
    ]);
    expect(mocks.insertedQuote.quote_snapshot.pricingModel).toBe('urban_sport_store_tariffs_v1');
    expect(mocks.insertedQuote.quote_snapshot.products).toEqual(mocks.insertedQuote.products_snapshot);
    expect(Date.parse(payload.data.quote.expiresAt) - Date.now()).toBeGreaterThan(29 * 60_000);
    expect(Date.parse(payload.data.quote.expiresAt) - Date.now()).toBeLessThanOrEqual(30 * 60_000);
  });

  it('stores the same canonical item order used by the re-quote contract', async () => {
    mocks.productRows = [
      { ...productRow, id: secondProductId, sku: 'STAGING-SYNTH-002' },
      { ...productRow },
    ];
    const res = response();
    await handler({
      method: 'POST',
      headers: { authorization: 'Bearer session' },
      body: {
        ...requestBody,
        items: [
          { productId: secondProductId, quantity: 1 },
          { productId, quantity: 1 },
        ],
      },
    }, res);

    expect(res.statusCode).toBe(201);
    expect(mocks.insertedQuote.items_snapshot).toEqual([
      { productId, quantity: 1 },
      { productId: secondProductId, quantity: 1 },
    ]);
  });

  it('returns advisor-only without persisting a quote for a rural address', async () => {
    const res = response();
    await handler({ method: 'POST', headers: { authorization: 'Bearer session' }, body: { ...requestBody, ruralAddress: true } }, res);

    expect(res.statusCode).toBe(422);
    expect(JSON.parse(res.body).error.message).toContain('Consulta con un asesor');
    expect(mocks.insertedQuote).toBeNull();
  });

  it('rejects inactive products before persistence', async () => {
    mocks.productRows = [{ ...productRow, is_active: false }];
    const res = response();
    await handler({ method: 'POST', headers: { authorization: 'Bearer session' }, body: requestBody }, res);

    expect(res.statusCode).toBe(422);
    expect(mocks.insertedQuote).toBeNull();
  });

  it('defaults unmapped DANE municipalities to OTRAS', async () => {
    const res = response();
    await handler({
      method: 'POST',
      headers: { authorization: 'Bearer session' },
      body: {
        ...requestBody,
        destinationCode: otherDestination.code,
        address: { ...requestBody.address, city: otherDestination.municipality, state: otherDestination.department },
      },
    }, res);

    expect(res.statusCode).toBe(201);
    expect(JSON.parse(res.body).data.quote).toMatchObject({ zone: 'OTRAS', amountCop: 28196 });
    expect(mocks.insertedQuote).not.toBeNull();
  });

  it('does not persist a quote for an unconfigured destination code', async () => {
    const res = response();
    await handler({
      method: 'POST',
      headers: { authorization: 'Bearer session' },
      body: { ...requestBody, destinationCode: '99999999' },
    }, res);

    expect(res.statusCode).toBe(422);
    expect(mocks.insertedQuote).toBeNull();
  });

  it('requires an authenticated active profile', async () => {
    mocks.getUser.mockResolvedValueOnce({ data: { user: null }, error: new Error('invalid') });
    const res = response();
    await handler({ method: 'POST', headers: {}, body: requestBody }, res);
    expect(res.statusCode).toBe(401);
    expect(mocks.insertedQuote).toBeNull();
  });
});

describe('GET /api/shipping/destinations', () => {
  it('returns the DANE catalogue publicly with cache headers', async () => {
    const res = response();
    await destinationsHandler({ method: 'GET', headers: {} }, res);

    expect(res.statusCode).toBe(200);
    expect(res.headers['Cache-Control']).toContain('s-maxage=86400');
    expect(JSON.parse(res.body).data.destinations).toEqual([medellin, bogota, otherDestination]);
  });
});