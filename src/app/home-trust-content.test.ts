import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it, vi } from 'vitest';
import TrustSection from './components/TrustSection';

describe('home trust content', () => {
  it('renders trust information and its policy navigation', () => {
    const html = renderToStaticMarkup(createElement(TrustSection, { onNavigate: vi.fn() }));

    expect(html).toContain('Confianza en cada paso');
    expect(html).toContain('Envíos y cotizaciones');
    expect(html).toContain('Cambios y devoluciones');
    expect(html).toContain('Método de pago');
    expect(html).toContain('Originales garantizados');
    expect(html).toContain('Consulta cobertura, tarifa y plazo estimado');
    expect(html).toContain('mediante Wompi');
    expect(html).not.toContain('TODO_');
    expect(html).not.toContain('contra entrega');
  });
});
