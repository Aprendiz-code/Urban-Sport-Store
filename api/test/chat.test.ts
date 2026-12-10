import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import handler from '../chat.js';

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

async function callChat(body: unknown) {
  const request = {
    method: 'POST',
    headers: { origin: 'https://www.urbansportstore.online' },
    body,
  };
  const response = createResponse();
  await handler(request as never, response as never);
  return response;
}

describe('POST /api/chat', () => {
  beforeEach(() => {
    vi.stubEnv('URBAN_CHAT_URL', 'https://example.test/chat');
    vi.stubEnv('URBAN_CHAT_USERNAME', 'urban');
    vi.stubEnv('URBAN_CHAT_PASSWORD', 'test-only-secret');
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.unstubAllGlobals();
  });

  it('forwards the n8n payload with Basic Auth headers and returns output', async () => {
    const fetchMock = vi.fn().mockResolvedValue(new Response(JSON.stringify({ output: 'Hola, puedo ayudarte.' }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    }));
    vi.stubGlobal('fetch', fetchMock);

    const sessionId = '9c7e2b5a-4d31-4a6f-8c20-1b5d3a8e7f42';
    const response = await callChat({
      action: 'sendMessage',
      sessionId,
      chatInput: 'Hola',
      idempotencyKey: 'test-request-001',
    });

    expect(response.statusCode).toBe(200);
    expect(JSON.parse(response.body)).toEqual({ ok: true, output: 'Hola, puedo ayudarte.' });

    const upstreamCall = fetchMock.mock.calls[0] as [string, RequestInit];
    expect(upstreamCall[0]).toBe('https://example.test/chat');
    expect(upstreamCall[1].method).toBe('POST');
    expect(upstreamCall[1].headers).toMatchObject({
      'Authorization': `Basic ${Buffer.from('urban:test-only-secret', 'utf8').toString('base64')}`,
      'Content-Type': 'application/json',
      'Origin': 'https://www.urbansportstore.online',
      'ngrok-skip-browser-warning': 'true',
    });
    expect(JSON.parse(upstreamCall[1].body as string)).toEqual({
      action: 'sendMessage',
      sessionId,
      chatInput: 'Hola',
    });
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
