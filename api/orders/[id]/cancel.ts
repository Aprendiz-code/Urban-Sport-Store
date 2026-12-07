import { jsonError, jsonResponse } from '../../../lib/api-helpers/response.ts';
import {
  authenticateOrderRequest,
} from '../../orders.js';
import { handleOrderCancellation } from '../../../lib/api-helpers/order-actions.ts';

const orderUuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export default async function handler(req: any, res: any) {
  if (req.method !== 'POST') {
    return jsonError(res, 405, 'Método no permitido.');
  }

  const user = await authenticateOrderRequest(req, res);
  if (!user) return;
  const orderId = req.query?.id;
  if (typeof orderId !== 'string' || !orderUuidPattern.test(orderId)) {
    return jsonError(res, 400, 'El identificador del pedido no es válido.');
  }

  return handleOrderCancellation(res, user.id, orderId);
}
