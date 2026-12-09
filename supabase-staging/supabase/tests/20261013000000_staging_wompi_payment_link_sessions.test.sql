BEGIN;

DO $assertions$
DECLARE
  v_owner_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_id uuid := pg_catalog.gen_random_uuid();
  v_ready_order_id uuid := pg_catalog.gen_random_uuid();
  v_ambiguous_order_id uuid := pg_catalog.gen_random_uuid();
  v_ready_payment_id uuid := pg_catalog.gen_random_uuid();
  v_ambiguous_payment_id uuid := pg_catalog.gen_random_uuid();
  v_ready_claim_token uuid := pg_catalog.gen_random_uuid();
  v_ambiguous_claim_token uuid := pg_catalog.gen_random_uuid();
  v_ready_expires_at timestamptz := pg_catalog.clock_timestamp() + interval '15 minutes';
  v_ready_attempt_id uuid;
  v_ambiguous_attempt_id uuid;
  v_result jsonb;
  v_attempt_count integer;
  v_duplicate_rejected boolean := false;
BEGIN
  IF (
    SELECT pg_catalog.count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'payment_attempts'
      AND column_name IN (
        'provider_session_id',
        'provider_session_type',
        'provider_session_expires_at'
      )
  ) <> 3 THEN
    RAISE EXCEPTION 'Expected provider-session columns are missing';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class AS relation
    WHERE relation.oid = 'public.payment_attempts'::regclass
      AND relation.relrowsecurity
  ) THEN
    RAISE EXCEPTION 'Payment attempts must retain RLS';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'payment_attempts'
      AND roles && ARRAY['anon', 'authenticated']::name[]
  ) THEN
    RAISE EXCEPTION 'Client policies must not exist on payment attempts';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payment_attempts'::regclass
      AND conname = 'payment_attempts_provider_session_id_key'
      AND contype = 'u'
  ) OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payment_attempts'::regclass
      AND conname = 'payment_attempts_provider_session_fields_check'
      AND contype = 'c'
  ) OR NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payment_attempts'::regclass
      AND conname = 'payment_attempts_provider_session_ready_check'
      AND contype = 'c'
  ) THEN
    RAISE EXCEPTION 'Provider-session uniqueness or consistency constraints are missing';
  END IF;

  IF has_column_privilege('anon', 'public.payment_attempts', 'provider_session_id', 'SELECT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_id', 'SELECT')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_type', 'SELECT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_type', 'SELECT')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_expires_at', 'SELECT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_expires_at', 'SELECT')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_id', 'UPDATE')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_id', 'UPDATE')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_type', 'UPDATE')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_type', 'UPDATE')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_expires_at', 'UPDATE')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_expires_at', 'UPDATE')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_id', 'INSERT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_id', 'INSERT')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_type', 'INSERT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_type', 'INSERT')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_expires_at', 'INSERT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_expires_at', 'INSERT')
    OR has_table_privilege('anon', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('anon', 'public.payment_attempts', 'DELETE')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'DELETE') THEN
    RAISE EXCEPTION 'Client roles must not read or mutate provider-session data';
  END IF;

  IF has_table_privilege('service_role', 'public.payment_attempts', 'UPDATE')
    OR has_table_privilege('service_role', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('service_role', 'public.payment_attempts', 'DELETE') THEN
    RAISE EXCEPTION 'Backend mutations must remain restricted to RPCs';
  END IF;

  IF NOT has_function_privilege(
    'service_role',
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamp with time zone,text,text,timestamp with time zone)',
    'EXECUTE'
  ) OR has_function_privilege(
    'anon',
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamp with time zone,text,text,timestamp with time zone)',
    'EXECUTE'
  ) OR has_function_privilege(
    'authenticated',
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamp with time zone,text,text,timestamp with time zone)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'Provider-session RPC must be backend-only';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS function_row
    JOIN pg_catalog.pg_namespace AS schema ON schema.oid = function_row.pronamespace
    WHERE schema.nspname = 'public'
      AND function_row.proname = 'complete_payment_session_with_provider_session'
      AND function_row.prosecdef
      AND 'search_path=""' = ANY(function_row.proconfig)
  ) THEN
    RAISE EXCEPTION 'Provider-session RPC must use hardened SECURITY DEFINER configuration';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_owner_id, 'authenticated', 'authenticated',
    'provider-session-owner@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id,
    'Provider session test category',
    'provider-session-test-' || v_category_id::text,
    true
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active
  )
  VALUES (
    v_product_id,
    v_category_id,
    'provider-session-test-' || v_product_id::text,
    'Provider session test product',
    'Test brand',
    1000,
    'PROVIDER-SESSION-TEST-' || v_product_id::text,
    10,
    true
  );

  INSERT INTO public.orders (
    id, order_number, user_id, email, customer_name, phone, status, expires_at,
    currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
    shipping_address, idempotency_key, request_hash
  )
  VALUES
    (
      v_ready_order_id, 'PROVIDER-SESSION-READY-' || v_ready_order_id::text,
      v_owner_id, 'provider-session-owner@example.invalid', 'Test Customer',
      '3000000000', 'pending_payment', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local',
      '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('c', 64)
    ),
    (
      v_ambiguous_order_id, 'PROVIDER-SESSION-UNKNOWN-' || v_ambiguous_order_id::text,
      v_owner_id, 'provider-session-owner@example.invalid', 'Test Customer',
      '3000000000', 'pending_payment', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local',
      '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('d', 64)
    );

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity, unit_price, total_price
  )
  VALUES
    (v_ready_order_id, v_product_id, 'Test product', 'PROVIDER-SESSION-TEST', 1, 1000, 1000),
    (v_ambiguous_order_id, v_product_id, 'Test product', 'PROVIDER-SESSION-TEST', 1, 1000, 1000);

  INSERT INTO public.inventory_reservations (
    order_id, product_id, quantity, status, expires_at
  )
  VALUES
    (v_ready_order_id, v_product_id, 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_ambiguous_order_id, v_product_id, 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes');

  INSERT INTO public.payments (
    id, order_id, payment_provider, status, amount, currency
  )
  VALUES
    (v_ready_payment_id, v_ready_order_id, 'local', 'pending', 1000, 'COP'),
    (v_ambiguous_payment_id, v_ambiguous_order_id, 'local', 'pending', 1000, 'COP');

  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    '{"role":"service_role"}',
    true
  );

  v_result := public.claim_payment_session(
    v_ready_order_id, v_owner_id, v_ready_claim_token
  );
  IF v_result ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'A valid order must be claimed before creating a provider session';
  END IF;
  v_ready_attempt_id := (v_result ->> 'attempt_id')::uuid;

  v_result := public.complete_payment_session_with_provider_session(
    v_ready_attempt_id,
    v_ready_claim_token,
    'ready',
    NULL,
    'https://checkout.wompi.co/l/test-link-id',
    v_ready_expires_at,
    'test-link-id',
    'payment_link',
    v_ready_expires_at
  );
  IF v_result ->> 'status' <> 'ready' THEN
    RAISE EXCEPTION 'A valid payment-link session must be persisted';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.payment_attempts
    WHERE id = v_ready_attempt_id
      AND provider_session_id = 'test-link-id'
      AND provider_session_type = 'payment_link'
      AND transaction_id IS NULL
      AND provider_session_expires_at = checkout_expires_at
  ) THEN
    RAISE EXCEPTION 'Payment-link provider metadata must be stored consistently';
  END IF;

  v_result := public.claim_payment_session(
    v_ready_order_id, v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'ready'
    OR v_result ->> 'checkout_url' <> 'https://checkout.wompi.co/l/test-link-id' THEN
    RAISE EXCEPTION 'A ready payment-link session must be recoverable';
  END IF;

  v_result := public.claim_payment_session(
    v_ambiguous_order_id, v_owner_id, v_ambiguous_claim_token
  );
  IF v_result ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'A valid ambiguous-outcome test order must be claimed';
  END IF;
  v_ambiguous_attempt_id := (v_result ->> 'attempt_id')::uuid;

  v_result := public.complete_payment_session_with_provider_session(
    v_ambiguous_attempt_id,
    v_ambiguous_claim_token,
    'outcome_unknown',
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL
  );
  IF v_result ->> 'status' <> 'outcome_unknown' THEN
    RAISE EXCEPTION 'An ambiguous provider response must remain outcome_unknown';
  END IF;

  v_result := public.claim_payment_session(
    v_ambiguous_order_id, v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'outcome_unknown'
    OR (v_result ->> 'attempt_id')::uuid <> v_ambiguous_attempt_id THEN
    RAISE EXCEPTION 'An ambiguous response must recover the same attempt';
  END IF;

  SELECT pg_catalog.count(*) INTO v_attempt_count
  FROM public.payment_attempts
  WHERE order_id = v_ambiguous_order_id;
  IF v_attempt_count <> 1 THEN
    RAISE EXCEPTION 'An ambiguous response must not create another attempt';
  END IF;

  v_result := public.claim_payment_session(
    v_ready_order_id, v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'ready' THEN
    RAISE EXCEPTION 'A ready order must remain available for uniqueness validation';
  END IF;

  BEGIN
    UPDATE public.payment_attempts
    SET provider_session_id = 'test-link-id',
        provider_session_type = 'payment_link',
        provider_session_expires_at = pg_catalog.clock_timestamp() + interval '10 minutes'
    WHERE id = v_ambiguous_attempt_id;
  EXCEPTION
    WHEN unique_violation THEN
      v_duplicate_rejected := true;
  END;

  IF NOT v_duplicate_rejected OR NOT EXISTS (
    SELECT 1
    FROM public.payment_attempts
    WHERE id = v_ambiguous_attempt_id
      AND provider_session_id IS NULL
  ) THEN
    RAISE EXCEPTION 'Duplicate provider session IDs must not be persisted';
  END IF;
END;
$assertions$;

ROLLBACK;
