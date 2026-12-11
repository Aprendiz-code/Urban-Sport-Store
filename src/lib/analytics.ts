import type { Order } from '../types/domain';

export type AnalyticsConsent = {
  analytics: boolean;
  marketing: boolean;
};

export type CommerceEventName = 'view_item' | 'add_to_cart' | 'begin_checkout' | 'purchase';
export type MetaEventName = 'ViewContent' | 'AddToCart' | 'InitiateCheckout' | 'Purchase';

export type CommerceAnalyticsItem = {
  item_id: string;
  item_name: string;
  item_brand?: string;
  item_category?: string;
  item_variant?: string;
  price: number;
  quantity: number;
};

export type CommerceAnalyticsPayload = {
  currency: 'COP';
  value: number;
  items: CommerceAnalyticsItem[];
  transaction_id?: string;
  shipping?: number;
  discount?: number;
  tax?: number;
};

export type AnalyticsTransport = {
  initializeGA4: (measurementId: string) => void;
  setGA4Consent: (consent: AnalyticsConsent) => void;
  sendGA4: (eventName: CommerceEventName, payload: CommerceAnalyticsPayload, eventId: string) => void;
  initializeMeta: (pixelId: string) => void;
  setMetaConsent: (allowed: boolean) => void;
  sendMeta: (eventName: MetaEventName, payload: CommerceAnalyticsPayload, eventId: string) => void;
};

export type AnalyticsRuntime = ReturnType<typeof createAnalyticsRuntime>;

export interface ConsentStorage {
  getItem: (key: string) => string | null;
  setItem: (key: string, value: string) => void;
}

export const ANALYTICS_CONSENT_STORAGE_KEY = 'urban-sport-store:analytics-consent:v1';
const PURCHASE_DEDUPE_STORAGE_KEY = 'urban-sport-store:analytics-purchase-ids:v1';
const DENIED_CONSENT: AnalyticsConsent = { analytics: false, marketing: false };
const META_EVENT_NAMES: Record<CommerceEventName, MetaEventName> = {
  view_item: 'ViewContent',
  add_to_cart: 'AddToCart',
  begin_checkout: 'InitiateCheckout',
  purchase: 'Purchase',
};

const GA4_ID_PATTERN = /^G-[A-Z0-9]+$/i;
const META_PIXEL_ID_PATTERN = /^\d{5,20}$/;
type BrowserMetaPixel = ((...args: unknown[]) => void) & {
  callMethod?: (...args: unknown[]) => void;
  queue: unknown[][];
  loaded?: boolean;
  version?: string;
};

export function createConsentStore(storage: ConsentStorage) {
  return {
    read(): AnalyticsConsent | null {
      try {
        const raw = storage.getItem(ANALYTICS_CONSENT_STORAGE_KEY);
        if (!raw) return null;
        const parsed = JSON.parse(raw) as Partial<AnalyticsConsent>;
        if (typeof parsed.analytics !== 'boolean' || typeof parsed.marketing !== 'boolean') return null;
        return { analytics: parsed.analytics, marketing: parsed.marketing };
      } catch {
        return null;
      }
    },
    write(consent: AnalyticsConsent): void {
      storage.setItem(ANALYTICS_CONSENT_STORAGE_KEY, JSON.stringify({
        analytics: consent.analytics === true,
        marketing: consent.marketing === true,
      }));
    },
  };
}

