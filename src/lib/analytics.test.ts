import { describe, expect, it, vi } from 'vitest';
import { createAnalyticsRuntime, sanitizeAnalyticsPageLocation, trackVerifiedPurchase, type AnalyticsConsent, type AnalyticsTransport } from './analytics';

const item = {
  item_id: 'SKU-410-GRY',
  item_name: 'Fresh Foam 410',
  item_brand: 'New Balance',
  item_category: 'Tenis Mujer',
  item_variant: 'US 7 / Gris',
  price: 190000,
  quantity: 1,
};

function createHarness(
  initialConsent: AnalyticsConsent | null = null,
  ids = { ga4Id: 'G-TEST123', metaPixelId: '1234567890' },
  seenPurchases = new Set<string>(),
  persistPurchaseMarker = true,
) {
  let consent = initialConsent;
  const transport: AnalyticsTransport = {
    initializeGA4: vi.fn(),
    setGA4Consent: vi.fn(),
    sendGA4: vi.fn(),
    initializeMeta: vi.fn(),
    setMetaConsent: vi.fn(),
    sendMeta: vi.fn(),
  };
  const runtime = createAnalyticsRuntime({
    ...ids,
    getConsent: () => consent,
    hasSeenPurchase: (eventId) => seenPurchases.has(eventId),
    markPurchaseSeen: (eventId) => {
      if (!persistPurchaseMarker) return false;
      seenPurchases.add(eventId);
      return true;
    },
    transport,
  });
  return {
    runtime,
    transport,
    setConsent(value: AnalyticsConsent | null) { consent = value; },
    seenPurchases,
  };
}

const order = {
  id: 'order-123',
  orderNumber: 'ORD-20261210-123',
  subtotal: 200000,
  discountAmount: 10000,
  shippingAmount: 12000,
  items: [{ productId: 'product-1', sku: 'SKU-410-GRY', productName: 'Fresh Foam 410', quantity: 1, unitPrice: 200000, totalPrice: 200000 }],
};

