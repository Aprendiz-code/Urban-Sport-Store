BEGIN;

DO $assertions$
DECLARE
  function_definition text;
  shipping_wrapper_definition text;
  reservation_definition text;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'orders'
      AND column_name IN ('idempotency_key', 'request_hash')
      AND is_nullable <> 'NO'
  ) OR (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'orders'
      AND column_name IN ('idempotency_key', 'request_hash')
      AND is_nullable = 'NO'
  ) <> 2 THEN
    RAISE EXCEPTION 'Order idempotency history columns must all be NOT NULL';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_index AS index_row
    JOIN pg_catalog.pg_class AS table_row ON table_row.oid = index_row.indrelid
    JOIN pg_catalog.pg_namespace AS namespace_row ON namespace_row.oid = table_row.relnamespace
    JOIN pg_catalog.pg_attribute AS attribute_row
      ON attribute_row.attrelid = table_row.oid
      AND attribute_row.attname = 'idempotency_key'
    WHERE namespace_row.nspname = 'public'
      AND table_row.relname = 'orders'
      AND index_row.indisunique
      AND index_row.indnkeyatts = 1
      AND index_row.indkey[0] = attribute_row.attnum
  ) THEN
    RAISE EXCEPTION 'Every Idempotency-Key must remain unique in the order history';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM (VALUES ('orders'), ('order_items'), ('inventory_reservations'), ('payments')) AS required(table_name)
    LEFT JOIN pg_catalog.pg_namespace AS namespace_row ON namespace_row.nspname = 'public'
    LEFT JOIN pg_catalog.pg_class AS table_row
      ON table_row.relnamespace = namespace_row.oid
      AND table_row.relname = required.table_name
    WHERE table_row.oid IS NULL OR NOT table_row.relrowsecurity
  ) THEN
    RAISE EXCEPTION 'RLS must be enabled on every pending-order table';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'orders'
      AND policyname = 'orders_select_own'
      AND cmd = 'SELECT'
      AND 'authenticated' = ANY(roles)
      AND qual LIKE '%auth.uid()%user_id%'
  ) THEN
    RAISE EXCEPTION 'Authenticated order reads must be restricted to the owner';
  END IF;

  IF has_table_privilege('anon', 'public.orders', 'SELECT')
    OR has_table_privilege('authenticated', 'public.orders', 'INSERT')
    OR has_table_privilege('authenticated', 'public.orders', 'UPDATE')
    OR has_table_privilege('authenticated', 'public.orders', 'DELETE')
    OR has_column_privilege('authenticated', 'public.orders', 'idempotency_key', 'SELECT')
    OR has_column_privilege('authenticated', 'public.orders', 'request_hash', 'SELECT') THEN
    RAISE EXCEPTION 'Public access or client mutation/exposure of order internals is not allowed';
  END IF;

  IF NOT has_function_privilege('service_role', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('anon', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Order creation RPC must be executable only by the authorized backend';
  END IF;

  IF NOT has_function_privilege('service_role', 'public.cancel_pending_order(uuid)', 'EXECUTE')
    OR has_function_privilege('anon', 'public.cancel_pending_order(uuid)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.cancel_pending_order(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Order cancellation RPC must be executable only by the authorized backend';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_index AS index_row
    JOIN pg_catalog.pg_class AS table_row ON table_row.oid = index_row.indrelid
    JOIN pg_catalog.pg_namespace AS namespace_row ON namespace_row.oid = table_row.relnamespace
    JOIN pg_catalog.pg_attribute AS attribute_row
      ON attribute_row.attrelid = table_row.oid
      AND attribute_row.attname = 'order_id'
    WHERE namespace_row.nspname = 'public'
      AND table_row.relname = 'payments'
      AND index_row.indisunique
      AND index_row.indnkeyatts = 1
      AND index_row.indkey[0] = attribute_row.attnum
  ) THEN
    RAISE EXCEPTION 'A pending order may not have more than one internal payment';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_trigger
    JOIN pg_catalog.pg_class AS table_row ON table_row.oid = tgrelid
    JOIN pg_catalog.pg_namespace AS namespace_row ON namespace_row.oid = table_row.relnamespace
    WHERE tgname = 'orders_idempotency_immutable'
      AND NOT tgisinternal
      AND namespace_row.nspname = 'public'
      AND table_row.relname = 'orders'
  ) THEN
    RAISE EXCEPTION 'Order idempotency history must not be mutable or deletable';
  END IF;

  SELECT pg_catalog.pg_get_functiondef(
    'public.create_pending_order_without_shipping(uuid,uuid,jsonb)'::regprocedure
  ) INTO function_definition;

  SELECT pg_catalog.pg_get_functiondef(
    'public.create_pending_order(uuid,uuid,jsonb)'::regprocedure
  ) INTO shipping_wrapper_definition;

  SELECT pg_catalog.pg_get_functiondef(
    'public.cancel_pending_order(uuid)'::regprocedure
  ) INTO reservation_definition;

  IF function_definition NOT LIKE '%v_order_expires_at := v_now + interval ''24 hours''%'
    OR function_definition NOT LIKE '%v_reservation_expires_at := v_now + interval ''20 minutes''%'
    OR function_definition NOT LIKE '%''pending_payment'', v_order_expires_at, ''COP''%'
    OR function_definition NOT LIKE '%''active'', v_reservation_expires_at, v_now%'
    OR function_definition NOT LIKE '%reservation.status = ''active''%'
    OR function_definition NOT LIKE '%reservation.expires_at > pg_catalog.clock_timestamp()%'
    OR function_definition NOT LIKE '%extensions.digest%'
    OR function_definition NOT LIKE '%FOR UPDATE%' THEN
    RAISE EXCEPTION 'Creation RPC must hash requests and keep order and reservation expiries distinct';
  END IF;

  IF shipping_wrapper_definition NOT LIKE '%shippingQuoteId%'
    OR shipping_wrapper_definition NOT LIKE '%v_quote.expires_at <= pg_catalog.clock_timestamp()%'
    OR shipping_wrapper_definition NOT LIKE '%v_quote.address_snapshot IS DISTINCT FROM (p_request -> ''address'')%'
    OR shipping_wrapper_definition NOT LIKE '%v_quote.items_snapshot IS DISTINCT FROM (p_request -> ''items'')%'
    OR shipping_wrapper_definition NOT LIKE '%shipping_amount = v_quote.amount_cop%'
    OR shipping_wrapper_definition NOT LIKE '%SET amount = v_total%'
    OR shipping_wrapper_definition NOT LIKE '%create_pending_order_without_shipping%' THEN
    RAISE EXCEPTION 'Shipping wrapper must validate the quote, persist the final total, and call the reservation RPC atomically';
  END IF;

  IF reservation_definition NOT LIKE '%v_status <> ''pending_payment''%'
    OR reservation_definition NOT LIKE '%status = ''released''%' THEN
    RAISE EXCEPTION 'Cancellation must only release inventory for pending_payment orders';
  END IF;
END;
$assertions$;

ROLLBACK;
