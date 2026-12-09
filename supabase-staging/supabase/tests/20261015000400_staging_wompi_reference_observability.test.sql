BEGIN;

DO $assertions$
DECLARE
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_order_ids uuid[] := ARRAY[pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()];
  v_product_ids uuid[] := ARRAY[pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()];
  v_payment_ids uuid[] := ARRAY[pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()];
  v_attempt_ids uuid[] := ARRAY[pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()];
  v_internal_references text[] := ARRAY[
    'internal-attempt-reference-1',
    'internal-attempt-reference-2'
  ];
  v_external_reference text := 'external-wompi-reference-1';
  v_fingerprint text;
  v_result text;
  v_stock integer;
  v_row_count integer;
  v_constraint_definition text;
BEGIN
  SELECT pg_catalog.pg_get_constraintdef(oid)
  INTO v_constraint_definition
  FROM pg_catalog.pg_constraint
  WHERE conrelid = 'public.payment_events'::regclass
    AND conname = 'payment_events_provider_transaction_reference_check';

  IF v_constraint_definition IS NULL
    OR pg_catalog.strpos(v_constraint_definition, 'provider_transaction_reference IS NULL') = 0
    OR pg_catalog.strpos(v_constraint_definition, '120') = 0 THEN
    RAISE EXCEPTION 'Nullable bounded external Wompi reference constraint is missing';
  END IF;

  IF to_regprocedure('public.reconcile_paid_order_inventory(uuid,text,uuid,text,text,integer,text)') IS NULL
    OR pg_catalog.strpos(
      pg_catalog.pg_get_functiondef('public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamp with time zone)'::regprocedure),
      'SET stock = product.stock - item.quantity'
    ) = 0
    OR pg_catalog.strpos(
      pg_catalog.pg_get_functiondef('public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamp with time zone)'::regprocedure),
      'SET status = ''consumed'''
    ) = 0 THEN
    RAISE EXCEPTION 'Inventory processing or reconciliation function changed unexpectedly';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'wompi-reference-test-' || v_user_id::text || '@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id,
    'Wompi reference test category',
    'wompi-reference-test-' || v_category_id::text,
    true
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active
  )
  VALUES
    (v_product_ids[1], v_category_id, 'wompi-reference-1-' || v_product_ids[1]::text, 'Wompi ref product one', 'Test', 1000, 'WOMPI-REF-1-' || v_product_ids[1]::text, 10, true),
    (v_product_ids[2], v_category_id, 'wompi-reference-2-' || v_product_ids[2]::text, 'Wompi ref product two', 'Test', 1000, 'WOMPI-REF-2-' || v_product_ids[2]::text, 10, true);

  INSERT INTO public.orders (
    id, order_number, user_id, email, customer_name, phone, status, expires_at,
    currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
    shipping_address, idempotency_key, request_hash
  )
  SELECT v_order_ids[i], 'WOMPI-REF-' || i || '-' || v_order_ids[i]::text,
    v_user_id, 'wompi-reference-test@example.invalid', 'Test Customer', '3000000000',
    'pending_payment', pg_catalog.clock_timestamp() + interval '24 hours',
    'COP', 1000, 0, 0, 1000, 'local',
    '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
    pg_catalog.gen_random_uuid(), pg_catalog.repeat('a', 64)
  FROM generate_series(1, 2) AS series(i);

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity, unit_price, total_price
  )
  SELECT v_order_ids[i], v_product_ids[i], 'Wompi reference product',
    'WOMPI-REF-ITEM-' || i, 1, 1000, 1000
  FROM generate_series(1, 2) AS series(i);

  INSERT INTO public.inventory_reservations (
    order_id, product_id, quantity, status, expires_at
  )
  SELECT v_order_ids[i], v_product_ids[i], 1, 'active',
    pg_catalog.clock_timestamp() + interval '20 minutes'
  FROM generate_series(1, 2) AS series(i);

  INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
  SELECT v_payment_ids[i], v_order_ids[i], 'local', 'pending', 1000, 'COP'
  FROM generate_series(1, 2) AS series(i);

  INSERT INTO public.payment_attempts (
    id, order_id, payment_id, reference, attempt_number, status, expected_amount, currency
  )
  SELECT v_attempt_ids[i], v_order_ids[i], v_payment_ids[i], v_internal_references[i],
    1, 'pending', 1000, 'COP'
  FROM generate_series(1, 2) AS series(i);

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  v_fingerprint := pg_catalog.encode(extensions.digest('wompi-external-reference-event', 'sha256'), 'hex');
  v_result := public.process_verified_wompi_event(
    v_fingerprint,
    'wompi-reference-event-1',
    v_internal_references[1],
    'wompi-reference-tx-1',
    'transaction.updated',
    'approved',
    1000,
    'COP',
    pg_catalog.clock_timestamp(),
    v_external_reference
  );

  IF v_result <> 'applied'
    OR NOT EXISTS (
      SELECT 1
      FROM public.payment_events event
      WHERE event.event_fingerprint = v_fingerprint
        AND event.provider_reference = v_internal_references[1]
        AND event.provider_transaction_reference = v_external_reference
        AND event.provider_reference <> event.provider_transaction_reference
    )
    OR (SELECT stock FROM public.products WHERE id = v_product_ids[1]) <> 9
    OR (SELECT status FROM public.inventory_reservations WHERE order_id = v_order_ids[1]) <> 'consumed'
    OR (SELECT status FROM public.orders WHERE id = v_order_ids[1]) <> 'paid' THEN
    RAISE EXCEPTION 'Internal and external references were not stored separately or inventory flow changed';
  END IF;

  v_result := public.process_verified_wompi_event(
    v_fingerprint,
    'wompi-reference-event-1',
    v_internal_references[1],
    'wompi-reference-tx-1',
    'transaction.updated',
    'approved',
    1000,
    'COP',
    pg_catalog.clock_timestamp(),
    'different-external-reference-on-duplicate'
  );
  SELECT count(*)::integer INTO v_row_count
  FROM public.payment_events WHERE event_fingerprint = v_fingerprint;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[1];
  IF v_result <> 'duplicate'
    OR v_row_count <> 1
    OR v_stock <> 9
    OR NOT EXISTS (
      SELECT 1 FROM public.payment_events event
      WHERE event.event_fingerprint = v_fingerprint
        AND event.provider_transaction_reference = v_external_reference
    ) THEN
    RAISE EXCEPTION 'Duplicate event inserted or processed again, or changed the saved external reference';
  END IF;

  v_fingerprint := pg_catalog.encode(extensions.digest('wompi-reference-null-event', 'sha256'), 'hex');
  v_result := public.process_verified_wompi_event(
    v_fingerprint,
    'wompi-reference-event-2',
    v_internal_references[2],
    'wompi-reference-tx-2',
    'transaction.updated',
    'rejected',
    1000,
    'COP',
    pg_catalog.clock_timestamp(),
    NULL
  );
  IF v_result <> 'applied'
    OR NOT EXISTS (
      SELECT 1 FROM public.payment_events event
      WHERE event.event_fingerprint = v_fingerprint
        AND event.provider_reference = v_internal_references[2]
        AND event.provider_transaction_reference IS NULL
    )
    OR (SELECT status FROM public.payments WHERE id = v_payment_ids[2]) <> 'rejected'
    OR (SELECT status FROM public.inventory_reservations WHERE order_id = v_order_ids[2]) <> 'active'
    OR (SELECT stock FROM public.products WHERE id = v_product_ids[2]) <> 10 THEN
    RAISE EXCEPTION 'An event without an external reference was not backward compatible';
  END IF;
END;
$assertions$;

ROLLBACK;
