import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const carouselSource = readFileSync(new URL('./components/ProductCarousel.tsx', import.meta.url), 'utf8');

describe('Production visual and legal updates', () => {
  it('renders the brand logos through a continuous horizontal carousel', () => {
    expect(appSource).toContain('<HorizontalProductCarousel');
    expect(appSource).toContain('home-brands-carousel');
    expect(appSource).toContain('continuous');
    expect(carouselSource).toContain('startAutoScroll();');
    expect(carouselSource).toContain('stopAutoScroll();');
    expect(carouselSource).toContain('direction * 0.8');
  });

  it('removes pending copy and accurately names data rights and contact path', () => {
    expect(appSource).not.toContain('Configuración pendiente');
    expect(appSource).toContain('<h3>Información del producto</h3>');
    expect(appSource).toContain('Explorar catálogo');
    expect(appSource).toContain('view === "privacy" || view === "terms" || view === "shipping" || view === "returns" || view === "contact"');
    expect(appSource).toContain('Ley 1581 de 2012');
    expect(appSource).toContain('Superintendencia de Industria y Comercio');
  });
});