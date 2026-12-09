<!-- CANDIDATO RUTA A - REQUIERE REVISIÓN Y APROBACIÓN ANTES DE APLICAR -->

# Ruta A: diagnosticos READ ONLY para backfill

Este archivo contiene consultas de diagnostico solamente. No las ejecuta. Cada bloque debe correrse por separado en staging, dentro de una transaccion de solo lectura. No sustituirlas por consultas de escritura.

## Orders: columnas de A2

```sql
BEGIN TRANSACTION READ ONLY;
SELECT status, count(*) AS total,
       count(*) FILTER (WHERE expires_at IS NULL) AS missing_expiry,
       count(*) FILTER (WHERE idempotency_key IS NULL) AS missing_idempotency_key,
       count(*) FILTER (WHERE request_hash IS NULL) AS missing_request_hash,
       min(created_at) AS oldest_created_at,
       max(created_at) AS newest_created_at
FROM public.orders
GROUP BY status
ORDER BY status;
COMMIT;
```

Propuesta de expiry historico: `created_at + interval '24 hours'`. Las ordenes historicas no se convierten automaticamente a `pending_payment`; expiradas/no clasificadas quedan fuera del flujo nuevo. El backfill real requiere aprobacion separada.

```sql
BEGIN TRANSACTION READ ONLY;
SELECT id, status, created_at,
       created_at + interval '24 hours' AS proposed_expires_at,
       payment_status
FROM public.orders
WHERE expires_at IS NULL
ORDER BY created_at
LIMIT 200;
COMMIT;
```

Las claves UUID que se generen para filas antiguas seran identificadores tecnicos nuevos, no claves de idempotencia originales. No deben anunciarse como replay seguro de solicitudes historicas.

## Verificar soporte de digest

```sql
BEGIN TRANSACTION READ ONLY;
SELECT extname, extnamespace::regnamespace AS extension_schema
FROM pg_catalog.pg_extension
WHERE extname = 'pgcrypto';
SELECT to_regprocedure('extensions.digest(bytea,text)') AS extensions_digest,
       to_regprocedure('public.digest(bytea,text)') AS public_digest;
COMMIT;
```

El hash historico solo puede ser una huella versionada de datos persistidos/canonicos; no reconstruye el payload original. No proceder si no se ha aprobado la semantica del hash y su funcion disponible.

## Products: metadatos de envio

```sql
BEGIN TRANSACTION READ ONLY;
SELECT count(*) AS products,
       count(*) FILTER (WHERE shipping_weight_grams IS NULL) AS missing_weight,
       count(*) FILTER (WHERE shipping_length_cm IS NULL) AS missing_length,
       count(*) FILTER (WHERE shipping_width_cm IS NULL) AS missing_width,
       count(*) FILTER (WHERE shipping_height_cm IS NULL) AS missing_height,
       count(*) FILTER (WHERE shipping_declared_value_cop IS NULL) AS missing_declared_value,
       count(*) FILTER (WHERE shipping_units_per_guide IS NULL) AS missing_units
FROM public.products;
SELECT sku, count(*) AS rows
FROM public.products
GROUP BY sku
HAVING count(*) > 1
ORDER BY sku;
SELECT count(*) AS invalid_shipping_values
FROM public.products
WHERE (shipping_weight_grams IS NOT NULL AND shipping_weight_grams <= 0)
   OR (shipping_length_cm IS NOT NULL AND shipping_length_cm <= 0)
   OR (shipping_width_cm IS NOT NULL AND shipping_width_cm <= 0)
   OR (shipping_height_cm IS NOT NULL AND shipping_height_cm <= 0)
   OR (shipping_declared_value_cop IS NOT NULL AND shipping_declared_value_cop <= 0)
   OR (shipping_units_per_guide IS NOT NULL AND shipping_units_per_guide <> 1);
COMMIT;
```

La fuente de carga debe ser el catalogo maestro de logistica/compras, con SKU univoco y aprobacion nominal. No inferir dimensiones, peso o valor desde nombre, categoria o imagen.

## Order items: excepciones antes de A3

```sql
BEGIN TRANSACTION READ ONLY;
SELECT count(*) AS null_product_id
FROM public.order_items
WHERE product_id IS NULL;
SELECT order_id, product_id, count(*) AS duplicate_rows,
       sum(quantity) AS combined_quantity
FROM public.order_items
WHERE product_id IS NOT NULL
GROUP BY order_id, product_id
HAVING count(*) > 1
ORDER BY order_id, product_id;
SELECT count(*) AS rows_with_variant
FROM public.order_items
WHERE variant_id IS NOT NULL;
SELECT variant_id, count(*) AS row_count
FROM public.order_items
WHERE variant_id IS NOT NULL
GROUP BY variant_id
ORDER BY variant_id;
SELECT count(*) AS missing_order_references
FROM public.order_items item
LEFT JOIN public.orders o ON o.id = item.order_id
WHERE o.id IS NULL;
SELECT count(*) AS missing_product_references
FROM public.order_items item
LEFT JOIN public.products p ON p.id = item.product_id
WHERE item.product_id IS NOT NULL AND p.id IS NULL;
COMMIT;
```

A3 no debe aplicarse hasta que los nulos, duplicados, variantes y referencias huerfanas tengan remediacion aprobada y el diagnostico vuelva a cero excepciones.

## Rates: validacion previa

```sql
BEGIN TRANSACTION READ ONLY;
SELECT count(*) AS rates,
       count(*) FILTER (WHERE is_active) AS active_rates,
       count(*) FILTER (WHERE valid_until < current_date) AS expired_rates,
       count(*) FILTER (WHERE valid_from > valid_until) AS invalid_vigency
FROM public.shipping_rates;
SELECT carrier, origin_code, destination_code,
       min_billable_weight_grams, max_billable_weight_grams,
       valid_from, valid_until, count(*) AS duplicates
FROM public.shipping_rates
GROUP BY carrier, origin_code, destination_code,
         min_billable_weight_grams, max_billable_weight_grams,
         valid_from, valid_until
HAVING count(*) > 1;
COMMIT;
```
