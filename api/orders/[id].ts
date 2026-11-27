import { jsonError, jsonResponse } from '../../lib/api-helpers/response.ts';
import { supabaseAdmin } from '../../lib/api-helpers/supabase.ts';
import {
  handleOrderRequote,
  handlePaymentSession,
  handleWompiPaymentReturn,
} from '../../lib/api-helpers/order-actions.ts';
import {
  getWompiPaymentSessionsEnabled,
  validateWompiPaymentConfiguration,
} from '../../lib/api-helpers/runtime-config.ts';
import {
  authenticateOrderRequest,
  createUserOrderClient,
  isOrderReadModelValid,
  ORDER_SELECT,
  respondWithOrderError,
  serializeOrder,
} from '../orders.js';

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

if (getWompiPaymentSessionsEnabled()) validateWompiPaymentConfiguration();

export default async function handler(req: any, res: any) {
  const action = req.query?.action;
  if (action === 'payment-session') {
    return handlePaymentSession(req, res);
  }
  if (action === 'payment-status') {
    return handleWompiPaymentReturn(req, res);
  }
  if (action === 'requote') {
    return handleOrderRequote(req, res);
  }
  if ((action === 'cancel' && req.method !== 'POST') || (action !== 'cancel' && req.method !== 'GET')) {
    return jsonError(res, 405, 'Método no permitido.');
  }
  const user = await authenticateOrderRequest(req, res);
  if (!user) return;

  const orderId = req.query?.id;
  if (typeof orderId !== 'string' || !uuidPattern.test(orderId)) {
    return jsonError(res, 400, 'El identificador del pedido no es válido.');
  }

  if (action === 'cancel') {
    if (!supabaseAdmin) {
      return jsonError(res, 503, 'El servicio de pedidos no está disponible.');
    }

    const { data: order, error: readError } = await supabaseAdmin
      .from('orders')
      .select('id,user_id,status')
      .eq('id', orderId)
      .maybeSingle();

    if (readError) {
      return respondWithOrderError(res, 'Read order before cancellation failed', readError);
    }
    if (!order || order.user_id !== user.id) {
      return jsonError(res, 404, 'Pedido no encontrado.');
    }
    if (order.status !== 'pending_payment') {
      return jsonError(res, 409, 'El pedido ya no está pendiente y no puede cancelarse.');
    }

    const { data, error } = await supabaseAdmin.rpc('cancel_pending_order', {
      p_order_id: orderId,
    });
    if (error) {
      return respondWithOrderError(res, 'Cancel pending order failed', error);
    }
    if (!data || typeof data !== 'object' || (data as any).status !== 'cancelled') {
      console.error('Pending order cancellation RPC returned an unexpected result.');
      return jsonError(res, 500, 'No se confirmó la cancelación del pedido.');
    }

    return jsonResponse(res, {
      ok: true,
      data: { order: { id: orderId, status: 'cancelled' } },
    });
  }

  const userClient = createUserOrderClient(user.token);
  if (!userClient) return jsonError(res, 503, 'El servicio de pedidos no está disponible.');

  const { data, error } = await userClient
    .from('orders')
    .select(ORDER_SELECT)
    .eq('id', orderId)
    .maybeSingle();

  if (error) {
    return respondWithOrderError(res, 'Read own order failed', error);
  }
  if (!data) {
    return jsonError(res, 404, 'Pedido no encontrado.');
  }
  if (!isOrderReadModelValid(data)) {
    console.error('Order read model is missing the required internal pending payment or reservation expiry.');
    return jsonError(res, 500, 'El pedido está incompleto. Contacta al soporte antes de continuar.');
  }

  return jsonResponse(res, { ok: true, data: { order: serializeOrder(data) } });
}