describe('browser analytics consent and commerce events', () => {
  it('removes all query strings and fragments from GA4 page locations', () => {
    expect(sanitizeAnalyticsPageLocation('https://shop.example/checkout/return?order_id=private&id=transaction#payment'))
      .toBe('https://shop.example/checkout/return');
    expect(sanitizeAnalyticsPageLocation('not a url')).toBeUndefined();
  });

  it('sends no events and initializes no provider without a saved choice', () => {
    const { runtime, transport } = createHarness();
    runtime.track('view_item', { currency: 'COP', value: 190000, items: [item] }, 'view-1');

    expect(transport.initializeGA4).not.toHaveBeenCalled();
    expect(transport.initializeMeta).not.toHaveBeenCalled();
    expect(transport.sendGA4).not.toHaveBeenCalled();
    expect(transport.sendMeta).not.toHaveBeenCalled();
  });

  it('does not replay an event after the visitor later accepts consent', () => {
    const harness = createHarness();
    const payload = { currency: 'COP' as const, value: 190000, items: [item] };
    harness.runtime.track('view_item', payload, 'view-before-consent');
    harness.setConsent({ analytics: true, marketing: true });
    harness.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: true });
    harness.runtime.track('view_item', payload, 'view-before-consent');

    expect(harness.transport.sendGA4).not.toHaveBeenCalled();
    expect(harness.transport.sendMeta).not.toHaveBeenCalled();
  });

  it('supports independent analytics and marketing consent categories', () => {
    const analyticsOnly = createHarness({ analytics: true, marketing: false });
    analyticsOnly.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: false });
    analyticsOnly.runtime.track('view_item', { currency: 'COP', value: 190000, items: [item] }, 'view-2');
    expect(analyticsOnly.transport.initializeGA4).toHaveBeenCalledWith('G-TEST123');
    expect(analyticsOnly.transport.sendGA4).toHaveBeenCalledWith('view_item', expect.any(Object), 'view-2');
    expect(analyticsOnly.transport.initializeMeta).not.toHaveBeenCalled();
    expect(analyticsOnly.transport.sendMeta).not.toHaveBeenCalled();

    const marketingOnly = createHarness({ analytics: false, marketing: true });
    marketingOnly.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: false, marketing: true });
    marketingOnly.runtime.track('add_to_cart', { currency: 'COP', value: 190000, items: [item] }, 'cart-1');
    expect(marketingOnly.transport.initializeMeta).toHaveBeenCalledWith('1234567890');
    expect(marketingOnly.transport.sendMeta).toHaveBeenCalledWith('AddToCart', expect.any(Object), 'cart-1');
    expect(marketingOnly.transport.initializeGA4).not.toHaveBeenCalled();
    expect(marketingOnly.transport.sendGA4).not.toHaveBeenCalled();
  });

  it('maps all commerce events to their Meta standard events', () => {
    const harness = createHarness({ analytics: true, marketing: true });
    const mappings = [
      ['view_item', 'ViewContent'],
      ['add_to_cart', 'AddToCart'],
      ['begin_checkout', 'InitiateCheckout'],
      ['purchase', 'Purchase'],
    ] as const;
    const payload = { currency: 'COP' as const, value: 190000, items: [item] };

    mappings.forEach(([gaEvent, metaEvent], index) => {
      harness.runtime.track(gaEvent, payload, `mapping-${index}`);
      expect(harness.transport.sendMeta).toHaveBeenNthCalledWith(index + 1, metaEvent, payload, `mapping-${index}`);
    });
  });

  it('revokes categories and blocks subsequent events', () => {
    const harness = createHarness({ analytics: true, marketing: true });
    harness.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: true });
    harness.setConsent({ analytics: false, marketing: false });
    harness.runtime.syncConsent({ analytics: true, marketing: true }, { analytics: false, marketing: false });
    harness.runtime.track('begin_checkout', { currency: 'COP', value: 190000, items: [item] }, 'checkout-1');

    expect(harness.transport.setGA4Consent).toHaveBeenLastCalledWith({ analytics: false, marketing: false });
    expect(harness.transport.setMetaConsent).toHaveBeenLastCalledWith(false);
    expect(harness.transport.sendGA4).not.toHaveBeenCalled();
    expect(harness.transport.sendMeta).not.toHaveBeenCalled();
  });

  it('supports rejecting both categories without initializing providers', () => {
    const harness = createHarness({ analytics: false, marketing: false });
    harness.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: false, marketing: false });
    harness.runtime.track('view_item', { currency: 'COP', value: 190000, items: [item] }, 'rejected-view');

    expect(harness.transport.initializeGA4).not.toHaveBeenCalled();
    expect(harness.transport.initializeMeta).not.toHaveBeenCalled();
    expect(harness.transport.sendGA4).not.toHaveBeenCalled();
    expect(harness.transport.sendMeta).not.toHaveBeenCalled();
  });

  it('does nothing when IDs are absent, even with consent', () => {
    const harness = createHarness({ analytics: true, marketing: true }, { ga4Id: '', metaPixelId: '' });
    harness.runtime.track('view_item', { currency: 'COP', value: 190000, items: [item] }, 'view-no-ids');

    expect(harness.transport.initializeGA4).not.toHaveBeenCalled();
    expect(harness.transport.initializeMeta).not.toHaveBeenCalled();
    expect(harness.transport.sendGA4).not.toHaveBeenCalled();
    expect(harness.transport.sendMeta).not.toHaveBeenCalled();
  });

  it('sends purchase only after verified payment and deduplicates stable order IDs', () => {
    const harness = createHarness({ analytics: true, marketing: true });
    harness.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: true });

    expect(trackVerifiedPurchase(harness.runtime, order, { paymentStatus: 'pending', reconciliation: 'applied' })).toBe(false);
    expect(trackVerifiedPurchase(harness.runtime, order, { paymentStatus: 'failed', reconciliation: 'applied' })).toBe(false);
    expect(trackVerifiedPurchase(harness.runtime, order, { paymentStatus: 'paid', reconciliation: 'review_required' })).toBe(false);
    expect(harness.transport.sendGA4).not.toHaveBeenCalled();
    expect(harness.transport.sendMeta).not.toHaveBeenCalled();

    expect(trackVerifiedPurchase(harness.runtime, order, { paymentStatus: 'paid', reconciliation: 'applied' })).toBe(true);
    expect(trackVerifiedPurchase(harness.runtime, order, { paymentStatus: 'paid', reconciliation: 'duplicate' })).toBe(false);
    expect(harness.transport.sendGA4).toHaveBeenCalledOnce();
    expect(harness.transport.sendMeta).toHaveBeenCalledOnce();
    expect(harness.transport.sendGA4).toHaveBeenCalledWith('purchase', expect.objectContaining({
      transaction_id: 'ORD-20261210-123',
      value: 190000,
      shipping: 12000,
      discount: 10000,
      currency: 'COP',
    }), 'purchase-order-123');
    expect(harness.transport.sendMeta).toHaveBeenCalledWith('Purchase', expect.any(Object), 'purchase-order-123');
  });

  it('records a verified purchase even without consent so it is never replayed later', () => {
    const persistedPurchases = new Set<string>();
    const harness = createHarness(null, undefined, persistedPurchases);
    expect(trackVerifiedPurchase(harness.runtime, order, { paymentStatus: 'paid', reconciliation: 'applied' })).toBe(false);
    const reloadedPage = createHarness({ analytics: true, marketing: true }, undefined, persistedPurchases);
    reloadedPage.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: true });

    expect(trackVerifiedPurchase(reloadedPage.runtime, order, { paymentStatus: 'paid', reconciliation: 'applied' })).toBe(false);
    expect(reloadedPage.transport.sendGA4).not.toHaveBeenCalled();
    expect(reloadedPage.transport.sendMeta).not.toHaveBeenCalled();
  });

  it('persists paid-order deduplication across a page reload', () => {
    const persistedPurchases = new Set<string>();
    const firstPage = createHarness({ analytics: true, marketing: true }, undefined, persistedPurchases);
    firstPage.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: true });
    expect(trackVerifiedPurchase(firstPage.runtime, order, { paymentStatus: 'paid', reconciliation: 'applied' })).toBe(true);

    const reloadedPage = createHarness({ analytics: true, marketing: true }, undefined, persistedPurchases);
    reloadedPage.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: true });
    expect(trackVerifiedPurchase(reloadedPage.runtime, order, { paymentStatus: 'paid', reconciliation: 'applied' })).toBe(false);
    expect(reloadedPage.transport.sendGA4).not.toHaveBeenCalled();
    expect(reloadedPage.transport.sendMeta).not.toHaveBeenCalled();
  });

  it('does not send purchase if durable deduplication storage fails', () => {
    const harness = createHarness({ analytics: true, marketing: true }, undefined, new Set(), false);
    harness.runtime.syncConsent({ analytics: false, marketing: false }, { analytics: true, marketing: true });

    expect(trackVerifiedPurchase(harness.runtime, order, { paymentStatus: 'paid', reconciliation: 'applied' })).toBe(false);
    expect(harness.transport.sendGA4).not.toHaveBeenCalled();
    expect(harness.transport.sendMeta).not.toHaveBeenCalled();
  });
});
