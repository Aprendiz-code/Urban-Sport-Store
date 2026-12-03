import { describe, expect, it } from 'vitest';
import { calcularEnvio } from '../shipping-calculator';

const destination = (municipality: string, department: string, daneCode: string) => ({
  code: `${daneCode}000`,
  daneCode,
  municipality,
  department,
  type: 'Municipio',
});

describe('calcularEnvio', () => {
  it('cotiza un par a Bogotá en el rango de 1 kg', () => {
    const result = calcularEnvio({
      ciudadDestino: destination('Bogotá D.C.', 'Bogotá D.C.', '11001'),
      items: [{ category: 'Tenis Hombre', quantity: 1, unitPriceCop: 500000 }],
    });

    expect(result).toMatchObject({ zona: 'LOCAL', pesoFacturable: 1, tarifaBase: 8474, seguro: 2000, total: 10474 });
  });

  it('cotiza cuatro pares a Medellín como 1 kg más seguro', () => {
    const result = calcularEnvio({
      ciudadDestino: destination('Medellín', 'Antioquia', '05001'),
      items: [{ category: 'Calzado', quantity: 4, unitPriceCop: 30000 }],
    });

    expect(result).toMatchObject({ zona: 'NACIONAL_1', pesoFacturable: 1, tarifaBase: 18012, seguro: 100, total: 18112 });
  });

  it('redondea cinco pares a Cali a 2 kg', () => {
    const result = calcularEnvio({
      ciudadDestino: destination('Cali', 'Valle del Cauca', '76001'),
      items: [{ category: 'Zapatillas', quantity: 5, unitPriceCop: 25000 }],
    });

    expect(result).toMatchObject({ zona: 'NACIONAL_1', pesoFacturable: 2, tarifaBase: 18012, seguro: 125, total: 18137 });
  });

  it('redondea nueve pares a Bogotá a 3 kg', () => {
    const result = calcularEnvio({
      ciudadDestino: destination('Bogotá D.C.', 'Bogotá D.C.', '11001'),
      items: [{ category: 'Tenis Mujer', quantity: 9, unitPriceCop: 15000 }],
    });

    expect(result).toMatchObject({ zona: 'LOCAL', pesoFacturable: 3, tarifaBase: 15267, seguro: 175, total: 15442 });
  });

  it('calcula el seguro solo sobre el excedente de $100.000', () => {
    const result = calcularEnvio({
      ciudadDestino: destination('Bogotá D.C.', 'Bogotá D.C.', '11001'),
      items: [{ category: 'Tenis', quantity: 1, unitPriceCop: 500000 }],
    });

    expect(result.seguro).toBe(2000);
  });

  it('uses OTRAS for a municipality without an explicit zone entry', () => {
    const result = calcularEnvio({
      ciudadDestino: destination('Pereira Rural', 'Risaralda', '66001'),
      items: [{ category: 'Accesorios', quantity: 1, unitPriceCop: 50000 }],
    });

    expect(result).toMatchObject({ zona: 'OTRAS', tarifaBase: 28196, total: 28196 });
    expect(result.advertencia).toContain('se aplicó OTRAS');
  });

  it('aplica el adicional de 30-50 kg y respeta el tope de 50 kg', () => {
    const bogota = destination('Bogotá D.C.', 'Bogotá D.C.', '11001');
    const at31 = calcularEnvio({ ciudadDestino: bogota, items: [{ category: 'Tenis', quantity: 124, unitPriceCop: 10000 }] });
    const at49 = calcularEnvio({ ciudadDestino: bogota, items: [{ category: 'Tenis', quantity: 196, unitPriceCop: 10000 }] });

    expect(at31.pesoFacturable).toBe(31);
    expect(at31.tarifaBase).toBe(23636);
    expect(at49.pesoFacturable).toBe(49);
    expect(at49.tarifaBase).toBe(33896);
  });

  it('usa tarifa fija a 50 kg y el adicional mayor a 50 kg', () => {
    const bogota = destination('Bogotá D.C.', 'Bogotá D.C.', '11001');
    const at50 = calcularEnvio({ ciudadDestino: bogota, items: [{ category: 'Tenis', quantity: 200, unitPriceCop: 10000 }] });
    const at51 = calcularEnvio({ ciudadDestino: bogota, items: [{ category: 'Tenis', quantity: 204, unitPriceCop: 10000 }] });

    expect(at50.pesoFacturable).toBe(50);
    expect(at50.tarifaBase).toBe(33896);
    expect(at51.pesoFacturable).toBe(51);
    expect(at51.tarifaBase).toBe(34531);
  });

  it('returns advisor-only without exposing a price for non-urban destinations', () => {
    const result = calcularEnvio({
      ciudadDestino: { ...destination('La Chorrera', 'Amazonas', '91405'), type: 'Área no municipalizada' },
      items: [{ category: 'Tenis', quantity: 1, unitPriceCop: 50000 }],
    });

    expect(result).toMatchObject({ zona: 'ESPECIAL', requiereAsesor: true, tarifaBase: null, seguro: null, total: null });
  });
});