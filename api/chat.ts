import type { IncomingMessage, ServerResponse } from 'node:http';

const MAX_MESSAGE_LENGTH = 1200;
const SESSION_PATTERN = /^[a-zA-Z0-9-]{16,80}$/;
const recentRequests = new Map<string, number>();
const globalRequests = new Map<string, number>();
const clientRequests = new Map<string, { count: number; resetAt: number }>();

function json(res: ServerResponse, status: number, body: Record<string, unknown>) {
  res.statusCode = status;
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.end(JSON.stringify(body));
}

function readBody(req: IncomingMessage): Promise<string> {
  return new Promise((resolve, reject) => {
    let body = '';
    req.on('data', (chunk) => {
      body += chunk;
      if (Buffer.byteLength(body, 'utf8') > 32_768) {
        reject(new Error('payload_too_large'));
        req.destroy();
      }
    });
    req.on('end', () => resolve(body));
    req.on('error', reject);
  });
}

function sanitizeMessage(value: unknown) {
  if (typeof value !== 'string') return '';
  return value.replace(/\u0000/g, '').replace(/\r\n|\r/g, '\n').replace(/[\u0001-\u0008\u000B\u000C\u000E-\u001F]/g, '').trim();
}

function getClientKey(req: IncomingMessage) {
  const forwarded = req.headers['x-forwarded-for'];
  if (typeof forwarded === 'string' && forwarded) return forwarded.split(',')[0]!.trim();
  const realIp = req.headers['x-real-ip'];
  if (typeof realIp === 'string' && realIp) return realIp;
  return 'unknown-client';
}

function isAllowedOrigin(req: IncomingMessage) {
  const origin = req.headers.origin;
  if (!origin) return true;
  const allowed = new Set((process.env.CHAT_ALLOWED_ORIGINS ?? '')
    .split(',')
    .map((value) => value.trim())
    .filter(Boolean));
  return allowed.has(origin);
}

function checkRateLimit(req: IncomingMessage) {
  const now = Date.now();
  const windowMs = 60_000;
  const key = getClientKey(req);
  const current = clientRequests.get(key);
  if (!current || current.resetAt <= now) {
    clientRequests.set(key, { count: 1, resetAt: now + windowMs });
  } else if (current.count >= 20) {
    return false;
  } else {
    current.count += 1;
  }

  for (const [requestKey, expiresAt] of recentRequests) {
    if (expiresAt <= now) recentRequests.delete(requestKey);
  }
  let globalCount = 0;
  for (const [requestKey, expiresAt] of globalRequests) {
    if (expiresAt <= now) globalRequests.delete(requestKey);
  }
  for (const expiresAt of globalRequests.values()) {
    if (expiresAt > now) globalCount += 1;
  }
  if (globalCount >= 100) return false;
  globalRequests.set(`${key}:${now}:${Math.random()}`, now + windowMs);
  return true;
}

async function verifyTurnstile(req: IncomingMessage, token: unknown) {
  const secret = process.env.TURNSTILE_SECRET_KEY;
  if (!secret) return;
  if (typeof token !== 'string' || token.length < 20) {
    throw Object.assign(new Error('turnstile_required'), { status: 403 });
  }
  const remoteIp = getClientKey(req);
  const response = await fetch('https://challenges.cloudflare.com/turnstile/v0/siteverify', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ secret, response: token, ...(remoteIp !== 'unknown-client' ? { remoteip: remoteIp } : {}) }),
    signal: AbortSignal.timeout(5000),
  });
  const result = await response.json() as { success?: boolean };
  if (!result.success) throw Object.assign(new Error('turnstile_failed'), { status: 403 });
}

