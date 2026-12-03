import { randomUUID } from 'node:crypto';
import { ApiError, jsonError, jsonResponse } from '../../lib/api-helpers/response.ts';
import { supabaseAdmin } from '../../lib/api-helpers/supabase.ts';
import { requireActiveProfile } from '../../lib/api-helpers/admin.ts';
import { requireAuthenticatedUser } from '../../lib/api-helpers/auth.ts';
import { handleShippingEstimate } from '../../lib/server/shipping-estimate-handler.ts';
import tarifasEnvio from '../../tarifas-envio.json' with { type: 'json' };
import { calculateTariffQuote, ShippingTariffError } from '../../lib/server/shipping-tariff-service.ts';
import {
  normalizeShippingQuoteRequest,
  shippingQuoteRequestSchema,
} from '../../src/lib/commerce-validation.ts';

const QUOTE_LIFETIME_MINUTES = 30;

function parseJsonBody(req: any): Promise<unknown> {
  if (req.body !== undefined) {
    if (typeof req.body !== 'string') return Promise.resolve(req.body);
    try { return Promise.resolve(JSON.parse(req.body)); } catch { return Promise.reject(new ApiError(400, 'El cuerpo JSON no es válido.')); }
  }
  return new Promise((resolve, reject) => {
    let body = '';
    req.on('data', (chunk: any) => {
      body += chunk;
      if (new TextEncoder().encode(body).byteLength > 16384) reject(new ApiError(400, 'La solicitud excede el tamaño máximo permitido.'));
    });
    req.on('end', () => {
      try { resolve(JSON.parse(body || '{}')); } catch { reject(new ApiError(400, 'El cuerpo JSON no es válido.')); }
    });
    req.on('error', reject);
  });
}

