import { describe, expect, it } from 'vitest';
import { buildWhatsAppUrl, getConfiguredEmail, getConfiguredHttpUrl } from './store-config';

describe('configured store contacts', () => {
  it('does not expose placeholder contact values', () => {
    expect(buildWhatsAppUrl('TODO_WHATSAPP', 'la tienda')).toBeNull();
    expect(getConfiguredEmail('TODO_EMAIL')).toBeNull();
    expect(getConfiguredHttpUrl('TODO_INSTAGRAM_URL')).toBeNull();
    expect(getConfiguredEmail('[CORREO]')).toBeNull();
    expect(getConfiguredHttpUrl('[URL RED SOCIAL]')).toBeNull();
  });

  it('creates a contextual WhatsApp link only for a valid +57 number', () => {
    expect(buildWhatsAppUrl('+57 300 123 4567', 'Nike Air Max')).toBe(
      'https://wa.me/573001234567?text=Hola%2C%20quiero%20informaci%C3%B3n%20sobre%20Nike%20Air%20Max',
    );
    expect(buildWhatsAppUrl('3001234567', 'Nike Air Max')).toBeNull();
  });

  it('accepts only valid email and HTTP(S) social links', () => {
    expect(getConfiguredEmail('contacto@example.co')).toBe('contacto@example.co');
    expect(getConfiguredEmail('invalid-email')).toBeNull();
    expect(getConfiguredHttpUrl('https://instagram.com/urban')).toBe('https://instagram.com/urban');
    expect(getConfiguredHttpUrl('http://instagram.com/urban')).toBeNull();
    expect(getConfiguredHttpUrl('javascript:alert(1)')).toBeNull();
  });
});
