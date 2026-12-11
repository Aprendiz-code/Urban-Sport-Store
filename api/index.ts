import http from 'node:http';
import { mergeRouteIdQuery, type RequestQuery } from '../lib/api-helpers/route-query.ts';

type RoutedRequest = http.IncomingMessage & { query?: RequestQuery };

const CORS_ORIGINS = new Set([
  'http://localhost:3000',
  'http://127.0.0.1:3000',
  'http://localhost:5173',
  'http://127.0.0.1:5173',
  'http://localhost:4173',
  'http://127.0.0.1:4173',
]);

function applyCors(req: any, res: any) {
  const origin = typeof req.headers.origin === 'string' ? req.headers.origin : '';
  if (origin && CORS_ORIGINS.has(origin)) {
    res.setHeader('Access-Control-Allow-Origin', origin);
  } else if (!origin) {
    res.setHeader('Access-Control-Allow-Origin', 'http://127.0.0.1:5173');
  }

  res.setHeader('Access-Control-Allow-Methods', 'GET,POST,PATCH,DELETE,OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization, Accept, Idempotency-Key');
  res.setHeader('Access-Control-Allow-Credentials', 'true');
}

function jsonError(res: any, status: number, message: string) {
  res.statusCode = status;
  res.setHeader('Content-Type', 'application/json');
  res.end(JSON.stringify({ ok: false, error: { code: status, message } }));
}

async function resolveRoute(req: RoutedRequest, res: http.ServerResponse) {
  const url = new URL(req.url ?? '/', 'http://127.0.0.1:3000');
  const pathname = url.pathname.replace(/\/+$/, '') || '/';
  req.query ??= {};
  for (const [key, value] of url.searchParams.entries()) {
    (req.query as Record<string, string | string[]>)[key] = value;
  }

  const handlers: Record<string, () => Promise<{ default: (req: http.IncomingMessage, res: http.ServerResponse) => Promise<unknown> | unknown }>> = {
    '/api/health': () => import('./health.ts'),
    '/api/chat': () => import('./chat.ts'),
    '/api/categories': () => import('./categories.ts'),
    '/api/products': () => import('./products.ts'),
    '/api/home': () => import('./home.ts'),
    '/api/newsletter': () => import('./newsletter.ts'),
    '/api/cookie-consent': () => import('./cookie-consent.ts'),
    '/api/orders': () => import('./orders.ts'),
    '/api/shipping/destinations': () => import('./shipping/destinations.ts'),
    '/api/shipping/estimate': () => import('./shipping/estimate.ts'),
    '/api/shipping/quotes': () => import('./shipping/quotes.ts'),
    '/api/shipping/rates': () => import('./shipping/rates.ts'),
    '/api/webhooks/wompi': () => import('./webhooks/wompi.ts'),
    '/api/admin/categories': () => import('./admin/categories/index.ts'),
    '/api/admin/home-content': () => import('./admin/home-content.ts'),
    '/api/admin/dashboard': () => import('./admin/dashboard.ts'),
    '/api/admin/audit': () => import('./admin/audit.ts'),
    '/api/admin/products': () => import('./admin/products/index.ts'),
    '/api/admin/product-images': () => import('./admin/products/index.ts'),
  };

  const directHandler = handlers[pathname];
  if (directHandler) {
    const module = await directHandler();
    return module.default(req, res);
  }

  const orderCancelMatch = pathname.match(/^\/api\/orders\/([^/]+)\/cancel$/);
  if (orderCancelMatch) {
    const module = await import('./orders/[id]/cancel.ts');
    req.query = mergeRouteIdQuery(req.query, orderCancelMatch[1]);
    return module.default(req, res);
  }

  const orderRequoteMatch = pathname.match(/^\/api\/orders\/([^/]+)\/requote$/);
  if (orderRequoteMatch) {
    const module = await import('./orders/[id].ts');
    req.query = { ...(req.query ?? {}), id: orderRequoteMatch[1], action: 'requote' };
    return module.default(req, res);
  }

  const paymentStatusMatch = pathname.match(/^\/api\/orders\/([^/]+)\/payment-status$/);
  if (paymentStatusMatch) {
    const module = await import('./orders/[id].ts');
    req.query = { ...(req.query ?? {}), id: paymentStatusMatch[1], action: 'payment-status' };
    return module.default(req, res);
  }

  const paymentSessionMatch = pathname.match(/^\/api\/orders\/([^/]+)\/payment-session$/);
  if (paymentSessionMatch) {
    if (req.method !== 'POST') {
      return jsonError(res, 405, 'Método no permitido.');
    }

    const module = await import('./orders/[id].ts');
    req.query = { ...(req.query ?? {}), id: paymentSessionMatch[1], action: 'payment-session' };
    return module.default(req, res);
  }

  const orderMatch = pathname.match(/^\/api\/orders\/([^/]+)$/);
  if (orderMatch) {
    const module = await import('./orders/[id].ts');
    req.query = mergeRouteIdQuery(req.query, orderMatch[1]);
    return module.default(req, res);
  }

  const adminCategoryMatch = pathname.match(/^\/api\/admin\/categories\/(.+)$/);
  if (adminCategoryMatch) {
    const module = await import('./admin/categories/[categoryId].ts');
    return module.default(req, res);
  }

  const adminProductMatch = pathname.match(/^\/api\/admin\/products\/(.+)$/);
  if (adminProductMatch) {
    const module = await import('./admin/products/[productId].ts');
    return module.default(req, res);
  }

  if (pathname === '/api') {
    return (await import('./health.ts')).default(req, res);
  }

  return jsonError(res, 404, 'Route not found.');
}

export default async function handler(req: any, res: any) {
  applyCors(req, res);

  if (req.method === 'OPTIONS') {
    res.statusCode = 204;
    res.end();
    return;
  }

  try {
    await resolveRoute(req as RoutedRequest, res);
  } catch (error) {
    const secrets = [
      process.env.SUPABASE_SERVICE_ROLE_KEY,
      process.env.SUPABASE_ANON_KEY,
      process.env.STAGING_TEST_USER_ACCESS_TOKEN,
    ].filter((value): value is string => Boolean(value));
    const redact = (value: string) => secrets.reduce(
      (sanitized, secret) => sanitized.replaceAll(secret, '[REDACTED]'),
      value.replace(/eyJ[A-Za-z0-9._-]+|sb_secret_\S+|sb_publishable_\S+/g, '[REDACTED]'),
    );
    const details = error instanceof Error
      ? { name: error.name, message: error.message, stack: error.stack ?? '' }
      : { name: typeof error, message: String(error), stack: '' };
    console.error('Unhandled API request error.', {
      name: redact(details.name),
      message: redact(details.message),
      stack: redact(details.stack),
    });
    jsonError(res, 500, 'Internal server error');
  }
}

if (!process.env.VERCEL) {
  const server = http.createServer(async (req, res) => {
    await handler(req, res);
  });

  const port = Number(process.env.PORT ?? 3000);
  server.listen(port, '127.0.0.1', () => {
    console.log(`Local API running at http://127.0.0.1:${port}`);
  });
}