export function createAnalyticsRuntime(options: {
  ga4Id?: string;
  metaPixelId?: string;
  enableGA4?: boolean;
  enableMeta?: boolean;
  getConsent: () => AnalyticsConsent | null;
  hasSeenPurchase: (orderId: string) => boolean;
  markPurchaseSeen: (orderId: string) => boolean;
  transport: AnalyticsTransport;
}) {
  const ga4Id = options.ga4Id?.trim() ?? '';
  const metaPixelId = options.metaPixelId?.trim() ?? '';
  const ga4Enabled = options.enableGA4 !== false;
  const metaEnabled = options.enableMeta !== false;
  const allowedGA4Id = ga4Enabled && GA4_ID_PATTERN.test(ga4Id) ? ga4Id : '';
  const allowedMetaPixelId = metaEnabled && META_PIXEL_ID_PATTERN.test(metaPixelId) ? metaPixelId : '';
  const sentEventIds = new Set<string>();
  const seenPurchases = new Set<string>();
  let ga4Initialized = false;
  let metaInitialized = false;

  function syncConsent(previous: AnalyticsConsent, next: AnalyticsConsent): void {
    if (allowedGA4Id && next.analytics) {
      if (!ga4Initialized) {
        options.transport.initializeGA4(allowedGA4Id);
        ga4Initialized = true;
      }
      options.transport.setGA4Consent(next);
    } else if (allowedGA4Id && previous.analytics && !next.analytics && ga4Initialized) {
      options.transport.setGA4Consent(next);
    }

    if (allowedMetaPixelId && next.marketing) {
      if (!metaInitialized) {
        options.transport.initializeMeta(allowedMetaPixelId);
        metaInitialized = true;
      }
      options.transport.setMetaConsent(true);
    } else if (allowedMetaPixelId && previous.marketing && !next.marketing && metaInitialized) {
      options.transport.setMetaConsent(false);
    }
  }

  function track(eventName: CommerceEventName, payload: CommerceAnalyticsPayload, eventId: string): boolean {
    if (!eventId || sentEventIds.has(eventId)) return false;
    sentEventIds.add(eventId);

    const consent = options.getConsent() ?? DENIED_CONSENT;
    let sent = false;
    if (allowedGA4Id && consent.analytics) {
      if (!ga4Initialized) {
        options.transport.initializeGA4(allowedGA4Id);
        ga4Initialized = true;
      }
      options.transport.setGA4Consent(consent);
      options.transport.sendGA4(eventName, payload, eventId);
      sent = true;
    }
    if (allowedMetaPixelId && consent.marketing) {
      if (!metaInitialized) {
        options.transport.initializeMeta(allowedMetaPixelId);
        metaInitialized = true;
      }
      options.transport.setMetaConsent(true);
      options.transport.sendMeta(META_EVENT_NAMES[eventName], payload, eventId);
      sent = true;
    }
    return sent;
  }

  function hasSeenPurchase(orderId: string): boolean {
    return seenPurchases.has(orderId) || options.hasSeenPurchase(orderId);
  }

  function markPurchaseSeen(orderId: string): boolean {
    seenPurchases.add(orderId);
    return options.markPurchaseSeen(orderId);
  }

  return { syncConsent, track, hasSeenPurchase, markPurchaseSeen };
}

function getBrowserWindow(): (Window & {
  dataLayer?: unknown[][];
  gtag?: (...args: unknown[]) => void;
  fbq?: BrowserMetaPixel;
}) | null {
  return typeof window === 'undefined' ? null : window as Window & {
    dataLayer?: unknown[][];
    gtag?: (...args: unknown[]) => void;
    fbq?: BrowserMetaPixel;
  };
}

function browserStorage(): Storage | null {
  try {
    return typeof window === 'undefined' ? null : window.localStorage;
  } catch {
    return null;
  }
}

function safePageLocation(): string | undefined {
  const browserWindow = getBrowserWindow();
  if (!browserWindow) return undefined;
  return sanitizeAnalyticsPageLocation(browserWindow.location.href);
}

export function sanitizeAnalyticsPageLocation(value: string): string | undefined {
  try {
    const url = new URL(value);
    return `${url.origin}${url.pathname}`;
  } catch {
    return undefined;
  }
}

function readPurchaseIds(): string[] {
  const storage = browserStorage();
  if (!storage) return [];
  try {
    const value = JSON.parse(storage.getItem(PURCHASE_DEDUPE_STORAGE_KEY) ?? '[]');
    return Array.isArray(value) ? value.filter((entry): entry is string => typeof entry === 'string').slice(-500) : [];
  } catch {
    return [];
  }
}

