# Cotizador automático de envíos

## Plataforma detectada

Urban Sport Store es una tienda custom basada en React/Vite, API HTTP propia sobre Vercel Functions y Supabase/Postgres. No usa Shopify, WooCommerce, Tiendanube ni PrestaShop; por eso la integración usa las rutas `/api/shipping/*` y el RPC `create_pending_order` ya existente.

## Archivos principales

- `tarifas-envio.json`: precios y pesos editables.
- `zonas-envio.json`: clasificación de municipios por zona.
- `src/lib/shipping-calculator.ts`: cálculo puro y pruebas unitarias.
- `lib/server/dane-divipola.ts`: catálogo DANE/DIVIPOLA cacheado.
- `lib/server/shipping-tariff-service.ts`: consulta Supabase y cálculo validado en servidor.
- `api/shipping/destinations.ts`: lista pública de destinos.
- `api/shipping/estimate.ts`: estimación pública para el carrito.
- `api/shipping/quotes.ts`: cotización autenticada persistida para checkout.
- `src/app/App.tsx`: carrito, checkout y estados visuales.
- `scripts/test-shipping-calculator.mjs`: comparación local de 10 ciudades.
- `supabase/migrations/20261202120000_configured_shipping_tariff_quotes.sql`: migración preparada, todavía no aplicada.

## Uso

1. Instalar dependencias existentes del proyecto:

   ```powershell
   npx.cmd --no-install
   ```

2. Ejecutar pruebas unitarias y API:

   ```powershell
   npx.cmd --no-install vitest run src/lib/__tests__/shipping-calculator.test.ts src/lib/__tests__/order-service.test.ts
   cd api
   npx.cmd --no-install vitest run test/shipping-quotes.test.ts
   ```

3. Comparar 10 ciudades:

   ```powershell
   npm run shipping:test
   ```

4. Para aplicar Supabase en el ambiente autorizado, revisar y ejecutar después la migración:

   ```text
   supabase/migrations/20261202120000_configured_shipping_tariff_quotes.sql
   ```

   No ejecutar ni desplegar hasta validar el esquema actual contra esa migración.

## Integración

- El carrito consulta `POST /api/shipping/estimate` al cambiar destino, cantidad o zona rural.
- El checkout consulta `POST /api/shipping/quotes`, requiere sesión y persiste una cotización con vigencia.
- `POST /api/orders` exige `shippingQuoteId`; el servidor vuelve a validar precio de productos, peso, categoría, seguro, domicilio y stock.
- Los precios de envío no se toman del navegador ni del payload del cliente.
- El valor contra entrega usa el mismo `total` calculado y almacenado por el backend.

## Supuestos por verificar

- La clasificación municipal es inicial y debe compararse con la tabla de poblaciones de Coordinadora desde Bogotá.
- Los destinos rurales y áreas no municipalizadas deben quedar bajo `Consulta con un asesor` hasta confirmar cobertura.
- `categoryWeightsKg` asigna pesos por palabras de categoría. Debe revisar los nombres reales de categorías.
- El peso facturable suma el peso unitario y redondea hacia arriba al kilogramo completo.
- `PESO_EMPAQUE_KG` se conserva en las dos tablas; actualmente es `0`.
- El seguro es `0.005 × max(subtotal - 100000, 0)` y se redondea al peso COP al final.
- El origen fijo es Bogotá D.C.
- El catálogo DANE proviene de Datos Abiertos y se cachea 12 horas; el campo usado por el sistema es el código DIVIPOLA de 8 dígitos.

## Casos probados

- 1 par a Bogotá: $8.474 base más seguro según subtotal.
- 4 pares a Medellín: 1 kg y $18.012 base.
- 5 pares a Cali: 2 kg y $18.012 base.
- 9 pares a Bogotá: 3 kg y $15.267 base.
- Pedido de $500.000: seguro de $2.000.
- Límites de 31, 49, 50 y 51 kg cubiertos por pruebas unitarias.
