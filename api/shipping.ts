import { jsonError } from '../lib/api-helpers/response.ts';

const shippingHandlers: Record<string, () => Promise<{
  default: (req: any, res: any) => unknown;
}>> = {
  destinations: () => import('../lib/api-helpers/shipping/destinations.ts'),
  estimate: () => import('../lib/api-helpers/shipping/estimate.ts'),
  quotes: () => import('../lib/api-helpers/shipping/quotes.ts'),
  rates: () => import('../lib/api-helpers/shipping/rates.ts'),
};

export default async function handler(req: any, res: any) {
  const resource = req.query?.resource;
  if (typeof resource !== 'string' || !Object.hasOwn(shippingHandlers, resource)) {
    return jsonError(res, 404, 'Recurso de envío no encontrado.');
  }

  const module = await shippingHandlers[resource]();
  return module.default(req, res);
}