function makeBrowserTransport(): AnalyticsTransport {
  return {
    initializeGA4(measurementId) {
      const browserWindow = getBrowserWindow();
      if (!browserWindow) return;
      browserWindow.dataLayer ??= [];
      browserWindow.gtag ??= (...args: unknown[]) => browserWindow.dataLayer?.push(args);
      browserWindow.gtag('consent', 'default', {
        analytics_storage: 'denied',
        ad_storage: 'denied',
        ad_user_data: 'denied',
        ad_personalization: 'denied',
      });
      browserWindow.gtag('js', new Date());
      browserWindow.gtag('config', measurementId, { send_page_view: false });

      const scriptId = 'urban-sport-ga4-script';
      if (!document.getElementById(scriptId)) {
        const script = document.createElement('script');
        script.id = scriptId;
        script.async = true;
        script.src = `https://www.googletagmanager.com/gtag/js?id=${encodeURIComponent(measurementId)}`;
        document.head.appendChild(script);
      }
    },
    setGA4Consent(consent) {
      getBrowserWindow()?.gtag?.('consent', 'update', {
        analytics_storage: consent.analytics ? 'granted' : 'denied',
        ad_storage: consent.marketing ? 'granted' : 'denied',
        ad_user_data: consent.marketing ? 'granted' : 'denied',
        ad_personalization: consent.marketing ? 'granted' : 'denied',
      });
    },
    sendGA4(eventName, payload, eventId) {
      const pageLocation = safePageLocation();
      getBrowserWindow()?.gtag?.('event', eventName, {
        ...payload,
        event_id: eventId,
        ...(pageLocation ? { page_location: pageLocation } : {}),
      });
    },
    initializeMeta(pixelId) {
      const browserWindow = getBrowserWindow();
      if (!browserWindow) return;
      if (!browserWindow.fbq) {
        const fbq = ((...args: unknown[]) => {
          if (fbq.callMethod) fbq.callMethod(...args);
          else fbq.queue.push(args);
        }) as BrowserMetaPixel;
        fbq.queue = [];
        fbq.loaded = false;
        fbq.version = '2.0';
        browserWindow.fbq = fbq;
        const script = document.createElement('script');
        script.id = 'urban-sport-meta-pixel-script';
        script.async = true;
        script.src = 'https://connect.facebook.net/en_US/fbevents.js';
        document.head.appendChild(script);
      }
      browserWindow.fbq('init', pixelId);
    },
    setMetaConsent(allowed) {
      getBrowserWindow()?.fbq?.('consent', allowed ? 'grant' : 'revoke');
    },
    sendMeta(eventName, payload, eventId) {
      const contents = payload.items.map((item) => ({
        id: item.item_id,
        quantity: item.quantity,
        item_price: item.price,
        ...(item.item_variant ? { item_variant: item.item_variant } : {}),
      }));
      getBrowserWindow()?.fbq?.('track', eventName, {
        value: payload.value,
        currency: payload.currency,
        ...(typeof payload.shipping === 'number' ? { shipping: payload.shipping } : {}),
        ...(typeof payload.discount === 'number' ? { discount: payload.discount } : {}),
        ...(typeof payload.tax === 'number' ? { tax: payload.tax } : {}),
        content_ids: payload.items.map((item) => item.item_id),
        content_type: 'product',
        contents,
        ...(payload.items.length === 1 ? { content_name: payload.items[0]?.item_name } : {}),
      }, { eventID: eventId });
    },
  };
}

const browserConsentStorage = browserStorage();
const browserConsentStore = browserConsentStorage ? createConsentStore(browserConsentStorage) : null;
const browserSeenPurchases = new Set<string>();

const browserAnalyticsRuntime = createAnalyticsRuntime({
  ga4Id: import.meta.env.VITE_GA4_ID,
  metaPixelId: import.meta.env.VITE_META_PIXEL_ID,
  enableGA4: import.meta.env.VITE_ENABLE_ANALYTICS === 'true',
  enableMeta: import.meta.env.VITE_ENABLE_MARKETING === 'true',
  getConsent: () => browserConsentStore?.read() ?? null,
  hasSeenPurchase: (orderId) => readPurchaseIds().includes(orderId),
  markPurchaseSeen: (orderId) => {
    const storage = browserStorage();
    if (!storage) return false;
    const purchaseIds = readPurchaseIds();
    if (!purchaseIds.includes(orderId)) {
      try {
        storage.setItem(PURCHASE_DEDUPE_STORAGE_KEY, JSON.stringify([...purchaseIds, orderId].slice(-500)));
      } catch {
        return false;
      }
    }
    return true;
  },
  transport: makeBrowserTransport(),
});

export function readAnalyticsConsent(): AnalyticsConsent | null {
  return browserConsentStore?.read() ?? null;
}

const COOKIE_CONSENT_ANONYMOUS_ID_KEY = 'urban-sport-store:cookie-consent-anonymous-id:v1';
const OWN_BROWSER_COOKIES = /^(_ga(?:_[A-Z0-9]+)?|_fbp|_fbc)$/i;

function getAnonymousId(): string {
  const storage = browserStorage();
  if (!storage) return crypto.randomUUID();
  try {
    const saved = storage.getItem(COOKIE_CONSENT_ANONYMOUS_ID_KEY);
    if (saved) return saved;
    const created = crypto.randomUUID();
    storage.setItem(COOKIE_CONSENT_ANONYMOUS_ID_KEY, created);
    return created;
  } catch {
    return crypto.randomUUID();
  }
}

export function deleteOwnAnalyticsCookies(): void {
  if (typeof document === 'undefined') return;
  const hostname = window.location.hostname;
  const domains = new Set<string>([hostname, hostname.startsWith('.') ? hostname : `.${hostname}`, '']);
  const hostnameParts = hostname.split('.').filter(Boolean);
  for (let index = 1; index < hostnameParts.length - 1; index += 1) {
    const parent = hostnameParts.slice(index).join('.');
    domains.add(parent);
    domains.add(`.${parent}`);
  }
  document.cookie.split(';').forEach((entry) => {
    const name = entry.split('=')[0]?.trim();
    if (!name || !OWN_BROWSER_COOKIES.test(name)) return;
    domains.forEach((domain) => {
      const domainAttribute = domain ? `; domain=${domain}` : '';
      document.cookie = `${name}=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/${domainAttribute}`;
    });
  });
}

