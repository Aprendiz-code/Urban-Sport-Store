import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const appSource = readFileSync(new URL('./App.tsx', import.meta.url), 'utf8');
const carouselSource = readFileSync(new URL('./components/ProductCarousel.tsx', import.meta.url), 'utf8');

describe('home brand carousel', () => {
  it('renders brands through the horizontal carousel instead of a fixed grid', () => {
    expect(appSource).toContain('<HorizontalProductCarousel');
    expect(appSource).toContain('autoScroll');
    expect(appSource).toContain('snap-center');
    expect(appSource).not.toContain('lg:grid-cols-6');
  });

  it('starts and cleans up automatic scrolling', () => {
    expect(carouselSource).toContain('startAutoScroll();');
    expect(carouselSource).toContain('stopAutoScroll();');
  });
});
