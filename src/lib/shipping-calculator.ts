import tarifasEnvio from '../../tarifas-envio.json' with { type: 'json' };
import zonasEnvio from '../../zonas-envio.json' with { type: 'json' };

export type ShippingZone = 'LOCAL' | 'REGIONAL' | 'NACIONAL_1' | 'ZONAL' | 'OTRAS' | 'ESPECIAL';

export interface ShippingDestinationInput {
  code: string;
  daneCode?: string;
  department: string;
  municipality: string;
  type?: string;
  ruralAddress?: boolean;
}

export interface ShippingCalculationItem {
  category: string;
  quantity: number;
  unitPriceCop: number;
  realWeightGrams?: number;
}

export interface ShippingCalculation {
  zona: ShippingZone;
  pesoFacturable: number;
  tarifaBase: number | null;
  seguro: number | null;
  total: number | null;
  requiereAsesor: boolean;
  advertencia?: string;
  desglose: {
    ciudad: string;
    departamento: string;
    subtotalProductosCop: number;
    pesoRealKg: number;
    pesoEmpaqueKg: number;
    seguroUmbralCop: number;
    seguroPorcentaje: number;
    categoriaTarifaria: string;
  };
}

type ShippingConfiguration = typeof tarifasEnvio;
type ZoneConfiguration = typeof zonasEnvio;

const DEFAULT_ZONES: ZoneConfiguration = zonasEnvio;
const DEFAULT_TARIFFS: ShippingConfiguration = tarifasEnvio;

function normalize(value: string): string {
  return value.normalize('NFD').replace(/[\u0300-\u036f]/g, '')
    .replace(/[^A-Z0-9]+/gi, ' ').trim().replace(/\s+/g, ' ').toUpperCase();
}

function matchesLocation(
  entry: { department: string; municipality: string },
  destination: ShippingDestinationInput,
): boolean {
  return normalize(entry.department) === normalize(destination.department)
    && normalize(entry.municipality) === normalize(destination.municipality);
}

function getZone(destination: ShippingDestinationInput, config: ZoneConfiguration): { zone: ShippingZone; known: boolean } {
  const entries = config.zoneMunicipalities as Record<ShippingZone, Array<{ department: string; municipality: string }>>;
  const precedence: ShippingZone[] = ['LOCAL', 'REGIONAL', 'NACIONAL_1', 'ZONAL', 'ESPECIAL'];
  for (const zone of precedence) {
    if (entries[zone]?.some((entry) => matchesLocation(entry, destination))) return { zone, known: true };
  }

  const departmentDefaults = config.departmentDefaults as Record<string, ShippingZone>;
  const departmentZone = Object.entries(departmentDefaults).find(([department]) => (
    normalize(department) === normalize(destination.department)
  ))?.[1];
  return departmentZone ? { zone: departmentZone, known: true } : { zone: 'OTRAS', known: false };
}

export function getConfiguredUnitWeightGrams(category: string, config: ShippingConfiguration = DEFAULT_TARIFFS): number {
  const weights = config.categoryWeightsKg as Record<string, number>;
  const normalizedCategory = normalize(category);
  const matchingKey = Object.keys(weights)
    .filter((key) => key !== 'default')
    .sort((left, right) => right.length - left.length)
    .find((key) => normalizedCategory.includes(normalize(key)));
  const weightKg = weights[matchingKey ?? 'default'];
  if (!Number.isFinite(weightKg) || weightKg <= 0) throw new Error('El peso configurado por categoría no es válido.');
  return Math.round(weightKg * 1000);
}

