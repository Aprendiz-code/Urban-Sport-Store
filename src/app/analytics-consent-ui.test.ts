import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const consentSource = readFileSync(new URL('./components/AnalyticsConsentBanner.tsx', import.meta.url), 'utf8');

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

  it('explains optional categories and withdrawal without draft or compliance claims', () => {
    expect(consentSource).toContain('Solo se activan si las autorizas');
    expect(consentSource).toContain('intentamos eliminar las cookies de medición accesibles desde este dominio');
    expect(consentSource).not.toContain('borrador para revisión');
    expect(consentSource).not.toContain('garantiza cumplimiento normativo');
  });
});