export default async function handler(req: IncomingMessage & { body?: unknown }, res: ServerResponse) {
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return json(res, 405, { ok: false, error: 'Método no permitido.' });
  }
  if (!isAllowedOrigin(req)) {
    return json(res, 403, { ok: false, error: 'Origen no permitido.' });
  }
  if (!checkRateLimit(req)) {
    res.setHeader('Retry-After', '60');
    return json(res, 429, { ok: false, error: 'Demasiadas solicitudes. Intenta nuevamente en un momento.' });
  }

  let payload: any;
  try {
    payload = req.body && typeof req.body === 'object' ? req.body : JSON.parse(await readBody(req));
  } catch (error) {
    if (error instanceof Error && error.message === 'payload_too_large') {
      return json(res, 413, { ok: false, error: 'La solicitud es demasiado grande.' });
    }
    return json(res, 400, { ok: false, error: 'Solicitud JSON inválida.' });
  }

  const message = sanitizeMessage(payload.chatInput);
  const sessionId = typeof payload.sessionId === 'string' ? payload.sessionId.trim() : '';
  const idempotencyKey = typeof payload.idempotencyKey === 'string' ? payload.idempotencyKey.trim().slice(0, 128) : '';

  if (payload.action !== 'sendMessage') {
    return json(res, 400, { ok: false, error: 'Acción inválida.' });
  }
  if (!SESSION_PATTERN.test(sessionId)) {
    return json(res, 400, { ok: false, error: 'El identificador de sesión no es válido.' });
  }
  if (!message) {
    return json(res, 400, { ok: false, error: 'Escribe un mensaje válido.' });
  }
  if (message.length > MAX_MESSAGE_LENGTH) {
    return json(res, 413, { ok: false, error: 'El mensaje excede el límite de 1200 caracteres.' });
  }

  try {
    await verifyTurnstile(req, payload.turnstileToken);
  } catch (error) {
    return json(res, error instanceof Error && 'status' in error ? 403 : 503, { ok: false, error: 'No fue posible verificar la protección contra automatización.' });
  }

  if (idempotencyKey) {
    const duplicate = recentRequests.get(`duplicate:${sessionId}:${idempotencyKey}`);
    if (duplicate && duplicate > Date.now()) {
      return json(res, 409, { ok: false, error: 'Esta solicitud ya fue enviada.' });
    }
  }

  const url = process.env.CHATBOT_EDGE_URL;
  const proxyToken = process.env.CHATBOT_PROXY_TOKEN;
  if (!url || !proxyToken) {
    return json(res, 503, { ok: false, error: 'El asistente virtual no está configurado.' });
  }
  let edgeUrl: URL;
  try {
    edgeUrl = new URL(url);
  } catch {
    return json(res, 503, { ok: false, error: 'El asistente virtual no está configurado.' });
  }
  if (edgeUrl.protocol !== 'https:'
    || edgeUrl.hostname !== 'iimhnkwbbpqidlzvrnaa.supabase.co'
    || edgeUrl.pathname !== '/functions/v1/chat'
    || edgeUrl.search
    || edgeUrl.hash) {
    return json(res, 503, { ok: false, error: 'El asistente virtual no está configurado.' });
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 30_000);
  try {
    const upstream = await fetch(edgeUrl, {
      method: 'POST',
      headers: {
        'x-chatbot-proxy-token': proxyToken,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        action: 'message',
        sessionId,
        message,
        ip: getClientKey(req),
      }),
      signal: controller.signal,
    });

    if (!upstream.ok) {
      if (upstream.status === 429) {
        return json(res, 429, { ok: false, error: 'Demasiadas solicitudes. Intenta nuevamente en un momento.' });
      }
      return json(res, 502, { ok: false, error: 'El asistente no está disponible en este momento.' });
    }
    const payloadOut = await upstream.json() as { reply?: unknown };
    if (typeof payloadOut.reply !== 'string' || !payloadOut.reply.trim()) {
      return json(res, 502, { ok: false, error: 'El asistente no pudo generar una respuesta.' });
    }

    if (idempotencyKey) {
      recentRequests.set(`duplicate:${sessionId}:${idempotencyKey}`, Date.now() + 5 * 60_000);
    }
    return json(res, 200, { ok: true, output: payloadOut.reply.slice(0, 12_000) });
  } catch (error) {
    const timedOut = error instanceof Error && (error.name === 'AbortError' || error.name === 'TimeoutError');
    return json(res, timedOut ? 504 : 502, { ok: false, error: timedOut ? 'La respuesta tardó demasiado.' : 'No fue posible contactar el asistente.' });
  } finally {
    clearTimeout(timeout);
  }
}
