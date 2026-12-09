import { describe, expect, it } from 'vitest';
import { normalizeCatalogText, productMatchesCatalogSection } from './category-service';

describe('catalog section matching', () => {
  it('normalizes accented catalog section names', () => {
    expect(normalizeCatalogText('Tenis Mujer')).toBe('tenis mujer');
  });

  it('includes women references by catalog section, category, or gender', () => {
    expect(productMatchesCatalogSection({ catalogSection: 'Tenis Mujer' }, 'Tenis Mujer')).toBe(true);
    expect(productMatchesCatalogSection({ category: 'Tenis Mujer' }, 'Tenis Mujer')).toBe(true);
    expect(productMatchesCatalogSection({ gender: 'Mujer' }, 'Tenis Mujer')).toBe(true);
    expect(productMatchesCatalogSection({ subcategory: 'Zapatillas Mujer' }, 'Tenis Mujer')).toBe(true);
  });

  it('does not include other catalog sections', () => {
    expect(productMatchesCatalogSection({ catalogSection: 'Tenis Hombre', category: 'Running' }, 'Tenis Mujer')).toBe(false);
  });
});
