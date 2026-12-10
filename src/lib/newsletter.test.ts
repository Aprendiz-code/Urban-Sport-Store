import { afterEach, describe, expect, it, vi } from 'vitest';
import { buildNewsletterSubscriptionPayload, subscribeToNewsletter } from './newsletter';

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('newsletter consent', () => {
  it('rejects a subscription without explicit checkbox consent', async () => {
    const request = vi.fn();
    vi.stubGlobal('fetch', request);

    await expect(subscribeToNewsletter('client@example.test', false))
      .rejects.toThrow('Debes aceptar la Política de Privacidad para continuar.');
    expect(request).not.toHaveBeenCalled();
  });

  it('sends an explicit consent boolean without accepting a client timestamp', () => {
    expect(buildNewsletterSubscriptionPayload(' client@example.test ', true)).toEqual({
      email: 'client@example.test',
      source: 'homepage',
      consentAccepted: true,
    });
  });
});
