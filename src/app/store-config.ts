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
  changesWindowDays: 30,
  paymentProvider: "Wompi",
  originalProductGuarantee: {
    sourcingDescription: "TODO_PRODUCT_ORIGIN",
    doubtResolution: "TODO_ORIGINALITY_REMEDY",
  },
} as const;

export function isConfiguredStoreValue(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0 && !/^TODO_/i.test(value.trim());
}
