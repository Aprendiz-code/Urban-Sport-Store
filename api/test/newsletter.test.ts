import { EventEmitter } from 'node:events';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import handler from '../newsletter.js';
import { supabaseAdmin } from '../../lib/api-helpers/supabase.js';

vi.mock('../../lib/api-helpers/supabase.js', () => ({
  supabaseAdmin: { from: vi.fn() },
}));

describe('newsletter endpoint', () => {
  const insert = vi.fn();

  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(supabaseAdmin!.from).mockReturnValue({ insert } as never);
    insert.mockResolvedValue({ error: null });
  });

  function createResponse() {
    return {
      statusCode: 0,
      headers: {} as Record<string, string>,
      body: '',
      setHeader(name: string, value: string) {
        this.headers[name] = value;
      },
      end(body: string) {
        this.body = body;
      },
    };
  }

  async function submitNewsletter(email: string, consentAccepted: boolean | null = true) {
    const request = new EventEmitter() as EventEmitter & { method: string };
    request.method = 'POST';
    const response = createResponse();
    const result = handler(request, response);
    request.emit('data', JSON.stringify({
      email,
      source: 'home',
      ...(consentAccepted === null ? {} : { consentAccepted }),
    }));
    request.emit('end');
    await result;
    return response;
  }

  it('persists a validated signup and server-generated consent timestamp', async () => {
    const response = await submitNewsletter('client@example.test');

    expect(supabaseAdmin!.from).toHaveBeenCalledWith('newsletter_subscribers');
    const inserted = insert.mock.calls[0]?.[0] as Record<string, unknown>;
    expect(inserted).toMatchObject({
      email: 'client@example.test',
      source: 'home',
      status: 'ACTIVE',
    });
    expect(typeof inserted.consent_at).toBe('string');
    expect(Number.isNaN(Date.parse(inserted.consent_at as string))).toBe(false);
    expect(response.statusCode).toBe(201);
  });

  it('rejects a signup when explicit consent is missing', async () => {
    const response = await submitNewsletter('client@example.test', null);

    expect(response.statusCode).toBe(400);
    expect(JSON.parse(response.body).error.message).toBe('Debes aceptar la Política de Privacidad para continuar.');
    expect(insert).not.toHaveBeenCalled();
  });

  it('returns 409 when the database reports a duplicate email', async () => {
    insert.mockResolvedValueOnce({
      error: { code: '23505', message: 'duplicate key value violates unique constraint' },
    });

    const response = await submitNewsletter('client@example.test');

    expect(response.statusCode).toBe(409);
    expect(JSON.parse(response.body).error.message).toBe('Este correo ya está suscrito.');
  });

  it('returns a generic 500 for other database errors', async () => {
    insert.mockResolvedValueOnce({
      error: { code: 'XX000', message: 'internal database detail' },
    });

    const response = await submitNewsletter('client@example.test');

    expect(response.statusCode).toBe(500);
    expect(JSON.parse(response.body).error.message).toBe('No fue posible completar la suscripción.');
    expect(response.body).not.toContain('internal database detail');
  });
});
