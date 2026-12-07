BEGIN;

DO $assertions$
DECLARE
  v_user_id uuid := gen_random_uuid();
  v_category_id uuid := gen_random_uuid();
  v_product_id uuid := gen_random_uuid();
  v_order_ids uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()];
  v_payment_ids uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()];
  v_attempt_ids uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()];
  v_refs text[] := ARRAY['sandbox-test-1', 'sandbox-test-2', 'sandbox-test-3', 'sandbox-test-4'];
  v_event_fingerprint text;
  v_result text;
  v_status text;
  v_payment_status text;
  i integer;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS schema ON schema.oid = relation.relnamespace
    WHERE schema.nspname = 'public'
      AND relation.relname = 'payment_attempts'
      AND relation.relrowsecurity
      AND relation.relkind = 'r'
  ) OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS schema ON schema.oid = relation.relnamespace
    WHERE schema.nspname = 'public'
      AND relation.relname = 'payment_events'
      AND relation.relrowsecurity
      AND relation.relkind = 'r'
  ) THEN
    RAISE EXCEPTION 'New payment tables must exist with RLS enabled';
  END IF;

  IF to_regclass('public.payment_attempts_reference_key') IS NULL
    OR to_regclass('public.payment_attempts_order_attempt_number_key') IS NULL
    OR to_regclass('public.payment_attempts_one_active_per_order_idx') IS NULL
    OR to_regclass('public.payment_attempts_payment_id_idx') IS NULL
    OR to_regclass('public.payment_attempts_transaction_id_key') IS NULL
    OR to_regclass('public.payment_events_event_fingerprint_key') IS NULL THEN
    RAISE EXCEPTION 'A required payment idempotency or uniqueness index is missing';
  END IF;

  IF to_regclass('public.payment_events_order_received_at_idx') IS NULL
    OR to_regclass('public.payment_events_provider_event_id_key') IS NULL THEN
    RAISE EXCEPTION 'A required payment-event lookup or deduplication index is missing';
  END IF;

  IF has_table_privilege('anon', 'public.payment_attempts', 'SELECT')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'SELECT')
    OR has_table_privilege('anon', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('anon', 'public.payment_attempts', 'UPDATE')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'UPDATE')
    OR has_table_privilege('anon', 'public.payment_attempts', 'DELETE')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'DELETE')
    OR has_table_privilege('anon', 'public.payment_events', 'SELECT')
    OR has_table_privilege('authenticated', 'public.payment_events', 'SELECT')
    OR has_table_privilege('anon', 'public.payment_events', 'INSERT')
    OR has_table_privilege('authenticated', 'public.payment_events', 'INSERT')
    OR has_table_privilege('anon', 'public.payment_events', 'UPDATE')
    OR has_table_privilege('authenticated', 'public.payment_events', 'UPDATE')
    OR has_table_privilege('anon', 'public.payment_events', 'DELETE')
    OR has_table_privilege('authenticated', 'public.payment_events', 'DELETE')
    OR has_table_privilege('anon', 'public.payments', 'SELECT')
    OR has_table_privilege('authenticated', 'public.payments', 'SELECT')
    OR has_table_privilege('anon', 'public.payments', 'INSERT')
    OR has_table_privilege('authenticated', 'public.payments', 'INSERT')
    OR has_table_privilege('anon', 'public.payments', 'UPDATE')
    OR has_table_privilege('authenticated', 'public.payments', 'UPDATE')
    OR has_table_privilege('anon', 'public.payments', 'DELETE')
    OR has_table_privilege('authenticated', 'public.payments', 'DELETE') THEN
    RAISE EXCEPTION 'Client roles must not read or mutate payment internals';
  END IF;

  IF NOT has_table_privilege('service_role', 'public.payment_attempts', 'SELECT')
    OR has_table_privilege('service_role', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('service_role', 'public.payment_attempts', 'UPDATE')
    OR has_table_privilege('service_role', 'public.payment_attempts', 'DELETE') THEN
    RAISE EXCEPTION 'The backend must mutate payment attempts only through authorized RPCs';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'public'
      AND tablename IN ('payment_attempts', 'payment_events')
  ) THEN
    RAISE EXCEPTION 'No client policies may be defined for payment internals';
  END IF;

  IF NOT has_function_privilege(
    'service_role',
    'public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamp with time zone)',
    'EXECUTE'
  ) OR has_function_privilege(
    'anon',
    'public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamp with time zone)',
    'EXECUTE'
  ) OR has_function_privilege(
    'authenticated',
    'public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamp with time zone)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'Payment event RPC must be executable only by the backend role';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS function_row
    JOIN pg_catalog.pg_namespace AS schema ON schema.oid = function_row.pronamespace
    WHERE schema.nspname = 'public'
      AND function_row.proname = 'process_verified_wompi_event'
      AND function_row.prosecdef
      AND 'search_path=""' = ANY(function_row.proconfig)
  ) THEN
    RAISE EXCEPTION 'Payment event RPC must be hardened SECURITY DEFINER';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.orders'::regclass
      AND conname = 'orders_status_wompi_check'
      AND convalidated
  ) OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payments'::regclass
      AND conname IN ('payments_status_wompi_check', 'payments_provider_wompi_check')
    GROUP BY conrelid
    HAVING count(*) = 2
  ) THEN
    RAISE EXCEPTION 'Order and payment status constraints were not extended';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payments'::regclass
      AND contype = 'u'
      AND conkey = ARRAY[
        (SELECT attnum FROM pg_catalog.pg_attribute
         WHERE attrelid = 'public.payments'::regclass AND attname = 'order_id')
      ]::smallint[]
  ) OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payment_attempts'::regclass
      AND conname = 'payment_attempts_payment_order_fkey'
      AND contype = 'f'
  ) OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payment_events'::regclass
      AND conname = 'payment_events_attempt_order_fkey'
      AND contype = 'f'
  ) THEN
    RAISE EXCEPTION 'Payment ownership and one-payment-per-order constraints are missing';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'wompi-migration-test@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (v_category_id, 'Wompi test category', 'wompi-test-' || v_category_id::text, true);

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active
  )
  VALUES (
    v_product_id, v_category_id, 'wompi-test-' || v_product_id::text,
    'Wompi test product', 'Test brand', 1000, 'WOMPI-TEST-' || v_product_id::text, 10, true
  );

  FOR i IN 1..4 LOOP
    INSERT INTO public.orders (
      id, order_number, user_id, email, customer_name, phone, status, expires_at,
      currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
      shipping_address, idempotency_key, request_hash
    )
    VALUES (
      v_order_ids[i], 'WOMPI-TEST-' || i || '-' || v_order_ids[i]::text,
      v_user_id, 'wompi-migration-test@example.invalid', 'Test Customer', '3000000000',
      CASE WHEN i = 3 THEN 'cancelled' ELSE 'pending_payment' END,
      pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local',
      '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      gen_random_uuid(), repeat('a', 64)
    );

    INSERT INTO public.order_items (
      order_id, product_id, product_name, sku, quantity, unit_price, total_price
    )
    VALUES (
      v_order_ids[i], v_product_id, 'Wompi test product',
      'WOMPI-TEST-' || v_product_id::text, 1, 1000, 1000
    );

    INSERT INTO public.inventory_reservations (
      order_id, product_id, quantity, status, expires_at
    )
    VALUES (
      v_order_ids[i], v_product_id, 1, 'active',
      CASE WHEN i = 2
        THEN pg_catalog.clock_timestamp() - interval '1 minute'
        ELSE pg_catalog.clock_timestamp() + interval '20 minutes'
      END
    );

    INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
    VALUES (v_payment_ids[i], v_order_ids[i], 'local', 'pending', 1000, 'COP');

    INSERT INTO public.payment_attempts (
      id, order_id, payment_id, reference, attempt_number, status,
      expected_amount, currency
    )
    VALUES (
      v_attempt_ids[i], v_order_ids[i], v_payment_ids[i], v_refs[i], 1,
      CASE WHEN i = 4 THEN 'approved' ELSE 'pending' END, 1000, 'COP'
    );
  END LOOP;

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  v_event_fingerprint := pg_catalog.encode(
    extensions.digest('wompi-test-unmatched', 'sha256'), 'hex'
  );
  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, NULL, 'missing-reference', NULL,
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  IF v_result <> 'unmatched' THEN
    RAISE EXCEPTION 'An unknown payment reference must be unmatched';
  END IF;

  v_event_fingerprint := pg_catalog.encode(
    extensions.digest('wompi-test-wrong-amount', 'sha256'), 'hex'
  );
  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, NULL, v_refs[1], 'wompi-tx-test-1',
    'transaction.updated', 'approved', 999, 'COP', pg_catalog.clock_timestamp()
  );
  IF v_result <> 'stale' THEN
    RAISE EXCEPTION 'An incorrect amount must not be applied';
  END IF;

  v_event_fingerprint := pg_catalog.encode(
    extensions.digest('wompi-test-wrong-currency', 'sha256'), 'hex'
  );
  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, NULL, v_refs[1], 'wompi-tx-test-1',
    'transaction.updated', 'approved', 1000, 'USD', pg_catalog.clock_timestamp()
  );
  IF v_result <> 'stale' THEN
    RAISE EXCEPTION 'An incorrect currency must not be applied';
  END IF;

  v_event_fingerprint := pg_catalog.encode(
    extensions.digest('wompi-test-approved', 'sha256'), 'hex'
  );
  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, 'wompi-event-test-approved', v_refs[1], 'wompi-tx-test-1',
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  IF v_result <> 'applied' THEN
    RAISE EXCEPTION 'An approved event with a live reservation must apply';
  END IF;

  SELECT status INTO v_status FROM public.orders WHERE id = v_order_ids[1];
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_ids[1];
  IF v_status <> 'paid' OR v_payment_status <> 'approved' THEN
    RAISE EXCEPTION 'Approval must mark the order and its single payment approved';
  END IF;

  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, 'wompi-event-test-approved', v_refs[1], 'wompi-tx-test-1',
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT status INTO v_status FROM public.orders WHERE id = v_order_ids[1];
  IF v_result <> 'duplicate' OR v_status <> 'paid' THEN
    RAISE EXCEPTION 'A repeated event must be duplicate and preserve the paid state';
  END IF;

  v_event_fingerprint := pg_catalog.encode(
    extensions.digest('wompi-test-terminal-attempt', 'sha256'), 'hex'
  );
  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, NULL, v_refs[4], 'wompi-tx-test-4',
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  IF v_result <> 'stale' THEN
    RAISE EXCEPTION 'An event for a terminal attempt must be stale';
  END IF;

  v_event_fingerprint := pg_catalog.encode(
    extensions.digest('wompi-test-expired-reservation', 'sha256'), 'hex'
  );
  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, NULL, v_refs[2], 'wompi-tx-test-2',
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT status INTO v_status FROM public.orders WHERE id = v_order_ids[2];
  IF v_result <> 'review_required' OR v_status <> 'payment_review' THEN
    RAISE EXCEPTION 'Approval after reservation expiry must require manual review';
  END IF;

  v_event_fingerprint := pg_catalog.encode(
    extensions.digest('wompi-test-cancelled-order', 'sha256'), 'hex'
  );
  v_result := public.process_verified_wompi_event(
    v_event_fingerprint, NULL, v_refs[3], 'wompi-tx-test-3',
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT status INTO v_status FROM public.orders WHERE id = v_order_ids[3];
  IF v_result <> 'review_required' OR v_status <> 'payment_review' THEN
    RAISE EXCEPTION 'Approval over a cancelled order must require manual review';
  END IF;
END;
$assertions$;

ROLLBACK;
