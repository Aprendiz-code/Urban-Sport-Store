import type { IncomingMessage, ServerResponse } from 'node:http';
import { ApiError, jsonError, jsonResponse } from '../lib/api-helpers/response.ts';
import { supabaseAdmin } from '../lib/api-helpers/supabase.ts';

const WINDOW_MS = 60_000;
const MAX_REQUESTS_PER_WINDOW = 20;
const MAX_BODY_BYTES = 16_384;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const ACTIONS = new Set(['accept_all', 'reject_all', 'configure', 'withdraw']);
const ALLOWED_ORIGINS = new Set([
  'https://www.urbansportstore.online',
  'https://urbansportstore.online',
  'http://127.0.0.1:3000',
  'http://127.0.0.1:4173',
  'http://127.0.0.1:5173',
  'http://localhost:3000',
  'http://localhost:4173',
  'http://localhost:5173',
]);

if (process.env.VERCEL_ENV !== 'production') {
  const extraOrigin = process.env.COOKIE_CONSENT_EXTRA_ORIGIN?.trim();
  if (extraOrigin) {
    try {
      const parsed = new URL(extraOrigin);
      if (parsed.origin === extraOrigin && (parsed.protocol === 'https:' || parsed.protocol === 'http:')) {
        ALLOWED_ORIGINS.add(parsed.origin);
      }
    } catch {
      // Ignore invalid extra origins.
    }
  }
}

const requestsByIp = new Map<string, { count: number; resetAt: number }>();

function readJsonBody(req: IncomingMessage): Promise<unknown> {
  return new Promise((resolve, reject) => {
    let body = '';
    req.on('data', (chunk: Buffer | string) => {
      body += chunk.toString();
      if (Buffer.byteLength(body, 'utf8') > MAX_BODY_BYTES) {
        reject(new ApiError(413, 'La solicitud es demasiado grande.'));
      }
    });
    req.on('end', () => {
      try {
        resolve(JSON.parse(body || '{}'));
      } catch {
        reject(new ApiError(400, 'El cuerpo de la solicitud no es válido.'));
      }
    });
    req.on('error', () => reject(new ApiError(400, 'No fue posible leer la solicitud.')));
  });
}

function getClientIp(req: IncomingMessage): string {
  const forwarded = req.headers['x-forwarded-for'];
  if (typeof forwarded === 'string' && forwarded) return forwarded.split(',')[0].trim();
  const realIp = req.headers['x-real-ip'];
  if (typeof realIp === 'string' && realIp) return realIp;
  return 'unknown-client';
}

function checkRateLimit(req: IncomingMessage): boolean {
  const now = Date.now();
  const ip = getClientIp(req);
  const current = requestsByIp.get(ip);

  if (!current || current.resetAt <= now) {
    requestsByIp.set(ip, { count: 1, resetAt: now + WINDOW_MS });
  } else if (current.count >= MAX_REQUESTS_PER_WINDOW) {
    return false;
  } else {
    current.count += 1;
  }

  for (const [key, value] of requestsByIp) {
    if (value.resetAt <= now) requestsByIp.delete(key);
  }
  return true;
}

function isAllowedOrigin(req: IncomingMessage): boolean {
  const origin = req.headers.origin;
  return typeof origin !== 'string' || ALLOWED_ORIGINS.has(origin);
}

export default async function handler(req: IncomingMessage, res: ServerResponse) {
  res.setHeader('Cache-Control', 'no-store');

  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return jsonError(res, 405, 'Método no permitido.');
  }
  if (!isAllowedOrigin(req)) return jsonError(res, 403, 'Origen no permitido.');
  if (!checkRateLimit(req)) {
    res.setHeader('Retry-After', '60');
    return jsonError(res, 429, 'Demasiadas solicitudes. Intenta nuevamente en un momento.');
  }

  try {
    const body = await readJsonBody(req);
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      throw new ApiError(400, 'El cuerpo de la solicitud no es válido.');
    }

    const payload = body as Record<string, unknown>;
    const anonymousId = typeof payload.anonymousId === 'string' ? payload.anonymousId.trim() : '';
    const analyticsConsent = payload.analyticsConsent;
    const marketingConsent = payload.marketingConsent;
    const noticeVersion = typeof payload.noticeVersion === 'string' ? payload.noticeVersion.trim() : '';
    const action = typeof payload.action === 'string' ? payload.action : '';

    if (!UUID_PATTERN.test(anonymousId)) throw new ApiError(400, 'anonymousId no es válido.');
    if (typeof analyticsConsent !== 'boolean') throw new ApiError(400, 'analyticsConsent no es válido.');
    if (typeof marketingConsent !== 'boolean') throw new ApiError(400, 'marketingConsent no es válido.');
    if (!/^\d{1,20}$/.test(noticeVersion)) throw new ApiError(400, 'noticeVersion no es válida.');
    if (!ACTIONS.has(action)) throw new ApiError(400, 'action no es válida.');

    if (action === 'accept_all' && (!analyticsConsent || !marketingConsent)) {
      throw new ApiError(400, 'accept_all requiere ambos permisos activos.');
    }
    if (action === 'reject_all' && (analyticsConsent || marketingConsent)) {
      throw new ApiError(400, 'reject_all requiere ambos permisos desactivados.');
    }
    if (action === 'withdraw' && analyticsConsent && marketingConsent) {
      throw new ApiError(400, 'withdraw requiere al menos un permiso retirado.');
    }

    if (!supabaseAdmin) throw new ApiError(503, 'El registro de consentimiento no está disponible temporalmente.');

    const { error } = await supabaseAdmin.from('cookie_consent_records').insert({
      anonymous_id: anonymousId,
      analytics_consent: analyticsConsent,
      marketing_consent: marketingConsent,
      notice_version: noticeVersion,
      action,
    });

    if (error) {
      console.error('Cookie consent record insert failed:', error.code ?? 'unknown');
      throw new ApiError(500, 'No fue posible registrar el consentimiento.');
    }

    return jsonResponse(res, { ok: true }, 201);
  } catch (error) {
    if (error instanceof ApiError) return jsonError(res, error.status, error.message);
    return jsonError(res, 500, 'No fue posible registrar el consentimiento.');
  }
}
