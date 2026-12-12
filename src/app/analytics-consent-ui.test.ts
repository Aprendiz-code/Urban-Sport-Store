import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const consentSource = readFileSync(new URL('./components/AnalyticsConsentBanner.tsx', import.meta.url), 'utf8');
const legalSource = readFileSync(new URL('./components/LegalPage.tsx', import.meta.url), 'utf8');
const analyticsSource = readFileSync(new URL('../lib/analytics.ts', import.meta.url), 'utf8');

describe('analytics consent controls', () => {
  it('mounts the consent controls for every app view and exposes preferences in the footer', () => {
    expect(appSource).toContain('<AnalyticsConsentBanner />');
    expect(appSource).toContain('onClick={openAnalyticsPreferences}');
    expect(appSource).toContain('Preferencias de privacidad');
  });

  it('offers independent opt-in categories and all three initial choices', () => {
    expect(consentSource).toContain('checked={draft.analytics}');
    expect(consentSource).toContain('checked={draft.marketing}');
    expect(consentSource).toContain('>Aceptar todo</button>');
    expect(consentSource).toContain('>Rechazar todo</button>');
    expect(consentSource).toContain('>Configurar</button>');
  });

  it('explains optional processing, links the published policies, and has no draft markers', () => {
    expect(consentSource).toContain('Preferencias de privacidad');
    expect(consentSource).toContain('Rechazarlas no afecta la compra.');
    expect(consentSource).toContain('href="/politica-de-privacidad"');
    expect(consentSource).toContain('href="/politica-de-cookies"');
    expect(legalSource).not.toContain('[COMPLETAR]');
    expect(analyticsSource).toContain('urban-sport-store:analytics-consent:v2');
    expect(analyticsSource).toContain("noticeVersion: '2'");
  });
});