function getBaseRate(weightKg: number, zone: ShippingZone, config: ShippingConfiguration): { amount: number; band: string } {
  const rateAt = (record: { rates: Record<ShippingZone, number> } | Record<ShippingZone, number>) => (
    'rates' in record ? record.rates[zone] : record[zone]
  );

  if (weightKg <= 30) {
    const band = config.weightBands.find((candidate) => weightKg >= candidate.minKg && weightKg <= candidate.maxKg);
    if (!band) throw new Error(`No hay tarifa configurada para ${weightKg} kg.`);
    return { amount: rateAt(band), band: `${band.minKg}-${band.maxKg} kg` };
  }
  if (weightKg === 50) return { amount: rateAt(config.rateAt50Kg), band: '50 kg' };
  if (weightKg < 50) {
    const rate30 = rateAt(config.weightBands[config.weightBands.length - 1]);
    const add30To50 = rateAt(config.additionalKgBetween30And50);
    const rate50 = rateAt(config.rateAt50Kg);
    return { amount: Math.min(rate50, rate30 + (weightKg - 30) * add30To50), band: '31-49 kg' };
  }
  return {
    amount: rateAt(config.rateAt50Kg) + (weightKg - 50) * rateAt(config.additionalKgAbove50),
    band: '>50 kg',
  };
}

export function calcularEnvio(
  input: { ciudadDestino: ShippingDestinationInput; items: readonly ShippingCalculationItem[] },
  config: ShippingConfiguration = DEFAULT_TARIFFS,
  zoneConfig: ZoneConfiguration = DEFAULT_ZONES,
): ShippingCalculation {
  const { ciudadDestino, items } = input;
  if (!items.length) throw new Error('Agrega productos para calcular el envío.');

  const { zone, known } = getZone(ciudadDestino, zoneConfig);
  let totalWeightGrams = Math.round(config.packagingWeightKg * 1000);
  let subtotalProductosCop = 0;
  for (const item of items) {
    if (!Number.isSafeInteger(item.quantity) || item.quantity < 1
      || !Number.isFinite(item.unitPriceCop) || item.unitPriceCop < 0) {
      throw new Error('Los productos tienen datos de cantidad o precio inválidos.');
    }
    const realWeightGrams = item.realWeightGrams ?? getConfiguredUnitWeightGrams(item.category, config);
    totalWeightGrams += realWeightGrams * item.quantity;
    subtotalProductosCop += item.unitPriceCop * item.quantity;
  }

  const pesoRealKg = totalWeightGrams / 1000;
  const pesoFacturable = Math.max(1, Math.ceil(totalWeightGrams / 1000));
  const advisorConfig = zoneConfig.consultWithAdvisor as {
    nonMunicipalAreaTypes: string[];
    municipalities: Array<{ department: string; municipality: string }>;
    ruralAddressNeedsAdvisor: boolean;
  };
  const requiresAdvisor = Boolean(
    advisorConfig.nonMunicipalAreaTypes.some((type) => normalize(type) === normalize(ciudadDestino.type ?? ''))
    || advisorConfig.municipalities.some((entry) => matchesLocation(entry, ciudadDestino))
    || (advisorConfig.ruralAddressNeedsAdvisor && ciudadDestino.ruralAddress),
  );

  if (requiresAdvisor) {
    return {
      zona: zone,
      pesoFacturable,
      tarifaBase: null,
      seguro: null,
      total: null,
      requiereAsesor: true,
      desglose: {
        ciudad: ciudadDestino.municipality,
        departamento: ciudadDestino.department,
        subtotalProductosCop,
        pesoRealKg,
        pesoEmpaqueKg: config.packagingWeightKg,
        seguroUmbralCop: config.insurance.thresholdCop,
        seguroPorcentaje: config.insurance.percentage,
        categoriaTarifaria: 'Consulta con un asesor',
      },
    };
  }

  const baseRate = getBaseRate(pesoFacturable, zone, config);
  const seguro = config.insurance.percentage * Math.max(0, subtotalProductosCop - config.insurance.thresholdCop);
  return {
    zona: zone,
    pesoFacturable,
    tarifaBase: baseRate.amount,
    seguro,
    total: Math.round(baseRate.amount + seguro),
    requiereAsesor: false,
    ...(!known ? { advertencia: 'Destino no incluido en zonas-envio.json; se aplicó OTRAS.' } : {}),
    desglose: {
      ciudad: ciudadDestino.municipality,
      departamento: ciudadDestino.department,
      subtotalProductosCop,
      pesoRealKg,
      pesoEmpaqueKg: config.packagingWeightKg,
      seguroUmbralCop: config.insurance.thresholdCop,
      seguroPorcentaje: config.insurance.percentage,
      categoriaTarifaria: baseRate.band,
    },
  };
}