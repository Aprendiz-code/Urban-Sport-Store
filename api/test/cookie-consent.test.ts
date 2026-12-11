import { EventEmitter } from 'node:events';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import handler from '../cookie-consent.js';
import { supabaseAdmin } from '../../lib/api-helpers/supabase.js';

vi.mock('../../lib/api-helpers/supabase.js', () => ({
  supabaseAdmin: { from: vi.fn() },
}));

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

async function callCookieConsent(options: {
  method?: string;
  origin?: string;
  body?: unknown;
}) {
  const request = new EventEmitter() as EventEmitter & {
    method: string;
    headers: Record<string, string>;
  };
  request.method = options.method ?? 'POST';
  request.headers = options.origin ? { origin: options.origin } : {};
  const response = createResponse();
  const result = handler(request as never, response as never);
  if (options.body !== undefined) {
    request.emit('data', JSON.stringify(options.body));
  }
  request.emit('end');
  await result;
  return response;
}

const validPayload = {
  anonymousId: '123e4567-e89b-42d3-a456-426614174000',
  analyticsConsent: true,
  marketingConsent: false,
  noticeVersion: '1',
  action: 'configure',
};

describe('POST /api/cookie-consent', () => {
  const insert = vi.fn();

  beforeEach(() => {
    vi.clearAllMocks();
    insert.mockResolvedValue({ error: null });
    vi.mocked(supabaseAdmin!.from).mockReturnValue({ insert } as never);
  });

  it('rejects methods other than POST with 405', async () => {
    const response = await callCookieConsent({
      method: 'GET',
      origin: 'https://www.urbansportstore.online',
    });

    expect(response.statusCode).toBe(405);
  });

  it('rejects an origin outside the allowed set with 403', async () => {
    const response = await callCookieConsent({
      origin: 'https://unapproved.example',
      body: validPayload,
    });

    expect(response.statusCode).toBe(403);
  });

  it('accepts noticeVersion 1 and returns 201', async () => {
    const response = await callCookieConsent({
      origin: 'https://www.urbansportstore.online',
      body: validPayload,
    });

    expect(response.statusCode, response.body).toBe(201);
  });

  it('rejects an invalid anonymousId with 400', async () => {
    const response = await callCookieConsent({
      origin: 'https://www.urbansportstore.online',
      body: { ...validPayload, anonymousId: 'invalid-id' },
    });

    expect(response.statusCode, response.body).toBe(400);
  });

  it('rejects an invalid action with 400', async () => {
    const response = await callCookieConsent({
      origin: 'https://www.urbansportstore.online',
      body: { ...validPayload, action: 'invalid-action' },
    });

    expect(response.statusCode, response.body).toBe(400);
  });

  it('inserts a validated consent record and returns 201', async () => {
    const response = await callCookieConsent({
      origin: 'https://www.urbansportstore.online',
      body: validPayload,
    });

    expect(supabaseAdmin!.from).toHaveBeenCalledWith('cookie_consent_records');
    expect(insert).toHaveBeenCalledWith({
      anonymous_id: validPayload.anonymousId,
      analytics_consent: true,
      marketing_consent: false,
      notice_version: '1',
      action: 'configure',
    });
    expect(response.statusCode, response.body).toBe(201);
  });
});
