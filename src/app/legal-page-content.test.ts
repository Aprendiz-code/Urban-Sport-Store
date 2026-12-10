import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it, vi } from 'vitest';
import LegalPage from './components/LegalPage';
import { SHIPPING_ESTIMATED_DELIVERY_DAYS, SHIPPING_RATE_STARTS } from './store-config';

function renderLegalPage(kind: 'shipping' | 'returns' | 'contact' | 'payments' | 'privacy') {
  return renderToStaticMarkup(createElement(LegalPage, { kind, onNavigate: vi.fn() }));
}

describe('legal storefront content', () => {
  it('renders tariff values and delivery dates from the cotizador configuration', () => {
    const html = renderLegalPage('shipping');

    expect(html).toContain('Tarifas base por zona');
    expect(html).toContain('tomados del tarifario que utiliza el cotizador');
    expect(html).toContain(`${SHIPPING_ESTIMATED_DELIVERY_DAYS.min} a ${SHIPPING_ESTIMATED_DELIVERY_DAYS.max} días hábiles`);
    expect(html).toContain(`$${new Intl.NumberFormat('es-CO').format(SHIPPING_RATE_STARTS[0].rateCop)} COP`);
    expect(html).toContain('La cotización vigente del carrito o checkout prevalece');
    expect(html).not.toContain('TODO_');
  });

  it('does not publish unconfigured return, contact, or contra-delivery claims', () => {
    const returnsHtml = renderLegalPage('returns');
    const contactHtml = renderLegalPage('contact');
    const paymentHtml = renderLegalPage('payments');

    expect(returnsHtml).toContain('pendientes de confirmación por el comercio');
    expect(returnsHtml).not.toContain('TODO_');
    expect(contactHtml).toContain('Los canales de contacto se publicarán');
    expect(contactHtml).not.toContain('TODO_');
    expect(paymentHtml).toContain('Wompi');
    expect(paymentHtml).not.toContain('Contra entrega');
    expect(paymentHtml).not.toContain('PSE');
  });

  it('references Law 1581 and titular rights in the privacy policy', () => {
    const html = renderLegalPage('privacy');

    expect(html).toContain('Ley 1581 de 2012');
    expect(html).toContain('conocer, actualizar y rectificar');
    expect(html).not.toContain('TODO_');
  });
});
