# Migraciones remotas recuperadas desde Git

**Uso:** evidencia historica; no ejecutar. Los bloques siguientes son una transcripcion legible del SQL recuperado con `git show`; se comparo la secuencia de instrucciones ignorando comentarios y espacios. Para la fuente byte a byte, usar el blob Git y su hash indicados abajo.

## Procedencia

| Version | Archivo historico | Commit de origen | Hash de blob Git |
|---|---|---|---|
| `20261121151806` | `20261121151806_revoke_client_payment_read.sql` | `94bb9d75b8f02d01ed8ee6b71c79a7d5873e86f3` | `4d621e6b05e48e417288a56e0eb9cc14270d68fd` |
| `20261124171150` | `20261124171150_order_variant_snapshots.sql` | `94bb9d75b8f02d01ed8ee6b71c79a7d5873e86f3` | `748dbf0003c60715443855f25d96e694c2d620f7` |

Asunto del commit: `chore: reconcile and split product variant migrations`. Padre: `7121c8bea1fb5edf433475171b5995a80345efb4`. Los hashes identifican blobs Git; no son hashes observados en el ledger remoto.

## Advertencia de confianza

La migracion `20261121151806` lleva en su propio encabezado la etiqueta **BORRADOR — NO APROBADO PARA PRODUCCION**. Su inclusion en el ledger reportado no elimina esa advertencia ni prueba que el SQL recuperado sea el SQL que se aplico.

Para ambas versiones, Git demuestra que el contenido existia en ese commit. No demuestra aprobacion, ejecucion, integridad frente a un artefacto de release, identidad del operador ni equivalencia con la base. No se ha comparado un hash del SQL ejecutado porque el ledger no conserva ese dato. La migracion `20261124171150` tambien aparece sin los objetos de snapshot esperados en el esquema reconciliado.

## SQL recuperado: `20261121151806_revoke_client_payment_read.sql`

```sql
-- BORRADOR — NO APROBADO PARA PRODUCCIÓN
-- Revisión de grants de lectura directa en payments y payment_attempts.
-- No es una migración. No ejecutar contra producción.
--
-- Revoca SELECT de tabla y, por separado, SELECT explícito por columna.
-- No modifica RLS, propietarios, funciones, permisos de escritura ni otras tablas.
-- No revoca grants de service_role: el acceso SELECT de servidor observado
-- y los EXECUTE de RPC quedan intactos.
--
-- Los chequeos finales consideran permisos efectivos, incluidos PUBLIC y
-- membresías heredadas. Si una membresía concede acceso residual, el DO falla
-- y la transacción completa debe revertirse; este borrador no cambia roles
-- heredados ni sus grants.

BEGIN;
REVOKE SELECT ON TABLE public.payments
  FROM PUBLIC, anon, authenticated;
REVOKE SELECT (
  id,
  order_id,
  payment_provider,
  status,
  amount,
  currency,
  created_at
) ON TABLE public.payments
  FROM PUBLIC, anon, authenticated;
REVOKE SELECT ON TABLE public.payment_attempts
  FROM PUBLIC, anon, authenticated;
REVOKE SELECT (
  id,
  order_id,
  payment_id,
  reference,
  attempt_number,
  status,
  transaction_id,
  expected_amount,
  currency,
  session_state,
  session_claim_token,
  session_claim_expires_at,
  checkout_url,
  checkout_expires_at,
  session_created_at,
  session_error_code,
  created_at,
  updated_at,
  provider_session_id,
  provider_session_type,
  provider_session_expires_at
) ON TABLE public.payment_attempts
  FROM PUBLIC, anon, authenticated;
DO $$
DECLARE
  client_role text;
  target_table regclass;
BEGIN
  FOREACH client_role IN ARRAY ARRAY['anon', 'authenticated'] LOOP
    FOREACH target_table IN ARRAY ARRAY[
      'public.payments'::regclass,
      'public.payment_attempts'::regclass
    ] LOOP
      IF has_table_privilege(client_role, target_table, 'SELECT')
         OR has_any_column_privilege(client_role, target_table, 'SELECT') THEN
        RAISE EXCEPTION
          'Residual effective SELECT for role % on % (possibly inherited); transaction must roll back',
          client_role, target_table;
      END IF;
    END LOOP;
  END LOOP;

  IF NOT has_table_privilege('service_role', 'public.payments', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.payment_attempts', 'SELECT') THEN
    RAISE EXCEPTION
      'Observed service_role table SELECT is missing; transaction must roll back';
  END IF;
END
$$;
COMMIT;
```

## SQL recuperado: `20261124171150_order_variant_snapshots.sql`

