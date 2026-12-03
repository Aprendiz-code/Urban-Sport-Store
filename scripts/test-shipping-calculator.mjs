import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const rates = JSON.parse(fs.readFileSync(path.join(root, 'tarifas-envio.json'), 'utf8'));
const zones = JSON.parse(fs.readFileSync(path.join(root, 'zonas-envio.json'), 'utf8'));

const norm = (value) => value.normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/gi, ' ').trim().replace(/\s+/g, ' ').toUpperCase();

function resolveZone(destination) {
  for (const zone of ['LOCAL', 'REGIONAL', 'NACIONAL_1', 'ZONAL', 'ESPECIAL']) {
    const entries = zones.zoneMunicipalities[zone];
    if (entries.some((entry) => norm(entry.department) === norm(destination.department)
      && norm(entry.municipality) === norm(destination.municipality))) return zone;
  }
  return 'OTRAS';
}

function resolveBaseRate(weightKg, zone) {
  if (weightKg <= 30) {
    const band = rates.weightBands.find((item) => weightKg >= item.minKg && weightKg <= item.maxKg);
    return band ? band.rates[zone] : null;
  }
  if (weightKg === 50) return rates.rateAt50Kg[zone];
  if (weightKg < 50) {
    const band30 = rates.weightBands[rates.weightBands.length - 1].rates[zone];
    const fixed50 = rates.rateAt50Kg[zone];
    return Math.min(fixed50, band30 + (weightKg - 30) * rates.additionalKgBetween30And50[zone]);
  }
  return rates.rateAt50Kg[zone] + (weightKg - 50) * rates.additionalKgAbove50[zone];
}

function calculate(destination, pairs, subtotalCop) {
  const weightKg = Math.max(1, Math.ceil(pairs * 0.25));
  const zone = resolveZone(destination);
  const base = resolveBaseRate(weightKg, zone);
  const insurance = 0.005 * Math.max(0, subtotalCop - 100000);
  return { zone, weightKg, base, insurance: Math.round(insurance), total: base === null ? null : Math.round(base + insurance) };
}

const cases = [
  { department: 'Bogotá D.C.', municipality: 'Bogotá D.C.', pairs: 1, subtotalCop: 500000 },
  { department: 'Cundinamarca', municipality: 'Chía', pairs: 4, subtotalCop: 100000 },
  { department: 'Antioquia', municipality: 'Medellín', pairs: 4, subtotalCop: 120000 },
  { department: 'Valle del Cauca', municipality: 'Cali', pairs: 5, subtotalCop: 125000 },
  { department: 'Atlántico', municipality: 'Barranquilla', pairs: 6, subtotalCop: 300000 },
  { department: 'Córdoba', municipality: 'Montería', pairs: 2, subtotalCop: 80000 },
  { department: 'Amazonas', municipality: 'Leticia', pairs: 1, subtotalCop: 50000 },
  { department: 'Guainía', municipality: 'Inírida', pairs: 3, subtotalCop: 150000 },
  { department: 'Vichada', municipality: 'Puerto Carreño', pairs: 9, subtotalCop: 450000 },
  { department: 'Cauca', municipality: 'Popayán', pairs: 8, subtotalCop: 400000 },
];

console.log('Ciudad | Departamento | Zona | Peso facturable | Tarifa base | Seguro | Total');
console.log('--- | --- | --- | ---: | ---: | ---: | ---:');
for (const item of cases) {
  const result = calculate(item, item.pairs, item.subtotalCop);
  const format = (value) => value === null ? 'Consulta con un asesor' : new Intl.NumberFormat('es-CO', { style: 'currency', currency: 'COP', maximumFractionDigits: 0 }).format(value);
  console.log(`${item.municipality} | ${item.department} | ${result.zone} | ${result.weightKg} kg | ${format(result.base)} | ${format(result.insurance)} | ${format(result.total)}`);
}
