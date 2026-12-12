import { readFileSync } from 'node:fs';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it, vi } from 'vitest';
import TrustSection from './components/TrustSection';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');

describe('home trust content', () => {
  it('uses the central hero copy instead of persisted admin overrides', () => {
    expect(appSource).toContain('title={STORE_CONFIG.homeHeroTitle}');
    expect(appSource).toContain('subtitle={STORE_CONFIG.homeHeroSubtitle}');
    expect(appSource).toContain('id="admin-home-hero-title" value={STORE_CONFIG.homeHeroTitle} readOnly');
    expect(appSource).toContain('id="admin-home-hero-subtitle" value={STORE_CONFIG.homeHeroSubtitle} readOnly');
  });

  it('renders trust information and its policy navigation', () => {
    const html = renderToStaticMarkup(createElement(TrustSection, { onNavigate: vi.fn() }));

    expect(html).toContain('Confianza en cada paso');
    expect(html).toContain('Envíos y cotizaciones');
    expect(html).toContain('Cambios y devoluciones');
    expect(html).toContain('Método de pago');
    expect(html).not.toContain('Originales garantizados');
    expect(html).not.toContain('pendiente de revisión');
    expect(html).toContain('Consulta cobertura, tarifa y plazo estimado');
    expect(html).toContain('mediante Wompi');
    expect(html).not.toContain('TODO_');
    expect(html).not.toContain('contra entrega');
  });
});