async function persistCookieConsent(next: AnalyticsConsent, previous: AnalyticsConsent): Promise<void> {
  const action = !next.analytics && !next.marketing
    ? (previous.analytics || previous.marketing ? 'withdraw' : 'reject_all')
    : next.analytics && next.marketing
      ? 'accept_all'
      : 'configure';
  try {
    await fetch('/api/cookie-consent', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      keepalive: true,
      body: JSON.stringify({
        anonymousId: getAnonymousId(),
        analyticsConsent: next.analytics,
        marketingConsent: next.marketing,
        noticeVersion: '1',
        action,
      }),
    });
  } catch {
    // Consent remains local; the server record is best-effort until available.
  }
}

export function saveAnalyticsConsent(consent: AnalyticsConsent): void {
  const previous = browserConsentStore?.read() ?? DENIED_CONSENT;
  browserConsentStore?.write(consent);
  browserAnalyticsRuntime.syncConsent(previous, consent);
  void persistCookieConsent(consent, previous);

  const withdrew =
    (previous.analytics && !consent.analytics) ||
    (previous.marketing && !consent.marketing);
  if (withdrew) {
    deleteOwnAnalyticsCookies();
    window.setTimeout(() => window.location.reload(), 50);
  }
}

export function syncSavedAnalyticsConsent(): AnalyticsConsent | null {
  const saved = readAnalyticsConsent();
  if (saved) browserAnalyticsRuntime.syncConsent(DENIED_CONSENT, saved);
  return saved;
}

export function openAnalyticsPreferences(): void {
  if (typeof window !== 'undefined') window.dispatchEvent(new Event('urban-sport-open-analytics-preferences'));
}

export function createAnalyticsEventId(prefix: string): string {
  const randomId = typeof globalThis.crypto?.randomUUID === 'function'
    ? globalThis.crypto.randomUUID()
    : `${Date.now()}-${Math.random().toString(36).slice(2)}`;
  return `${prefix}-${randomId}`;
}

export function trackCommerceEvent(
  eventName: CommerceEventName,
  payload: CommerceAnalyticsPayload,
  eventId = createAnalyticsEventId(eventName),
): boolean {
  return browserAnalyticsRuntime.track(eventName, payload, eventId);
}

export function makeCommerceItem(input: {
  id: string;
  name: string;
  price: number;
  quantity: number;
  brand?: string;
  category?: string;
  variant?: string;
}): CommerceAnalyticsItem | null {
  if (!input.id.trim() || !input.name.trim() || !Number.isFinite(input.price) || input.price < 0
    || !Number.isInteger(input.quantity) || input.quantity < 1) return null;
  return {
    item_id: input.id,
    item_name: input.name,
    ...(input.brand ? { item_brand: input.brand } : {}),
    ...(input.category ? { item_category: input.category } : {}),
    ...(input.variant ? { item_variant: input.variant } : {}),
    price: input.price,
    quantity: input.quantity,
  };
}

export function trackVerifiedPurchase(
  runtime: AnalyticsRuntime,
  order: Pick<Order, 'id' | 'orderNumber' | 'subtotal' | 'discountAmount' | 'shippingAmount' | 'items'>,
  verification: { paymentStatus: string; reconciliation: string },
): boolean {
  if (verification.paymentStatus !== 'paid' || verification.reconciliation !== 'applied') return false;
  if (!order.id || runtime.hasSeenPurchase(order.id)) return false;

  const items = order.items.flatMap((item) => {
    const analyticsItem = makeCommerceItem({
      id: item.sku || item.productId,
      name: item.productName,
      price: item.unitPrice,
      quantity: item.quantity,
    });
    return analyticsItem ? [analyticsItem] : [];
  });
  if (items.length === 0) return false;
  if (!runtime.markPurchaseSeen(order.id)) return false;

  const discount = Math.max(0, Number(order.discountAmount) || 0);
  const shipping = Math.max(0, Number(order.shippingAmount) || 0);
  const value = Math.max(0, Number(order.subtotal) - discount);
  return runtime.track('purchase', {
    currency: 'COP',
    value,
    shipping,
    discount,
    transaction_id: order.orderNumber,
    items,
  }, `purchase-${order.id}`);
}

export function recordVerifiedPurchase(
  order: Order,
  verification: { paymentStatus: string; reconciliation: string },
): boolean {
  return trackVerifiedPurchase(browserAnalyticsRuntime, order, verification);
}