export default async function handler(req: any, res: any) {
  const requestUrl = new URL(req.url ?? '/', 'http://127.0.0.1');
  const resource = typeof req.query?.resource === 'string'
    ? req.query.resource
    : requestUrl.searchParams.get('resource');
  if (resource === 'estimate') return handleShippingEstimate(req, res);

  if (req.method !== 'POST') return jsonError(res, 405, 'Método no permitido.');
  try {
    const user = await requireAuthenticatedUser(req);
    await requireActiveProfile(user.id);
    const body = await parseJsonBody(req);
    const validated = shippingQuoteRequestSchema.safeParse(body);
    if (!validated.success) return jsonError(res, 400, validated.error.issues[0]?.message ?? 'La solicitud de cotización no es válida.');

    const normalizedRequest = normalizeShippingQuoteRequest(validated.data);
    const result = await calculateTariffQuote({
      destinationCode: normalizedRequest.destinationCode,
      address: normalizedRequest.address,
      items: normalizedRequest.items,
      ruralAddress: normalizedRequest.ruralAddress,
    });
    if (result.calculation.requiereAsesor) {
      return jsonResponse(res, {
        ok: false,
        error: { code: 422, message: 'Consulta con un asesor para confirmar la cobertura y el valor del envío.' },
        data: { quote: null, requiresAdvisor: true, coverage: { covered: false }, currency: 'COP' },
      }, 422);
    }

    const now = new Date();
    const quoteId = randomUUID();
    const expiresAt = new Date(now.getTime() + QUOTE_LIFETIME_MINUTES * 60_000).toISOString();
    const addressSnapshot = normalizedRequest.address;
    const itemsSnapshot = result.itemsSnapshot;
    const productsSnapshot = result.productsSnapshot;
    const amountCop = result.calculation.total as number;
    const baseRateCop = result.calculation.tarifaBase as number;
    const insuranceCop = result.calculation.seguro as number;
    const totalProductWeightGrams = productsSnapshot.reduce(
      (total, product) => total + product.unitWeightGrams * product.quantity,
      0,
    );
    const packagingWeightGrams = result.calculation.desglose.pesoEmpaqueKg * 1000;
    const rateSnapshot = {
      pricingModel: 'urban_sport_store_tariffs_v1',
      originCode: tarifasEnvio.origin.shippingCode,
      originCity: tarifasEnvio.origin.municipality,
      originDepartment: tarifasEnvio.origin.department,
      destinationCode: result.destination.code,
      destinationCity: result.destination.municipality,
      destinationDepartment: result.destination.department,
      zone: result.calculation.zona,
      billableWeightKg: result.calculation.pesoFacturable,
      baseRateCop,
      insuranceCop,
      estimatedDelivery: result.estimatedDelivery,
    };
    const quoteSnapshot = {
      id: quoteId,
      provider: 'coordinadora',
      calculatedBy: 'urban_sport_store',
      pricingModel: 'urban_sport_store_tariffs_v1',
      currency: 'COP',
      amountCop,
      baseRateCop,
      insuranceCop,
      zone: result.calculation.zona,
      billableWeightKg: result.calculation.pesoFacturable,
      billableWeightGrams: result.billableWeightGrams,
      totalProductWeightGrams,
      packagingWeightGrams,
      packageCount: result.packageCount,
      breakdown: {
        ...result.calculation.desglose,
        seguroPorcentaje: 0.005,
        seguroUmbralCop: 100000,
      },
      coverage: { covered: true, originCode: tarifasEnvio.origin.shippingCode, destinationCode: result.destination.code },
      estimatedDelivery: result.estimatedDelivery,
      subtotalCop: result.subtotalCop,
      rate: rateSnapshot,
      address: addressSnapshot,
      items: itemsSnapshot,
      products: productsSnapshot,
      expiresAt,
    };
    const { error: insertError } = await supabaseAdmin.from('shipping_quotes').insert({
      id: quoteId,
      user_id: user.id,
      carrier: 'coordinadora',
      currency: 'COP',
      amount_cop: amountCop,
      covered: true,
      estimated_delivery_business_days: result.estimatedDelivery.maxBusinessDays,
      billable_weight_grams: result.billableWeightGrams,
      package_count: result.packageCount,
      origin_code: tarifasEnvio.origin.shippingCode,
      destination_code: result.destination.code,
      address_snapshot: addressSnapshot,
      items_snapshot: itemsSnapshot,
      products_snapshot: productsSnapshot,
      subtotal_cop: result.subtotalCop,
      rate_id: null,
      rate_snapshot: rateSnapshot,
      quote_snapshot: quoteSnapshot,
      expires_at: expiresAt,
      status: 'issued',
    });
    if (insertError) {
      console.error('[Shipping Quote] Quote persistence failed', { code: insertError.code ?? 'SUPABASE_ERROR' });
      return jsonError(res, 503, 'No fue posible registrar la cotización.');
    }

    return jsonResponse(res, {
      ok: true,
      data: {
        quote: {
          id: quoteId,
          provider: 'coordinadora',
          calculatedBy: 'urban_sport_store',
          currency: 'COP',
          amountCop,
          subtotalCop: result.subtotalCop,
          zone: result.calculation.zona,
          billableWeightKg: result.calculation.pesoFacturable,
          baseRateCop,
          insuranceCop,
          breakdown: result.calculation.desglose,
          coverage: { covered: true, originCode: tarifasEnvio.origin.shippingCode, destinationCode: result.destination.code },
          destination: result.destination,
          estimatedDelivery: result.estimatedDelivery,
          expiresAt,
        },
      },
    }, 201);
  } catch (error: any) {
    if (error instanceof ApiError) return jsonError(res, error.status, error.message);
    if (error instanceof ShippingTariffError) return jsonError(res, error.status, error.message);
    console.error('[Shipping Quote] Unexpected failure', { code: error?.code ?? 'UNKNOWN' });
    return jsonError(res, 500, 'No fue posible cotizar el envío.');
  }
}

export { QUOTE_LIFETIME_MINUTES };