```sql
BEGIN;

ALTER TABLE public.order_items
        ADD COLUMN size text,
        ADD COLUMN color_name text;

ALTER TABLE public.orders
        ADD COLUMN variant_snapshot_hash text;

COMMENT ON COLUMN public.order_items.size IS
        'Selected size snapshot for this order line; NULL for products without selectable sizes.';

COMMENT ON COLUMN public.order_items.color_name IS
        'Selected color name snapshot for this order line; NULL for legacy or uncolored products.';

CREATE FUNCTION public.create_pending_order_with_variant_snapshots(
        p_user_id uuid,
        p_idempotency_key uuid,
        p_request jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
        v_item jsonb;
        v_items jsonb;
        v_base_request jsonb;
        v_result jsonb;
        v_order_id uuid;
        v_existing_hash text;
        v_variant_hash text;
        v_product public.products%ROWTYPE;
        v_items_json jsonb;
BEGIN
        IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
                RAISE EXCEPTION 'Only the authorized backend may create pending orders'
                        USING ERRCODE = '42501';
        END IF;

        IF p_request IS NULL
                OR pg_catalog.jsonb_typeof(p_request) IS DISTINCT FROM 'object'
                OR pg_catalog.jsonb_typeof(p_request -> 'items') IS DISTINCT FROM 'array' THEN
                RAISE EXCEPTION 'Invalid order request object' USING ERRCODE = '22023';
        END IF;

        v_items := p_request -> 'items';
        IF EXISTS (
                SELECT 1
                FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
                WHERE pg_catalog.jsonb_typeof(requested.value) IS DISTINCT FROM 'object'
                        OR NOT (requested.value ?& ARRAY['productId', 'quantity'])
                        OR (requested.value - 'productId' - 'quantity' - 'size' - 'color') <> '{}'::jsonb
                        OR (requested.value ? 'size' AND (
                                pg_catalog.jsonb_typeof(requested.value -> 'size') IS DISTINCT FROM 'string'
                                OR pg_catalog.length(requested.value ->> 'size') NOT BETWEEN 1 AND 40
                        ))
                        OR (requested.value ? 'color' AND (
                                pg_catalog.jsonb_typeof(requested.value -> 'color') IS DISTINCT FROM 'string'
                                OR pg_catalog.length(requested.value ->> 'color') NOT BETWEEN 1 AND 60
                        ))
        ) THEN
                RAISE EXCEPTION 'Invalid size or color snapshot' USING ERRCODE = '22023';
        END IF;

        v_variant_hash := pg_catalog.encode(
                extensions.digest(v_items::text, 'sha256'),
                'hex'
        );
        v_base_request := (p_request - 'items') || pg_catalog.jsonb_build_object(
                'items', COALESCE((
                        SELECT pg_catalog.jsonb_agg(requested.value - 'size' - 'color')
                        FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
                ), '[]'::jsonb)
        );

        v_result := public.create_pending_order(p_user_id, p_idempotency_key, v_base_request);
        v_order_id := (v_result #>> '{order,id}')::uuid;
        IF v_order_id IS NULL THEN
                RAISE EXCEPTION 'Pending order result is invalid' USING ERRCODE = '22023';
        END IF;

        SELECT order_row.variant_snapshot_hash
        INTO v_existing_hash
        FROM public.orders AS order_row
        WHERE order_row.id = v_order_id
        FOR UPDATE;

        IF v_existing_hash IS NOT NULL AND v_existing_hash IS DISTINCT FROM v_variant_hash THEN
                RAISE EXCEPTION 'Idempotency-Key was already used for a different variant selection'
                        USING ERRCODE = '23505', CONSTRAINT = 'orders_idempotency_key_key';
        END IF;

        FOR v_item IN
                SELECT requested.value
                FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
                ORDER BY requested.value ->> 'productId'
        LOOP
                SELECT product.*
                INTO v_product
                FROM public.products AS product
                WHERE product.id = (v_item ->> 'productId')::uuid
                        AND product.is_active IS TRUE
                FOR SHARE;

                IF NOT FOUND THEN
                        RAISE EXCEPTION 'A requested product is unavailable' USING ERRCODE = '22023';
                END IF;
                IF v_item ? 'size' AND NOT ((v_item ->> 'size') = ANY(v_product.sizes)) THEN
                        RAISE EXCEPTION 'Selected size is not available for this product' USING ERRCODE = '22023';
                END IF;
                IF v_product.color_name IS NOT NULL
                        AND (v_item ->> 'color') IS DISTINCT FROM v_product.color_name THEN
                        RAISE EXCEPTION 'Selected color does not match this product' USING ERRCODE = '22023';
                END IF;
        END LOOP;

        UPDATE public.orders
        SET variant_snapshot_hash = v_variant_hash
        WHERE id = v_order_id AND variant_snapshot_hash IS NULL;

        UPDATE public.order_items AS order_item
        SET size = NULLIF(requested.value ->> 'size', ''),
                        color_name = NULLIF(requested.value ->> 'color', '')
        FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
        WHERE order_item.order_id = v_order_id
                AND order_item.product_id = (requested.value ->> 'productId')::uuid;

        SELECT COALESCE(pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                        'id', order_item.id,
                        'orderId', order_item.order_id,
                        'productId', order_item.product_id,
                        'productName', order_item.product_name,
                        'sku', order_item.sku,
                        'imagePath', order_item.image_path,
                        'quantity', order_item.quantity,
                        'unitPrice', order_item.unit_price,
                        'totalPrice', order_item.total_price,
                        'size', order_item.size,
                        'color', order_item.color_name,
                        'createdAt', order_item.created_at
                ) ORDER BY order_item.created_at, order_item.id
        ), '[]'::jsonb)
        INTO v_items_json
        FROM public.order_items AS order_item
        WHERE order_item.order_id = v_order_id;

        RETURN pg_catalog.jsonb_set(v_result, '{order,items}', v_items_json, true);
END;
$function$;

REVOKE ALL ON FUNCTION public.create_pending_order_with_variant_snapshots(uuid, uuid, jsonb)
        FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_pending_order_with_variant_snapshots(uuid, uuid, jsonb)
        TO service_role;

COMMIT;
```