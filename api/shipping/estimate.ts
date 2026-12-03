import { ApiError, jsonError, jsonResponse } from '../../lib/api-helpers/response.ts';
import { calculateTariffQuote, ShippingTariffError } from '../../lib/server/shipping-tariff-service.ts';
import { shippingEstimateRequestSchema } from '../../src/lib/commerce-validation.ts';

async function parseBody(req: any): Promise<unknown> {
  if (req.body !== undefined) {
    if (typeof req.body !== 'string') return req.body;
    try { return JSON.parse(req.body); } catch { throw new ApiError(400, 'El cuerpo JSON no es válido.'); }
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
  if (req.method !== 'POST') return jsonError(res, 405, 'Método no permitido.');
  try {
    const validated = shippingEstimateRequestSchema.safeParse(await parseBody(req));
    if (!validated.success) return jsonError(res, 400, validated.error.issues[0]?.message ?? 'La solicitud de cotización no es válida.');
    const result = await calculateTariffQuote(validated.data);
    if (result.calculation.requiereAsesor) {
      return jsonResponse(res, {
        ok: true,
        data: { requiresAdvisor: true, message: 'Consulta con un asesor para confirmar la cobertura y el valor del envío.', estimate: null },
      });
    }
    return jsonResponse(res, {
      ok: true,
      data: {
        requiresAdvisor: false,
        estimate: {
          provider: 'coordinadora',
          calculatedBy: 'urban_sport_store',
          currency: 'COP',
          amountCop: result.calculation.total,
          subtotalCop: result.subtotalCop,
          coverage: { covered: true, originCode: result.originCode, destinationCode: result.destination.code },
          zone: result.calculation.zona,
          billableWeightKg: result.calculation.pesoFacturable,
          baseRateCop: result.calculation.tarifaBase,
          insuranceCop: result.calculation.seguro,
          estimatedDelivery: result.estimatedDelivery,
          destination: result.destination,
          breakdown: result.calculation.desglose,
          ...(result.calculation.advertencia ? { warning: result.calculation.advertencia } : {}),
        },
      },
    });
  } catch (error: any) {
    if (error instanceof ApiError || error instanceof ShippingTariffError) return jsonError(res, error.status, error.message);
    console.error('[Shipping Estimate] Unexpected failure', { code: error?.code ?? 'UNKNOWN' });
    return jsonError(res, 500, 'No fue posible calcular el envío. Intenta de nuevo.');
  }
}