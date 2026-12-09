BEGIN;

DO $assertions$
DECLARE
  v_owner_id uuid := pg_catalog.gen_random_uuid();
  v_other_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_id uuid := pg_catalog.gen_random_uuid();
  v_order_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_payment_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_claim_one uuid := pg_catalog.gen_random_uuid();
  v_claim_two uuid := pg_catalog.gen_random_uuid();
  v_attempt_id uuid;
  v_reference text;
  v_result jsonb;
  v_attempt_count integer;
  v_session_state text;
  v_claim_token uuid;
  v_assertion_failed boolean := false;
  i integer;
BEGIN
  IF (
    SELECT pg_catalog.count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'payment_attempts'
      AND column_name IN (
        'session_state',
        'session_claim_token',
        'session_claim_expires_at',
        'checkout_url',
        'checkout_expires_at',
        'session_created_at',
        'session_error_code'
      )
  ) <> 7 THEN
    RAISE EXCEPTION 'Expected payment-session columns are missing';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class AS relation
    JOIN pg_catalog.pg_namespace AS schema ON schema.oid = relation.relnamespace
    WHERE schema.nspname = 'public'
      AND relation.relname = 'payment_attempts'
      AND relation.relrowsecurity
  ) THEN
    RAISE EXCEPTION 'Payment attempts must retain RLS';
  END IF;

  IF to_regclass('public.payment_attempts_one_active_per_order_idx') IS NULL THEN
    RAISE EXCEPTION 'The one-active-attempt-per-order index is missing';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'payment_attempts'
      AND roles && ARRAY['anon', 'authenticated']::name[]
  ) THEN
    RAISE EXCEPTION 'Client read or write policies must not exist on payment attempts';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.payment_attempts'::regclass
      AND conname IN (
        'payment_attempts_session_state_check',
        'payment_attempts_session_claim_pair_check',
        'payment_attempts_session_claim_state_check',
        'payment_attempts_checkout_url_check',
        'payment_attempts_session_fields_check',
        'payment_attempts_session_error_check',
        'payment_attempts_session_expiry_check'
      )
    GROUP BY conrelid
    HAVING pg_catalog.count(*) = 7
  ) THEN
    RAISE EXCEPTION 'A payment-session consistency constraint is missing';
  END IF;

  IF has_table_privilege('anon', 'public.payment_attempts', 'SELECT')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'SELECT')
    OR has_table_privilege('anon', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('anon', 'public.payment_attempts', 'UPDATE')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'UPDATE')
    OR has_table_privilege('anon', 'public.payment_attempts', 'DELETE')
    OR has_table_privilege('authenticated', 'public.payment_attempts', 'DELETE') THEN
    RAISE EXCEPTION 'Client roles must not read or mutate payment attempts';
  END IF;

  IF has_table_privilege('service_role', 'public.payment_attempts', 'INSERT')
    OR has_table_privilege('service_role', 'public.payment_attempts', 'UPDATE')
    OR has_table_privilege('service_role', 'public.payment_attempts', 'DELETE') THEN
    RAISE EXCEPTION 'Backend mutations must be restricted to the session RPCs';
  END IF;

  IF NOT has_function_privilege(
    'service_role',
    'public.claim_payment_session(uuid,uuid,uuid)',
    'EXECUTE'
  ) OR has_function_privilege(
    'anon',
    'public.claim_payment_session(uuid,uuid,uuid)',
    'EXECUTE'
  ) OR has_function_privilege(
    'authenticated',
    'public.claim_payment_session(uuid,uuid,uuid)',
    'EXECUTE'
  ) OR NOT has_function_privilege(
    'service_role',
    'public.complete_payment_session(uuid,uuid,text,text,text,timestamp with time zone)',
    'EXECUTE'
  ) OR has_function_privilege(
    'anon',
    'public.complete_payment_session(uuid,uuid,text,text,text,timestamp with time zone)',
    'EXECUTE'
  ) OR has_function_privilege(
    'authenticated',
    'public.complete_payment_session(uuid,uuid,text,text,text,timestamp with time zone)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'Payment-session RPC execution must be backend-only';
  END IF;

  IF (
    SELECT pg_catalog.count(*)
    FROM pg_catalog.pg_proc AS function_row
    JOIN pg_catalog.pg_namespace AS schema ON schema.oid = function_row.pronamespace
    WHERE schema.nspname = 'public'
      AND function_row.proname IN (
        'claim_payment_session',
        'complete_payment_session'
      )
      AND function_row.prosecdef
      AND 'search_path=""' = ANY(function_row.proconfig)
  ) <> 2 THEN
    RAISE EXCEPTION 'Session RPCs must use hardened SECURITY DEFINER configuration';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES
    (
      v_owner_id, 'authenticated', 'authenticated',
      'payment-session-owner@example.invalid', '',
      pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
      pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
    ),
    (
      v_other_user_id, 'authenticated', 'authenticated',
      'payment-session-other@example.invalid', '',
      pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
      pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
    );

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id,
    'Payment session test category',
    'payment-session-test-' || v_category_id::text,
    true
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active
  )
  VALUES (
    v_product_id,
    v_category_id,
    'payment-session-test-' || v_product_id::text,
    'Payment session test product',
    'Test brand',
    1000,
    'PAYMENT-SESSION-TEST-' || v_product_id::text,
    10,
    true
  );

  FOR i IN 1..7 LOOP
    INSERT INTO public.orders (
      id, order_number, user_id, email, customer_name, phone, status, expires_at,
      currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
      shipping_address, idempotency_key, request_hash
    )
    VALUES (
      v_order_ids[i],
      'PAYMENT-SESSION-' || i || '-' || v_order_ids[i]::text,
      CASE WHEN i = 2 THEN v_other_user_id ELSE v_owner_id END,
      CASE
        WHEN i = 2 THEN 'payment-session-other@example.invalid'
        ELSE 'payment-session-owner@example.invalid'
      END,
      'Test Customer',
      '3000000000',
      CASE WHEN i = 3 THEN 'cancelled' ELSE 'pending_payment' END,
      pg_catalog.clock_timestamp() + interval '24 hours',
      'COP',
      1000,
      0,
      0,
      1000,
      'local',
      '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(),
      pg_catalog.repeat('b', 64)
    );

    INSERT INTO public.order_items (
      order_id, product_id, product_name, sku, quantity, unit_price, total_price
    )
    VALUES (
      v_order_ids[i],
      v_product_id,
      'Payment session test product',
      'PAYMENT-SESSION-TEST-' || v_product_id::text,
      1,
      1000,
      1000
    );

    INSERT INTO public.inventory_reservations (
      order_id, product_id, quantity, status, expires_at
    )
    VALUES (
      v_order_ids[i],
      v_product_id,
      1,
      'active',
      CASE
        WHEN i = 4 THEN pg_catalog.clock_timestamp() - interval '1 minute'
        ELSE pg_catalog.clock_timestamp() + interval '20 minutes'
      END
    );

    INSERT INTO public.payments (
      id, order_id, payment_provider, status, amount, currency
    )
    VALUES (
      v_payment_ids[i], v_order_ids[i], 'local', 'pending', 1000, 'COP'
    );
  END LOOP;

  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    '{"role":"service_role"}',
    true
  );

  v_result := public.claim_payment_session(
    v_order_ids[1], v_owner_id, v_claim_one
  );
  IF v_result ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'A valid owned order with a live reservation must be claimed';
  END IF;
  v_attempt_id := (v_result ->> 'attempt_id')::uuid;
  v_reference := v_result ->> 'reference';

  v_result := public.claim_payment_session(
    v_order_ids[1], v_owner_id, v_claim_two
  );
  IF v_result ->> 'status' <> 'in_progress'
    OR (v_result ->> 'attempt_id')::uuid <> v_attempt_id
    OR v_result ->> 'reference' <> v_reference THEN
    RAISE EXCEPTION 'A concurrent claim must observe the same live attempt';
  END IF;

  v_result := public.complete_payment_session(
    v_attempt_id,
    v_claim_one,
    'ready',
    'sandbox-session-transaction-1',
    'https://checkout.example.invalid/session/one',
    pg_catalog.clock_timestamp() + interval '15 minutes'
  );
  IF v_result ->> 'status' <> 'ready'
    OR v_result ->> 'reference' <> v_reference THEN
    RAISE EXCEPTION 'A valid session result must be persisted as ready';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[1], v_owner_id, v_claim_two
  );
  IF v_result ->> 'status' <> 'ready'
    OR (v_result ->> 'attempt_id')::uuid <> v_attempt_id
    OR v_result ->> 'reference' <> v_reference THEN
    RAISE EXCEPTION 'A repeated request must recover the same ready session';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[2], v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'conflict' THEN
    RAISE EXCEPTION 'An order owned by another user must not be claimed';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[3], v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'conflict' THEN
    RAISE EXCEPTION 'A non-pending order must not be claimed';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[4], v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'conflict' THEN
    RAISE EXCEPTION 'An order with an expired reservation must not be claimed';
  END IF;

  SELECT pg_catalog.count(*) INTO v_attempt_count
  FROM public.payment_attempts
  WHERE order_id IN (v_order_ids[2], v_order_ids[3], v_order_ids[4]);
  IF v_attempt_count <> 0 THEN
    RAISE EXCEPTION 'Rejected claims must not create payment attempts';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[5], v_owner_id, v_claim_one
  );
  IF v_result ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'A retry test order must be initially claimed';
  END IF;
  v_attempt_id := (v_result ->> 'attempt_id')::uuid;
  v_reference := v_result ->> 'reference';

  v_result := public.complete_payment_session(
    v_attempt_id, v_claim_one, 'retryable', NULL, NULL, NULL
  );
  IF v_result ->> 'status' <> 'retryable' THEN
    RAISE EXCEPTION 'A definitive transient failure must remain retryable';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[5], v_owner_id, v_claim_two
  );
  IF v_result ->> 'status' <> 'claimed'
    OR (v_result ->> 'attempt_id')::uuid <> v_attempt_id
    OR v_result ->> 'reference' <> v_reference THEN
    RAISE EXCEPTION 'Retry must reuse the original attempt and reference';
  END IF;

  v_result := public.complete_payment_session(
    v_attempt_id,
    v_claim_one,
    'ready',
    'stale-transaction-id',
    'https://checkout.example.invalid/session/stale',
    pg_catalog.clock_timestamp() + interval '15 minutes'
  );
  IF v_result ->> 'status' <> 'conflict' THEN
    RAISE EXCEPTION 'An obsolete claim must not complete a newer claim';
  END IF;

  SELECT session_state, session_claim_token
  INTO v_session_state, v_claim_token
  FROM public.payment_attempts
  WHERE id = v_attempt_id;
  IF v_session_state <> 'creating' OR v_claim_token <> v_claim_two THEN
    RAISE EXCEPTION 'The newer claim must remain unchanged after stale completion';
  END IF;

  v_result := public.complete_payment_session(
    v_attempt_id, v_claim_two, 'outcome_unknown', NULL, NULL, NULL
  );
  IF v_result ->> 'status' <> 'outcome_unknown' THEN
    RAISE EXCEPTION 'An ambiguous provider result must be retained for reconciliation';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[5], v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'outcome_unknown'
    OR (v_result ->> 'attempt_id')::uuid <> v_attempt_id
    OR v_result ->> 'reference' <> v_reference THEN
    RAISE EXCEPTION 'An ambiguous outcome must not create a second attempt';
  END IF;

  SELECT pg_catalog.count(*) INTO v_attempt_count
  FROM public.payment_attempts
  WHERE order_id = v_order_ids[5];
  IF v_attempt_count <> 1 THEN
    RAISE EXCEPTION 'The ambiguous order must retain exactly one attempt';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[6], v_owner_id, v_claim_one
  );
  IF v_result ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'An initially valid reservation must allow a session claim';
  END IF;
  v_attempt_id := (v_result ->> 'attempt_id')::uuid;

  UPDATE public.inventory_reservations
  SET expires_at = pg_catalog.clock_timestamp() - interval '1 minute'
  WHERE order_id = v_order_ids[6];

  v_result := public.complete_payment_session(
    v_attempt_id,
    v_claim_one,
    'ready',
    'sandbox-session-transaction-6',
    'https://checkout.example.invalid/session/six',
    pg_catalog.clock_timestamp() + interval '15 minutes'
  );
  IF v_result ->> 'status' <> 'outcome_unknown' THEN
    RAISE EXCEPTION 'A session returned after reservation expiry must not be offered';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.payment_attempts
    WHERE id = v_attempt_id
      AND (checkout_url IS NOT NULL OR transaction_id IS NULL)
  ) THEN
    RAISE EXCEPTION 'The external transaction must be retained without exposing checkout';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[6], v_owner_id, v_claim_two
  );
  IF v_result ->> 'status' <> 'outcome_unknown'
    OR (v_result ->> 'attempt_id')::uuid <> v_attempt_id THEN
    RAISE EXCEPTION 'A reservation-invalid outcome must not create another attempt';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[7], v_owner_id, v_claim_one
  );
  IF v_result ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'An order for expired-claim verification must be claimed';
  END IF;
  v_attempt_id := (v_result ->> 'attempt_id')::uuid;

  UPDATE public.payment_attempts
  SET session_claim_expires_at = pg_catalog.clock_timestamp() - interval '1 second'
  WHERE id = v_attempt_id;

  v_result := public.claim_payment_session(
    v_order_ids[7], v_owner_id, v_claim_two
  );
  IF v_result ->> 'status' <> 'outcome_unknown' THEN
    RAISE EXCEPTION 'An expired claim must become an ambiguous outcome';
  END IF;

  v_result := public.complete_payment_session(
    v_attempt_id,
    v_claim_one,
    'ready',
    'stale-expired-claim-transaction',
    'https://checkout.example.invalid/session/stale-expired',
    pg_catalog.clock_timestamp() + interval '15 minutes'
  );
  IF v_result ->> 'status' <> 'conflict' THEN
    RAISE EXCEPTION 'A completion using an expired claim must be rejected';
  END IF;

  v_result := public.claim_payment_session(
    v_order_ids[7], v_owner_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'outcome_unknown'
    OR (v_result ->> 'attempt_id')::uuid <> v_attempt_id THEN
    RAISE EXCEPTION 'An expired claim must not create another attempt';
  END IF;

  BEGIN
    UPDATE public.payment_attempts
    SET session_state = 'ready'
    WHERE id = v_attempt_id;
  EXCEPTION
    WHEN check_violation THEN
      v_assertion_failed := true;
  END;
  IF NOT v_assertion_failed THEN
    RAISE EXCEPTION 'Inconsistent session fields must be rejected by constraints';
  END IF;
END;
$assertions$;

ROLLBACK;
