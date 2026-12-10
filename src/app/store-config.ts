import shippingTariffs from "../../tarifas-envio.json" with { type: "json" };

export const STORE_CONFIG = {
  brand: "UrbanSport Store",
  privacyPolicyPath: "/politica-de-privacidad",
  termsPath: "/terminos-y-condiciones",
  shippingPath: "/envios",
  returnsPath: "/cambios-y-devoluciones",
  contactPath: "/contacto",
  homeHeroTitle: "Zapatillas Nike, Adidas y New Balance originales",
  homeHeroSubtitle: "Consulta cobertura, costos y tiempos de envío antes de pagar. Cambios dentro de 30 días calendario, sujetos a condiciones.",
  homeTitle: "Zapatillas Nike, Adidas y New Balance Originales en Colombia | Urban Sport Store",
  homeDescription: "Compra zapatillas y ropa deportiva originales. Consulta el costo y plazo de envío antes de pagar y conoce nuestras condiciones de cambios.",
  newsletterDisabledMessage: "La suscripción no está disponible temporalmente. Intenta más tarde.",
  contact: {
    legalName: "TODO_LEGAL_NAME",
    taxId: "TODO_NIT",
    address: "TODO_ADDRESS",
    email: "TODO_EMAIL",
    whatsapp: "TODO_WHATSAPP",
    businessHours: "TODO_BUSINESS_HOURS",
    instagramUrl: "TODO_INSTAGRAM_URL",
    otherSocialUrls: [] as string[],
  },
  shipping: {
    freeShippingEnabled: false,
    freeShippingThresholdCop: null as number | null,
    contraDeliveryEnabled: false,
    contraDeliveryCoverage: "TODO_CONTRA_DELIVERY_COVERAGE",
    returnFreightPayer: "TODO_RETURN_FREIGHT_PAYER",
    defectOrSellerErrorException: "TODO_RETURN_EXCEPTION_POLICY",
  },
  changesWindowDays: 30,
  paymentProvider: "Wompi",
  originalProductGuarantee: {
    sourcingDescription: "TODO_PRODUCT_ORIGIN",
    doubtResolution: "TODO_ORIGINALITY_REMEDY",
  },
  newsletterIncentive: {
    enabled: false,
    percent: 10,
    redemptionConfigured: false,
  },
} as const;

export const SHIPPING_RATE_STARTS = Object.entries(shippingTariffs.weightBands[0].rates)
  .map(([zone, rateCop]) => ({ zone, rateCop }));

export const SHIPPING_ESTIMATED_DELIVERY_DAYS = shippingTariffs.estimatedDeliveryDays;

export function isConfiguredStoreValue(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const normalized = value.trim();
  return normalized.length > 0 && !/^TODO_/i.test(normalized) && !/^\[[^\]]+\]$/.test(normalized);
}

export function getConfiguredEmail(value: string): string | null {
  return isConfiguredStoreValue(value) && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value.trim())
    ? value.trim()
    : null;
}

export function getConfiguredHttpUrl(value: string): string | null {
  if (!isConfiguredStoreValue(value)) return null;
  try {
    const url = new URL(value);
    return url.protocol === "https:" ? url.toString() : null;
  } catch {
    return null;
  }
}

export function buildWhatsAppUrl(phone: string, context: string): string | null {
  if (!isConfiguredStoreValue(phone)) return null;
  const phoneDigits = phone.replace(/\D/g, "");
  if (!/^57\d{10}$/.test(phoneDigits)) return null;

  const safeContext = context.replace(/\s+/g, " ").trim().slice(0, 160) || "la tienda";
  return `https://wa.me/${phoneDigits}?text=${encodeURIComponent(`Hola, quiero información sobre ${safeContext}`)}`;
}
