# Plan de backfill logístico para A3 en producción

Estado: preparado el 2026-10-21. Ninguna migración ni backfill de producción se ejecutó como parte de este plan.

## Inventario leído

- 135 productos activos en producción; 0 grupos de SKU duplicados.
- Las seis columnas logísticas de A2 aún no existen. Al agregarlas nullable, los 135 productos requerirán valores para `shipping_weight_grams`, `shipping_length_cm`, `shipping_width_cm`, `shipping_height_cm`, `shipping_declared_value_cop` y `shipping_units_per_guide` antes de A3.
- 0 pedidos y 0 filas en `order_items`; no hay filas actuales que requieran backfill de `expires_at`, `idempotency_key`, `request_hash`, `shipping_provider`, `shipping_quote_id`, `shipping_quote_snapshot` ni saneamiento de `product_id`.
- Excepciones actuales de `order_items`: 0 nulos de `product_id`, 0 filas con variante, 0 referencias huérfanas y 0 pares duplicados de pedido/producto.
- `extensions.digest(bytea,text)` está disponible en el esquema `extensions`.
- `shipping_rates` todavía no existe; A3 la crea. La tabla de tarifas se prepara aparte y no se carga durante este backfill.

## Fuente y validación de datos

Completar `output/products_shipping_backfill_template.csv` solo desde el catálogo maestro logístico/compras aprobado. No inferir peso, dimensiones ni valor declarado a partir del nombre, SKU, categoría o imagen.

Antes de actualizar, el futuro script debe rechazar filas con IDs repetidos/desconocidos, CSV incompleto, valores no positivos, `shipping_units_per_guide` distinto de 1 o filas sin correspondencia con el conjunto de productos activos esperado. Debe validar que las seis columnas queden no nulas en los 135 productos, comparar filas actualizadas con filas esperadas y reportar conteos. El pedido de preparar el script ejecutable queda pendiente hasta recibir el CSV completo; no se incluye un script que pueda escribir en esta etapa.

## Orden de ejecución

1. **REQUIERE REVISIÓN:** sacar `20261019000000_production_pending_order_requote.sql` del conjunto que descubre Supabase CLI. A4 define las mismas cuatro firmas y lógica ampliada, además del procesador Wompi base; no ejecutar ambas versiones.
2. **REQUIERE REVISIÓN:** aplicar A1 `20261021000000_production_pending_payment_enum.sql`; el tipo `order_status` existe, pero aún no contiene `pending_payment`, `paid` ni `payment_review`.
3. **SEGURO tras confirmar el estado inmediatamente antes:** aplicar A2 `20261021000100_production_pending_order_columns.sql`, que agrega las columnas nullable actualmente ausentes.
4. **REQUIERE REVISIÓN:** completar el CSV con datos aprobados y ejecutar el futuro backfill transaccional; validar 135 productos completos y guardar reporte/conteos.
5. **REQUIERE REVISIÓN:** repetir los diagnósticos READ ONLY de A3. Exigir cero nulos logísticos, SKU duplicados, `order_items` con variantes/nulos/duplicados/referencias huérfanas. Aprobar formalmente la semántica para filas históricas si aparecen pedidos antes de la ejecución.
6. **RIESGOSO:** aplicar A3 `20261021000200_production_payment_shipping_tables.sql` solo después de la aprobación de backfill y diagnósticos limpios; endurece columnas a `NOT NULL`, añade constraints y crea tablas/RLS.
7. **REQUIERE REVISIÓN:** aplicar A4 `20261021000300_production_requote_rpcs.sql` después de verificar A3, contrato de backend, firmas y ACL.

## Exclusión de 20261019000000

El ledger de producción indicó que `20261019000000` no está aplicada. Para evitar que el despliegue ordenado por timestamp la ejecute antes de A1/A3, archivar ese archivo fuera de `supabase/migrations/` en un cambio de release documentado, por ejemplo bajo `docs/superseded-migrations/20261019000000_production_pending_order_requote.sql`, y dejar constancia de que A4 la supersede. No marcarla como aplicada en `supabase_migrations.schema_migrations`: no se ejecutó. Antes del despliegue, revisar el dry-run/lista de migraciones pendientes y confirmar que contiene únicamente la secuencia aprobada, además de cualquier otra migración independiente expresamente autorizada.

Este documento y el CSV son artefactos de preparación; no aplican SQL ni modifican datos de producción.