import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { STORE_CONFIG } from './store-config';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const sourceRoot = fileURLToPath(new URL('../', import.meta.url));
const repositoryRoot = fileURLToPath(new URL('../../', import.meta.url));

function getPublicSourceFiles(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) return getPublicSourceFiles(path);
    if (!/\.(tsx?|jsx?|html|css)$/.test(entry.name) || /\.(test|spec)\./.test(entry.name)) return [];
    return [path];
  });
}

describe('legal page content', () => {
  it('uses the confirmed legal and contact details, leaving unknown fields empty', () => {
    expect(STORE_CONFIG.responsibleName).toBe('');
    expect(STORE_CONFIG.responsibleAddress).toBe('');
    expect(STORE_CONFIG.nit).toBe('1.125.249.977-5');
    expect(STORE_CONFIG.contactEmail).toBe('urbansportstore@outlook.com');
    expect(STORE_CONFIG.contactPhone).toBe('3157760273');
    expect(STORE_CONFIG.whatsappUrl).toBe('https://wa.me/573157760273');
  });

  it('describes the responsible party, data use, providers, and legal basis', () => {
    expect(appSource).toContain('persona natural, titular de la tienda Urban Sport Store, NIT ${STORE_CONFIG.nit}');
    expect(appSource).toContain('Ley 1581 de 2012');
    expect(appSource).toContain('Recibe novedades');
    expect(appSource).toContain('Puedes solicitar la baja de ese envío');
    expect(appSource).toContain('Wompi procesa los pagos');
    expect(appSource).toContain('Supabase aloja la base de datos');
    expect(appSource).toContain('no utiliza analítica ni publicidad de terceros ni cookies de seguimiento');
    expect(appSource).toContain('registro local de auditoría mediante localStorage');
    expect(appSource).toContain('responsibleAddress &&');
  });

  it('links the public cookie policy and renders the contact channels', () => {
    expect(appSource).toContain('if (pathname === "/politica-de-cookies-y-almacenamiento-local") return "cookies";');
    expect(appSource).toContain('cookies: STORE_CONFIG.cookiePolicyPath');
    expect(appSource).toContain('href={`mailto:${STORE_CONFIG.contactEmail}`}');
    expect(appSource).toContain('href={STORE_CONFIG.whatsappUrl}');
    expect(appSource).toContain('<LegalPage kind={view} onNavigate={navigate} />');
  });

  it('contains no placeholders or draft labels in public source text', () => {
    const publicFiles = [
      ...getPublicSourceFiles(sourceRoot),
      ...(existsSync(join(repositoryRoot, 'public')) ? getPublicSourceFiles(join(repositoryRoot, 'public')) : []),
      join(repositoryRoot, 'index.html'),
    ].filter(existsSync);
    const forbiddenMarkers = [
      ['TODO', '_'].join(''),
      ['[COMPLE', 'TAR]'].join(''),
      ['Configuración', 'pendiente'].join(' '),
    ];
    const violations = publicFiles.flatMap((path) => {
      const content = readFileSync(path, 'utf8');
      return forbiddenMarkers.some((marker) => content.includes(marker)) ? [path] : [];
    });

    expect(violations).toEqual([]);
  });
});