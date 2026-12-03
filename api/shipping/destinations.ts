import { jsonError, jsonResponse } from '../../lib/api-helpers/response.ts';
import { listDaneShippingDestinations } from '../../lib/server/dane-divipola.ts';

export default async function handler(req: any, res: any) {
  if (req.method !== 'GET') return jsonError(res, 405, 'Método no permitido.');
  try {
    const destinations = await listDaneShippingDestinations();
    res.setHeader('Cache-Control', 'public, s-maxage=86400, stale-while-revalidate=604800');
    return jsonResponse(res, {
      ok: true,
      data: {
        destinations: [...destinations.values()].sort((left, right) => (
          left.department.localeCompare(right.department, 'es')
          || left.municipality.localeCompare(right.municipality, 'es')
          || left.code.localeCompare(right.code)
        )),
      },
    });
  } catch (error: any) {
    console.error('[Shipping Destinations] DIVIPOLA lookup failed', { message: error?.message ?? 'UNKNOWN' });
    return jsonError(res, 503, 'No fue posible cargar los municipios de Colombia. Intenta de nuevo.');
  }
}