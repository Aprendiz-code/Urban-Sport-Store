import { timingSafeEqual } from 'node:crypto';
import { jsonError, jsonResponse } from '../../lib/api-helpers/response.ts';
import { reconcilePendingWompiAttempt } from '../../lib/api-helpers/wompi-reconciliation.ts';

function compareSecret(provided: unknown, expected: string | undefined): boolean {
  if (typeof provided !== 'string' || !expected) return false;
  const a = Buffer.from(provided);
  const b = Buffer.from(expected);
  return a.length === b.length && timingSafeEqual(a, b);
}

export default async function handler(req: any, res: any) {
  if (req.method !== 'POST') return jsonError(res, 405, 'Método no permitido.');

  const secret = process.env.WOMPI_RECONCILIATION_SECRET;
  if (!compareSecret(req.headers?.['x-wompi-reconcile-secret'], secret)) {
    console.warn('wompi_reconciliation', { reason: 'unauthorized' });
    return jsonError(res, 401, 'No autorizado.');
  }

  let body: unknown = req.body;
  if (req.body === undefined && typeof req?.[Symbol.asyncIterator] === 'function') {
    const chunks: Buffer[] = [];
    let size = 0;
    for await (const chunk of req) {
      const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      size += buffer.byteLength;
      if (size > 4096) return jsonError(res, 413, 'Solicitud demasiado grande.');
      chunks.push(buffer);
    }
    body = chunks.length ? Buffer.concat(chunks).toString('utf8') : '{}';
  }
  if (typeof body === 'string') {
    if (Buffer.byteLength(body, 'utf8') > 4096) return jsonError(res, 413, 'Solicitud demasiado grande.');
    try {
      body = JSON.parse(body);
    } catch {
      body = null;
    }
  }

  const input = body && typeof body === 'object'
    ? body as Record<string, unknown>
    : {};
  const allowedKeys = new Set(['attemptId', 'orderId', 'providerSessionId', 'transactionId']);
  if (Object.keys(input).some((key) => !allowedKeys.has(key))) {
    return jsonError(res, 400, 'Campos no permitidos.');
  }
  const result = await reconcilePendingWompiAttempt({
    attemptId: typeof input.attemptId === 'string' ? input.attemptId : undefined,
    orderId: typeof input.orderId === 'string' ? input.orderId : undefined,
    providerSessionId: typeof input.providerSessionId === 'string' ? input.providerSessionId : undefined,
    transactionId: typeof input.transactionId === 'string' ? input.transactionId : undefined,
  });

  console.info('wompi_reconciliation', {
    payment_attempt_id: result.paymentAttemptId,
    order_id: result.orderId,
    provider_session_id: result.providerSessionId,
    transaction_id: result.transactionId,
    final_status: result.status,
    reason: result.reason,
  });

  return jsonResponse(res, { ok: true, reconciliation: result });
}
