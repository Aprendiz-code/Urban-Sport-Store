import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import handler, { isAllowedOrigin } from '../chat.js';
import { chatCorsHeaders } from '../../supabase/functions/urban-chatbot/cors.js';

function createResponse() {
  return {
    statusCode: 0,
    headers: {} as Record<string, string>,
    body: '',
    setHeader(name: string, value: string) {
      this.headers[name.toLowerCase()] = value;
    },
    end(body: string) {
      this.body = body;
    },
  };
}

async function callChat(body: unknown, origin = 'https://www.urbansportstore.online') {
  const request = {
    method: 'POST',
    headers: { origin },
    body,
  };
  const response = createResponse();
  await handler(request as never, response as never);
  return response;
}

describe('POST /api/chat', () => {
  beforeEach(() => {
    vi.stubEnv('CHATBOT_FUNCTION_URL', 'https://example.supabase.co/functions/v1/urban-chatbot');
    vi.stubEnv('CHATBOT_PROXY_TOKEN', 'test-only-proxy-token');
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
  });

  it('forwards the serverless payload and returns the signed session token', async () => {
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(new Response(JSON.stringify({ ok: true, output: 'Hola, puedo ayudarte.', sessionToken: 'signed-session-token', products: [] }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      }));
    vi.stubGlobal('fetch', fetchMock);

    const sessionId = '9c7e2b5a-4d31-4a6f-8c20-1b5d3a8e7f42';
    const response = await callChat({
      action: 'sendMessage',
      sessionId,
      chatInput: 'Hola',
      turnstileToken: 'turnstile-test-token-123456',
    });

    expect(response.statusCode).toBe(200);
    expect(JSON.parse(response.body)).toEqual({
      ok: true,
      output: 'Hola, puedo ayudarte.',
      sessionToken: 'signed-session-token',
      products: [],
    });

    const upstreamCall = fetchMock.mock.calls[0] as [string, { headers: Record<string, string>; body: string }];
    expect(upstreamCall[0]).toBe('https://example.supabase.co/functions/v1/urban-chatbot');
    expect(upstreamCall[1].method).toBe('POST');
    expect(upstreamCall[1].headers).toMatchObject({
      'Content-Type': 'application/json',
      'X-Urban-Chat-Proxy': 'test-only-proxy-token',
    });
    expect(JSON.parse(upstreamCall[1].body as string)).toMatchObject({
      action: 'sendMessage',
      sessionId,
      chatInput: 'Hola',
    });
  });

  it('fails closed when the serverless function is not configured', async () => {
    vi.unstubAllEnvs();

    const response = await callChat({
      action: 'sendMessage',
      sessionId: '9c7e2b5a-4d31-4a6f-8c20-1b5d3a8e7f42',
      chatInput: 'Hola',
      turnstileToken: 'turnstile-test-token-123456',
    });

    expect(response.statusCode).toBe(503);
  });

  it('rejects disallowed origins', async () => {
    const response = await callChat({
      action: 'sendMessage',
      sessionId: '9c7e2b5a-4d31-4a6f-8c20-1b5d3a8e7f42',
      chatInput: 'Hola',
      turnstileToken: 'turnstile-test-token-123456',
    }, 'https://malicious.example');
    expect(response.statusCode).toBe(403);
  });

  it('allows the official storefront origin', () => {
    expect(isAllowedOrigin('https://www.urbansportstore.online')).toBe(true);
  });

  it('allows an exact configured Vercel Preview origin', () => {
    vi.stubEnv('CHAT_PROXY_ALLOWED_ORIGINS', 'https://urban-sport-store-preview.vercel.app');

    expect(isAllowedOrigin('https://urban-sport-store-preview.vercel.app')).toBe(true);
  });

  it('rejects an external origin and a deceptive Vercel suffix', () => {
    vi.stubEnv('CHAT_PROXY_ALLOWED_ORIGINS', 'https://urban-sport-store-preview.vercel.app');

    expect(isAllowedOrigin('https://attacker.example')).toBe(false);
    expect(isAllowedOrigin('https://evil-vercel.app.example.com')).toBe(false);
  });

  it('reflects only allowed exact origins in Edge preflight headers', () => {
    const previewOrigin = 'https://urban-sport-store-preview.vercel.app';
    const allowed = chatCorsHeaders(previewOrigin, previewOrigin);
    const rejected = chatCorsHeaders('https://evil-vercel.app.example.com', previewOrigin);

    expect(allowed.get('Access-Control-Allow-Origin')).toBe(previewOrigin);
    expect(allowed.get('Access-Control-Allow-Origin')).not.toBe('*');
    expect(rejected.get('Access-Control-Allow-Origin')).toBeNull();
  });

  it('rejects missing Turnstile tokens at the Edge function', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify({ ok: false, output: 'No fue posible verificar la protección contra automatización.' }), {
      status: 403,
      headers: { 'Content-Type': 'application/json' },
    })));
    const response = await callChat({
      action: 'sendMessage',
      sessionId: '9c7e2b5a-4d31-4a6f-8c20-1b5d3a8e7f42',
      chatInput: 'Hola',
    });
    expect(response.statusCode).toBe(403);
  });

  it('rejects invalid Turnstile verification at the Edge function', async () => {
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify({ ok: false, output: 'No fue posible verificar la protección contra automatización.' }), {
      status: 403,
      headers: { 'Content-Type': 'application/json' },
    })));
    const response = await callChat({
      action: 'sendMessage',
      sessionId: '9c7e2b5a-4d31-4a6f-8c20-1b5d3a8e7f42',
      chatInput: 'Hola',
      turnstileToken: 'turnstile-test-token-123456',
    });
    expect(response.statusCode).toBe(403);
  });

  it('rejects invalid session identifiers', async () => {
    const shortResponse = await callChat({ action: 'sendMessage', sessionId: 'short', chatInput: 'Hola' });
    expect(shortResponse.statusCode).toBe(400);

    const underscoreResponse = await callChat({
      action: 'sendMessage',
      sessionId: 'preview_validation_000000000000001',
      chatInput: 'Hola',
    });
    expect(underscoreResponse.statusCode).toBe(400);
  });

  it('rejects messages over 1200 characters', async () => {
    const response = await callChat({
      action: 'sendMessage',
      sessionId: '9c7e2b5a-4d31-4a6f-8c20-1b5d3a8e7f42',
      chatInput: 'a'.repeat(1201),
    });
    expect(response.statusCode).toBe(413);
  });
});
