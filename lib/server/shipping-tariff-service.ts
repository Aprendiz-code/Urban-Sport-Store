import { supabaseAdmin } from '../../lib/api-helpers/supabase.ts';
import tarifasEnvio from '../../tarifas-envio.json' with { type: 'json' };
import {
  calcularEnvio,
  type ShippingCalculation,
  type ShippingCalculationItem,
} from '../../src/lib/shipping-calculator.ts';
import { findDaneShippingDestination, type DaneShippingDestination } from './dane-divipola.ts';

export class ShippingTariffError extends Error {
  constructor(public readonly status: number, message: string, public readonly code = 'SHIPPING_TARIFF_ERROR') {
    super(message);
    this.name = 'ShippingTariffError';
  }
}

export interface TariffQuoteItem {
  productId: string;
  quantity: number;
}

export interface TariffQuoteInput {
  destinationCode: string;
  items: TariffQuoteItem[];
  address?: { city: string; state: string };
  ruralAddress?: boolean;
}

export interface TariffQuoteResult {
  destination: DaneShippingDestination;
  originCode: string;
  calculation: ShippingCalculation;
  subtotalCop: number;
  packageCount: number;
  billableWeightGrams: number;
  estimatedDelivery: { minBusinessDays: number; maxBusinessDays: number };
  itemsSnapshot: TariffQuoteItem[];
  productsSnapshot: Array<{
    productId: string;
    sku: string;
    quantity: number;
    categoryId: string | null;
    categoryName: string;
    unitPriceCop: number;
    realWeightGrams: number;
    lengthCm: number;
    widthCm: number;
    heightCm: number;
    declaredValueCop: number;
    unitsPerGuide: number;
  }>;
}

function normalizeLocation(value: string): string {
  return value.normalize('NFD').replace(/[\u0300-\u036f]/g, '').trim().replace(/[^a-z0-9]+/gi, ' ').toUpperCase();
}

export async function calculateTariffQuote(input: TariffQuoteInput): Promise<TariffQuoteResult> {
  if (!supabaseAdmin) throw new ShippingTariffError(503, 'El servicio de envíos no está disponible.');

  let destination: DaneShippingDestination | null;
  try {
    destination = await findDaneShippingDestination(input.destinationCode);
  } catch (error) {
    console.error('[Shipping Tariff] DIVIPOLA lookup failed', { message: error instanceof Error ? error.message : 'UNKNOWN' });
    throw new ShippingTariffError(503, 'No fue posible cargar el catálogo de municipios. Intenta de nuevo.');
  }
  if (!destination) throw new ShippingTariffError(422, 'Selecciona un municipio válido de Colombia.', 'DESTINATION_UNAVAILABLE');
  if (input.address && (
    normalizeLocation(input.address.city) !== normalizeLocation(destination.municipality)
    || normalizeLocation(input.address.state) !== normalizeLocation(destination.department)
  )) {
    throw new ShippingTariffError(422, 'El municipio no coincide con la dirección de envío.', 'DESTINATION_MISMATCH');
  }

  const productIds = input.items.map((item) => item.productId);
  const { data: products, error: productsError } = await supabaseAdmin
    .from('products')
    .select('id,sku,price,is_active,category_id,shipping_weight_grams,shipping_length_cm,shipping_width_cm,shipping_height_cm,shipping_declared_value_cop,shipping_units_per_guide')
    .in('id', productIds);
  if (productsError) {
    console.error('[Shipping Tariff] Product lookup failed', { code: productsError.code ?? 'SUPABASE_ERROR' });
    throw new ShippingTariffError(503, 'No fue posible validar los productos del carrito.');
  }
  const productRows = new Map((products ?? []).map((product: any) => [product.id, product]));
  if (productRows.size !== productIds.length) throw new ShippingTariffError(422, 'Uno o más productos no están disponibles para envío.');

  const categoryIds = [...new Set((products ?? []).map((product: any) => product.category_id).filter(Boolean))];
  let categories: any[] = [];
  if (categoryIds.length > 0) {
    const { data, error } = await supabaseAdmin.from('categories').select('id,name').in('id', categoryIds);
    if (error) {
      console.error('[Shipping Tariff] Category lookup failed', { code: error.code ?? 'SUPABASE_ERROR' });
      throw new ShippingTariffError(503, 'No fue posible validar las categorías para el envío.');
    }
    categories = data ?? [];
  }
  const categoryNames = new Map(categories.map((category: any) => [category.id, String(category.name ?? '')]));

  const items: ShippingCalculationItem[] = [];
  const productsSnapshot: TariffQuoteResult['productsSnapshot'] = [];
  let subtotalCop = 0;
  let packageCount = 0;
  for (const item of input.items) {
    const product = productRows.get(item.productId) as any;
    if (!product || product.is_active !== true) throw new ShippingTariffError(422, 'Uno o más productos ya no están disponibles.');
    const unitPriceCop = Number(product.price);
    if (!Number.isFinite(unitPriceCop) || unitPriceCop < 0 || !product.sku) {
      throw new ShippingTariffError(503, 'El precio o SKU de un producto no está disponible para cotizar.');
    }
    const categoryName = categoryNames.get(product.category_id) ?? 'default';
    const realWeightGrams = Number(product.shipping_weight_grams);
    const lengthCm = Number(product.shipping_length_cm);
    const widthCm = Number(product.shipping_width_cm);
    const heightCm = Number(product.shipping_height_cm);
    const declaredValueCop = Number(product.shipping_declared_value_cop);
    const unitsPerGuide = Number(product.shipping_units_per_guide);
    if (![realWeightGrams, lengthCm, widthCm, heightCm, declaredValueCop, unitsPerGuide].every(Number.isFinite)
      || realWeightGrams <= 0 || lengthCm <= 0 || widthCm <= 0 || heightCm <= 0
      || declaredValueCop < 0 || unitsPerGuide <= 0) {
      throw new ShippingTariffError(422, 'El producto no tiene metadatos de envío completos.');
    }
    items.push({ category: categoryName, quantity: item.quantity, unitPriceCop, realWeightGrams });
    productsSnapshot.push({
      productId: product.id,
      sku: String(product.sku),
      quantity: item.quantity,
      categoryId: product.category_id ? String(product.category_id) : null,
      categoryName,
      unitPriceCop,
      realWeightGrams,
      lengthCm,
      widthCm,
      heightCm,
      declaredValueCop,
      unitsPerGuide,
    });
    subtotalCop += unitPriceCop * item.quantity;
    packageCount += item.quantity;
  }

  let calculation: ShippingCalculation;
  try {
    calculation = calcularEnvio({
      ciudadDestino: { ...destination, ruralAddress: input.ruralAddress },
      items,
    });
  } catch (error) {
    throw new ShippingTariffError(422, error instanceof Error ? error.message : 'No fue posible calcular el envío.');
  }
  if (calculation.advertencia) {
    console.warn('[Shipping Tariff] Unmapped destination defaulted to OTRAS', {
      daneCode: destination.daneCode,
      municipality: destination.municipality,
      department: destination.department,
    });
  }

  return {
    destination,
    originCode: tarifasEnvio.origin.shippingCode,
    calculation,
    subtotalCop,
    packageCount,
    billableWeightGrams: calculation.pesoFacturable * 1000,
    estimatedDelivery: {
      minBusinessDays: tarifasEnvio.estimatedDeliveryDays.min,
      maxBusinessDays: tarifasEnvio.estimatedDeliveryDays.max,
    },
    itemsSnapshot: [...input.items].sort((left, right) => left.productId.localeCompare(right.productId)),
    productsSnapshot,
  };
}