export interface DaneShippingDestination {
  code: string;
  daneCode: string;
  department: string;
  municipality: string;
  type: string;
}

interface DaneRow {
  cod_mpio?: unknown;
  nom_mpio?: unknown;
  dpto?: unknown;
  tipo_municipio?: unknown;
}

const DANE_DIVIPOLA_URL = 'https://www.datos.gov.co/resource/gdxc-w37w.json?$limit=1500&$select=cod_mpio,nom_mpio,dpto,tipo_municipio&$order=nom_mpio';
const CACHE_TTL_MS = 12 * 60 * 60 * 1000;
let cached: { expiresAt: number; destinations: DaneShippingDestination[] } | null = null;

function titleCase(value: string): string {
  const particles = new Set(['de', 'del', 'la', 'las', 'los', 'y']);
  return value.toLocaleLowerCase('es-CO').split(/\s+/).map((part, index) => {
    if (index > 0 && particles.has(part)) return part;
    return part.replace(/^\p{L}/u, (letter) => letter.toLocaleUpperCase('es-CO'));
  }).join(' ').replace(/\bd\.c\./gi, 'D.C.');
}

export async function listDaneShippingDestinations(): Promise<DaneShippingDestination[]> {
  if (cached && cached.expiresAt > Date.now()) return cached.destinations;

  const response = await fetch(DANE_DIVIPOLA_URL, {
    headers: { Accept: 'application/json' },
    signal: AbortSignal.timeout(8000),
  });
  if (!response.ok) throw new Error(`DANE respondió ${response.status}.`);

  const rows: unknown = await response.json();
  if (!Array.isArray(rows) || rows.length < 1000) throw new Error('El catálogo DIVIPOLA está incompleto.');

  const destinations = rows.map((value: DaneRow) => {
    const daneCode = typeof value.cod_mpio === 'string' ? value.cod_mpio.trim() : '';
    const municipality = typeof value.nom_mpio === 'string' ? value.nom_mpio.trim() : '';
    const department = typeof value.dpto === 'string' ? value.dpto.trim() : '';
    const type = typeof value.tipo_municipio === 'string' ? value.tipo_municipio.trim() : '';
    if (!/^\d{5}$/.test(daneCode) || !municipality || !department || !type) return null;
    return {
      code: `${daneCode}000`,
      daneCode,
      department: titleCase(department),
      municipality: titleCase(municipality),
      type: titleCase(type),
    };
  }).filter((value): value is DaneShippingDestination => value !== null)
    .sort((left, right) => left.department.localeCompare(right.department, 'es')
      || left.municipality.localeCompare(right.municipality, 'es'));

  if (destinations.length < 1000) throw new Error('El catálogo DIVIPOLA contiene destinos inválidos.');
  cached = { expiresAt: Date.now() + CACHE_TTL_MS, destinations };
  return destinations;
}

export async function findDaneShippingDestination(code: string): Promise<DaneShippingDestination | null> {
  const destinations = await listDaneShippingDestinations();
  return destinations.find((destination) => destination.code === code) ?? null;
}