import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const configSource = readFileSync(new URL('./store-config.ts', import.meta.url), 'utf8');

describe('footer contact and policy links', () => {
  it('uses the central contact config and hides incomplete values', () => {
    expect(appSource).toContain('isConfiguredStoreValue(STORE_CONFIG.contact.legalName)');
    expect(appSource).toContain('getConfiguredEmail(STORE_CONFIG.contact.email)');
    expect(appSource).toContain('getConfiguredHttpUrl(STORE_CONFIG.contact.instagramUrl)');
    expect(appSource).toContain('<WhatsAppFloatingButton view={view} />');
    expect(appSource).toContain('view === "product" || view === "checkout" || view === "payment-return"');
    expect(configSource).toContain('legalName: "TODO_LEGAL_NAME"');
    expect(appSource).not.toContain('573157760273');
    expect(appSource).not.toContain('Urbansportstore@outlook.com');
    expect(appSource).not.toContain('urbansportstore2026');
  });

  it('links to all existing legal routes', () => {
    expect(appSource).toContain('href={STORE_CONFIG.termsPath}');
    expect(appSource).toContain('href={STORE_CONFIG.privacyPolicyPath}');
    expect(appSource).toContain('href={STORE_CONFIG.returnsPath}');
    expect(appSource).toContain('href={STORE_CONFIG.shippingPath}');
    expect(appSource).toContain('pathname === "/terminos-y-condiciones"');
    expect(appSource).toContain('pathname === "/politica-de-privacidad"');
    expect(appSource).toContain('pathname === "/cambios-y-devoluciones"');
    expect(appSource).toContain('pathname === "/envios"');
  });
});
