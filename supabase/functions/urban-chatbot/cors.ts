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

function isAllowedOrigin(origin: string, configuredOrigins: string): boolean {
  if (DEFAULT_ALLOWED_ORIGINS.has(origin)) return true;

  return configuredOrigins.split(',').some((value) => {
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

export function chatCorsHeaders(origin: string | null, configuredOrigins = ''): Headers {
  const headers = new Headers({
    'Access-Control-Allow-Headers': 'Content-Type,X-Urban-Chat-Proxy',
    'Access-Control-Allow-Methods': 'POST,OPTIONS',
    'Vary': 'Origin',
  });
  if (origin && isAllowedOrigin(origin, configuredOrigins)) {
    headers.set('Access-Control-Allow-Origin', origin);
  }
  return headers;
}