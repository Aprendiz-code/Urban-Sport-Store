import type { IncomingMessage, ServerResponse } from 'node:http';

const MAX_MESSAGE_LENGTH = 1200;
const MAX_BODY_BYTES = 32_768;
const SESSION_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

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
      if (Buffer.byteLength(body, 'utf8') > MAX_BODY_BYTES) {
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
  const clean = Array.from(value)
    .filter((character) => {
      const code = character.charCodeAt(0);
      return code !== 0 && !(code >= 1 && code <= 8)
        && code !== 11 && code !== 12 && !(code >= 14 && code <= 31);
    })
    .join('')
    .replace(/\r\n|\r/g, '\n');
  return clean
    .replace(/[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}/g, '[correo oculto]')
    .replace(/(?:\+?57)?[ -]?3(?:[0-9][ -]?){9}/g, '[teléfono oculto]')
    .trim();
}

const DEFAULT_ALLOWED_ORIGINS = new Set([
  'https://www.urbansportstore.online',
  'https://urbansportstore.online',
  'http://127.0.0.1:3000',
  'http://127.0.0.1:4173',
  'http://127.0.0.1:5173',
  'http://localhost:3000',
  'http://localhost:4173',
  'http://localhost:5173',
]);

export function isAllowedOrigin(origin: string | undefined, configuredOrigins = process.env.CHAT_PROXY_ALLOWED_ORIGINS) {
  if (!origin) return false;
  if (DEFAULT_ALLOWED_ORIGINS.has(origin)) return true;

  return (configuredOrigins ?? '').split(',').some((value) => {
    const candidate = value.trim();
    if (!candidate) return false;
    try {
      const parsed = new URL(candidate);
      return parsed.protocol === 'https:' && parsed.origin === candidate && candidate === origin;
    } catch {
      return false;
    }
  });
}

function requestHasAllowedOrigin(req: IncomingMessage) {
  const origin = req.headers.origin;
  return isAllowedOrigin(typeof origin === 'string' ? origin : undefined);
}

function getClientKey(req: IncomingMessage) {
  const forwarded = req.headers['x-forwarded-for'];
  if (typeof forwarded === 'string' && forwarded) return forwarded.split(',')[0]!.trim();
  const realIp = req.headers['x-real-ip'];
  if (typeof realIp === 'string' && realIp) return realIp;
  return 'unknown-client';
}

export default async function handler(req: IncomingMessage & { body?: unknown }, res: ServerResponse) {
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return json(res, 405, { ok: false, error: 'Método no permitido.' });
  }
  if (!requestHasAllowedOrigin(req)) return json(res, 403, { ok: false, error: 'Origen no permitido.' });

  let payload: any;
  try {
    payload = req.body && typeof req.body === 'object' ? req.body : JSON.parse(await readBody(req));
  } catch (error) {
    return json(res, error instanceof Error && error.message === 'payload_too_large' ? 413 : 400,
      error instanceof Error && error.message === 'payload_too_large'
        ? { ok: false, error: 'La solicitud es demasiado grande.' }
        : { ok: false, error: 'Solicitud JSON inválida.' });
  }

  const message = sanitizeMessage(payload.chatInput);
  const sessionId = typeof payload.sessionId === 'string' ? payload.sessionId.trim() : '';
  if (payload.action !== 'sendMessage') return json(res, 400, { ok: false, error: 'Acción inválida.' });
  if (!SESSION_PATTERN.test(sessionId)) return json(res, 400, { ok: false, error: 'El identificador de sesión no es válido.' });
  if (!message) return json(res, 400, { ok: false, error: 'Escribe un mensaje válido.' });
  if (message.length > MAX_MESSAGE_LENGTH) return json(res, 413, { ok: false, error: 'El mensaje excede el límite de 1200 caracteres.' });

  const functionUrl = process.env.CHATBOT_FUNCTION_URL;
  const proxyToken = process.env.CHATBOT_PROXY_TOKEN;
  if (!functionUrl || !proxyToken) {
    return json(res, 503, { ok: false, error: 'El asistente virtual no está configurado.' });
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 25_000);
  try {
    const upstream = await fetch(functionUrl, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Origin': 'https://www.urbansportstore.online',
        'X-Urban-Chat-Proxy': proxyToken,
      },
      body: JSON.stringify({
        action: 'sendMessage',
        sessionId,
        sessionToken: typeof payload.sessionToken === 'string' ? payload.sessionToken : undefined,
        chatInput: message,
        turnstileToken: payload.turnstileToken,
        remoteIp: getClientKey(req),
      }),
      signal: controller.signal,
    });

    const payloadOut = await upstream.json() as { ok?: boolean; output?: unknown; sessionToken?: unknown; products?: unknown };
    if (!upstream.ok || payloadOut.ok !== true || typeof payloadOut.output !== 'string') {
      return json(res, upstream.status === 429 ? 429 : upstream.status >= 500 ? 502 : upstream.status,
        { ok: false, error: typeof payloadOut.output === 'string' ? payloadOut.output : 'El asistente no está disponible.' });
    }

    return json(res, 200, {
      ok: true,
      output: payloadOut.output.slice(0, 12_000),
      ...(typeof payloadOut.sessionToken === 'string' ? { sessionToken: payloadOut.sessionToken } : {}),
      ...(Array.isArray(payloadOut.products) ? { products: payloadOut.products } : {}),
    });
  } catch (error) {
    const timedOut = error instanceof Error && (error.name === 'AbortError' || error.name === 'TimeoutError');
    return json(res, timedOut ? 504 : 502, { ok: false, error: timedOut
      ? 'La respuesta tardó demasiado.'
      : 'No fue posible contactar el asistente.' });
  } finally {
    clearTimeout(timeout);
  }
}
