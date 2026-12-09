BEGIN;

CREATE TEMP TABLE wompi_session_tap_results (
  test_no integer PRIMARY KEY,
  passed boolean NOT NULL,
  description text NOT NULL
) ON COMMIT DROP;

SELECT '1..19';

DO $tests$
DECLARE
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_id uuid := pg_catalog.gen_random_uuid();
  v_rate_id uuid := pg_catalog.gen_random_uuid();
  v_order_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_quote_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_payment_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_claim_tokens uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_attempt_ids uuid[] := ARRAY[
    NULL::uuid, NULL::uuid, NULL::uuid, NULL::uuid, NULL::uuid
  ];
  v_references text[] := ARRAY[
    NULL::text, NULL::text, NULL::text, NULL::text, NULL::text
  ];
  v_result jsonb;
  v_lookup jsonb;
  v_event_result text;
  v_provider_expiry timestamptz;
  v_rejected boolean;
  v_stock integer;
  v_wrapper_definition text;
  v_base_definition text;
  v_index integer;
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
    RAISE EXCEPTION 'Provider-session columns are missing';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (1, true, 'A3/A4 attempt schema contains provider-session columns');

  IF NOT has_function_privilege(
    'service_role',
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamptz,text,text,timestamptz)',
    'EXECUTE'
  ) OR has_function_privilege(
    'anon',
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamptz,text,text,timestamptz)',
    'EXECUTE'
  ) OR has_function_privilege(
    'authenticated',
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamptz,text,text,timestamptz)',
    'EXECUTE'
  ) OR NOT has_function_privilege(
    'service_role',
    'public.lookup_payment_link_session(text,uuid,uuid)',
    'EXECUTE'
  ) OR has_function_privilege(
    'anon',
    'public.lookup_payment_link_session(text,uuid,uuid)',
    'EXECUTE'
  ) OR has_function_privilege(
    'authenticated',
    'public.lookup_payment_link_session(text,uuid,uuid)',
    'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'Provider-session RPC grants must be service_role-only';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (2, true, 'RPC execute privileges are restricted to service_role');

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS function_row
    JOIN pg_catalog.pg_namespace AS schema_row
      ON schema_row.oid = function_row.pronamespace
    WHERE schema_row.nspname = 'public'
      AND function_row.proname IN (
        'complete_payment_session_with_provider_session',
        'lookup_payment_link_session'
      )
      AND (
        NOT function_row.prosecdef
        OR NOT ('search_path=""' = ANY(function_row.proconfig))
      )
  ) THEN
    RAISE EXCEPTION 'Provider-session RPCs must use SECURITY DEFINER and an empty search_path';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (3, true, 'RPCs use SECURITY DEFINER and an empty search_path');

  IF has_column_privilege('anon', 'public.payment_attempts', 'provider_session_id', 'SELECT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_id', 'SELECT')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_type', 'SELECT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_type', 'SELECT')
    OR has_column_privilege('anon', 'public.payment_attempts', 'provider_session_expires_at', 'SELECT')
    OR has_column_privilege('authenticated', 'public.payment_attempts', 'provider_session_expires_at', 'SELECT') THEN
    RAISE EXCEPTION 'Client roles must not read provider-session metadata';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (4, true, 'anon and authenticated cannot read provider-session columns');

  SELECT pg_catalog.pg_get_functiondef(
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamptz,text,text,timestamptz)'::regprocedure
  ) INTO v_wrapper_definition;
  SELECT pg_catalog.pg_get_functiondef(
    'public.complete_payment_session(uuid,uuid,text,text,text,timestamptz)'::regprocedure
  ) INTO v_base_definition;
  IF pg_catalog.strpos(v_wrapper_definition, 'pg_advisory_xact_lock') = 0
    OR pg_catalog.strpos(v_base_definition, 'pg_advisory_xact_lock') = 0
    OR pg_catalog.strpos(v_wrapper_definition, '120120') = 0
    OR pg_catalog.strpos(v_base_definition, '120120') = 0 THEN
    RAISE EXCEPTION 'Wrapper and base function must retain the same per-order concurrency lock';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (5, true, 'Wrapper and base function use the same order advisory lock');

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'wompi-session-' || v_user_id::text || '@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );

  INSERT INTO public.profiles (id, role, is_active)
  VALUES (v_user_id, 'CUSTOMER', true);

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id,
    'Wompi session test category',
    'wompi-session-' || v_category_id::text,
    true
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active,
    shipping_weight_grams, shipping_length_cm, shipping_width_cm,
    shipping_height_cm, shipping_declared_value_cop, shipping_units_per_guide
  )
  VALUES (
    v_product_id, v_category_id, 'wompi-session-' || v_product_id::text,
    'Wompi session test product', 'Test brand', 1000,
    'WOMPI-SESSION-' || v_product_id::text, 100, true,
    1400, 34, 23, 13, 1000, 1
  );

  INSERT INTO public.shipping_rates (
    id, carrier, origin_code, origin_city, origin_department,
    destination_code, destination_city, destination_department,
    route_category, min_billable_weight_grams, max_billable_weight_grams,
    base_rate_cop, handling_type, handling_value, handling_basis,
    handling_rounding, estimated_delivery_business_days, valid_from, valid_until
  )
  VALUES (
    v_rate_id, 'coordinadora', '11001000', 'Bogota', 'Bogota D.C.',
    '11001000', 'Bogota', 'Bogota D.C.', 'Local', 1, 100000,
    1, 'fixed', 0, 'per_guide', 'exact', 1,
    CURRENT_DATE, CURRENT_DATE + 30
  );

  FOR v_index IN 1..5 LOOP
    INSERT INTO public.orders (
      id, order_number, user_id, email, customer_name, phone, status,
      expires_at, currency, subtotal, discount_amount, shipping_amount,
      total, payment_provider, shipping_address, idempotency_key, request_hash
    )
    VALUES (
      v_order_ids[v_index],
      'WOMPI-SESSION-' || v_order_ids[v_index]::text,
      v_user_id, 'wompi-session@example.invalid', 'Test Customer',
      '3000000000', 'pending_payment',
      pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local',
      '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Bogota D.C.","postalCode":"11001000","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('a', 64)
    );

    INSERT INTO public.shipping_quotes (
      id, user_id, carrier, currency, amount_cop, covered,
      estimated_delivery_business_days, billable_weight_grams, package_count,
      origin_code, destination_code, address_snapshot, items_snapshot,
      products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot,
      expires_at
    )
    VALUES (
      v_quote_ids[v_index], v_user_id, 'coordinadora', 'COP', 1, true,
      1, 1400, 1, '11001000', '11001000',
      '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Bogota D.C.","postalCode":"11001000","country":"CO","phone":"3000000000"}'::jsonb,
      '[{"productId":"synthetic","quantity":1}]'::jsonb,
      '[{"productId":"synthetic","quantity":1}]'::jsonb,
      1000, v_rate_id, '{}'::jsonb, '{}'::jsonb,
      pg_catalog.clock_timestamp() + interval '1 hour'
    );

    UPDATE public.orders
    SET shipping_quote_id = v_quote_ids[v_index],
        shipping_provider = 'coordinadora'
    WHERE id = v_order_ids[v_index];

    UPDATE public.shipping_quotes
    SET status = 'consumed', consumed_order_id = v_order_ids[v_index],
        consumed_at = pg_catalog.clock_timestamp()
    WHERE id = v_quote_ids[v_index];

    INSERT INTO public.order_items (
      order_id, product_id, product_name, sku, quantity, unit_price, total_price
    )
    VALUES (
      v_order_ids[v_index], v_product_id, 'Wompi session test product',
      'WOMPI-SESSION-ITEM', 1, 1000, 1000
    );

    INSERT INTO public.inventory_reservations (
      order_id, product_id, quantity, status, expires_at
    )
    VALUES (
      v_order_ids[v_index], v_product_id, 1, 'active',
      pg_catalog.clock_timestamp() + interval '20 minutes'
    );

    INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
    VALUES (v_payment_ids[v_index], v_order_ids[v_index], 'local', 'pending', 1000, 'COP');
  END LOOP;

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  FOR v_index IN 1..5 LOOP
    v_result := public.claim_payment_session(
      v_order_ids[v_index], v_user_id, v_claim_tokens[v_index]
    );
    IF v_result ->> 'status' <> 'claimed' THEN
      RAISE EXCEPTION 'Synthetic order % could not be claimed', v_index;
    END IF;
    v_attempt_ids[v_index] := (v_result ->> 'attempt_id')::uuid;
    v_references[v_index] := v_result ->> 'reference';
  END LOOP;

  v_rejected := false;
  BEGIN
    UPDATE public.payment_attempts
    SET provider_session_id = 'partial-null-type',
        provider_session_type = NULL,
        provider_session_expires_at = pg_catalog.clock_timestamp() + interval '10 minutes'
    WHERE id = v_attempt_ids[2];
  EXCEPTION WHEN check_violation THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Provider session ID with NULL type must fail the CHECK';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (6, true, 'Provider-session ID with NULL type is rejected');

  v_rejected := false;
  BEGIN
    UPDATE public.payment_attempts
    SET provider_session_type = 'payment_link',
        provider_session_expires_at = pg_catalog.clock_timestamp() + interval '10 minutes'
    WHERE id = v_attempt_ids[2];
  EXCEPTION WHEN check_violation THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Provider type/expiry without an ID must fail the CHECK';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (7, true, 'Provider type/expiry without ID is rejected');

  v_rejected := false;
  BEGIN
    UPDATE public.payment_attempts
    SET session_state = 'ready', session_claim_token = NULL,
        session_claim_expires_at = NULL, session_error_code = NULL,
        checkout_url = 'https://checkout.wompi.co/l/partial-null-type',
        checkout_expires_at = pg_catalog.clock_timestamp() + interval '10 minutes',
        session_created_at = pg_catalog.clock_timestamp(),
        provider_session_id = 'partial-ready-null-type',
        provider_session_type = NULL,
        provider_session_expires_at = pg_catalog.clock_timestamp() + interval '10 minutes'
    WHERE id = v_attempt_ids[2];
  EXCEPTION WHEN check_violation THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Ready provider session with NULL type must fail the CHECK';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (8, true, 'Ready provider-session metadata with NULL type is rejected');

  v_provider_expiry := pg_catalog.clock_timestamp() + interval '10 minutes';
  v_result := public.complete_payment_session_with_provider_session(
    v_attempt_ids[1], v_claim_tokens[1], 'ready', NULL,
    'https://checkout.wompi.co/l/provider-link-approved', v_provider_expiry,
    'provider-link-approved', 'payment_link', v_provider_expiry
  );
  IF v_result ->> 'status' <> 'ready'
    OR NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE id = v_attempt_ids[1]
        AND provider_session_id = 'provider-link-approved'
        AND provider_session_type = 'payment_link'
        AND provider_session_expires_at = checkout_expires_at
    ) THEN
    RAISE EXCEPTION 'A valid session must be completed and its provider metadata persisted';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (9, true, 'Valid ready session persists provider metadata');

  v_result := public.claim_payment_session(
    v_order_ids[1], v_user_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'ready'
    OR v_result ->> 'checkout_url' <> 'https://checkout.wompi.co/l/provider-link-approved' THEN
    RAISE EXCEPTION 'A completed session must be returned idempotently by the claim RPC';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (10, true, 'Retrying a completed claim returns its existing session');

  v_provider_expiry := pg_catalog.clock_timestamp() + interval '10 minutes';
  v_result := public.complete_payment_session_with_provider_session(
    v_attempt_ids[2], pg_catalog.gen_random_uuid(), 'ready', NULL,
    'https://checkout.wompi.co/l/invalid-claim', v_provider_expiry,
    'provider-link-invalid-claim', 'payment_link', v_provider_expiry
  );
  IF v_result ->> 'status' <> 'conflict'
    OR v_result ->> 'reason' <> 'claim_obsolete'
    OR NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE id = v_attempt_ids[2] AND session_state = 'creating'
        AND session_claim_token = v_claim_tokens[2]
        AND provider_session_id IS NULL AND checkout_url IS NULL
    ) THEN
    RAISE EXCEPTION 'An invalid claim token must not mutate the attempt';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (11, true, 'Invalid claim token is rejected without mutating the attempt');

  UPDATE public.payment_attempts
  SET session_claim_expires_at = pg_catalog.clock_timestamp() - interval '1 minute'
  WHERE id = v_attempt_ids[2];
  v_provider_expiry := pg_catalog.clock_timestamp() + interval '10 minutes';
  v_result := public.complete_payment_session_with_provider_session(
    v_attempt_ids[2], v_claim_tokens[2], 'ready', NULL,
    'https://checkout.wompi.co/l/expired-claim', v_provider_expiry,
    'provider-link-expired-claim', 'payment_link', v_provider_expiry
  );
  IF v_result ->> 'status' <> 'conflict'
    OR v_result ->> 'reason' <> 'claim_obsolete'
    OR NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE id = v_attempt_ids[2] AND session_state = 'creating'
        AND provider_session_id IS NULL AND checkout_url IS NULL
    ) THEN
    RAISE EXCEPTION 'An expired claim must not mutate the attempt';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (12, true, 'Expired claim is rejected without mutating the attempt');

  UPDATE public.payment_attempts
  SET provider_session_id = 'provider-link-old',
      provider_session_type = 'payment_link',
      provider_session_expires_at = pg_catalog.clock_timestamp() + interval '10 minutes'
  WHERE id = v_attempt_ids[3];
  v_provider_expiry := pg_catalog.clock_timestamp() + interval '10 minutes';
  v_result := public.complete_payment_session_with_provider_session(
    v_attempt_ids[3], v_claim_tokens[3], 'ready', NULL,
    'https://checkout.wompi.co/l/provider-link-new', v_provider_expiry,
    'provider-link-new', 'payment_link', v_provider_expiry
  );
  IF v_result ->> 'status' <> 'conflict'
    OR v_result ->> 'reason' <> 'provider_session_mismatch'
    OR NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE id = v_attempt_ids[3] AND session_state = 'creating'
        AND provider_session_id = 'provider-link-old'
        AND checkout_url IS NULL
    ) THEN
    RAISE EXCEPTION 'Incompatible pre-existing provider metadata must fail before base completion';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (13, true, 'Incompatible existing provider metadata is rejected before base completion');

  v_provider_expiry := pg_catalog.clock_timestamp() + interval '10 minutes';
  v_result := public.complete_payment_session_with_provider_session(
    v_attempt_ids[4], v_claim_tokens[4], 'ready', NULL,
    'https://checkout.wompi.co/l/provider-link-approved', v_provider_expiry,
    'provider-link-approved', 'payment_link', v_provider_expiry
  );
  IF v_result ->> 'status' <> 'conflict'
    OR v_result ->> 'reason' <> 'provider_session_already_recorded'
    OR NOT EXISTS (
      SELECT 1 FROM public.payment_attempts
      WHERE id = v_attempt_ids[4] AND session_state = 'creating'
        AND session_claim_token = v_claim_tokens[4]
        AND provider_session_id IS NULL AND checkout_url IS NULL
    ) THEN
    RAISE EXCEPTION 'Duplicate provider session must roll back the base ready transition';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (14, true, 'Duplicate provider session rolls back the base transition');

  v_provider_expiry := pg_catalog.clock_timestamp() + interval '10 minutes';
  v_result := public.complete_payment_session_with_provider_session(
    v_attempt_ids[5], v_claim_tokens[5], 'ready', NULL,
    'https://checkout.wompi.co/l/provider-link-voided', v_provider_expiry,
    'provider-link-voided', 'payment_link', v_provider_expiry
  );
  IF v_result ->> 'status' <> 'ready' THEN
    RAISE EXCEPTION 'The VOIDED event fixture needs a ready provider session';
  END IF;

  v_lookup := public.lookup_payment_link_session(
    'provider-link-approved', v_user_id, v_order_ids[1]
  );
  IF v_lookup ->> 'status' <> 'matched'
    OR (v_lookup ->> 'attempt_id')::uuid <> v_attempt_ids[1]
    OR (v_lookup ->> 'order_id')::uuid <> v_order_ids[1] THEN
    RAISE EXCEPTION 'Provider session lookup must associate the link with its attempt and order';
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (15, true, 'Provider link lookup associates its attempt and order');

  v_event_result := public.process_verified_wompi_event_after_requote(
    pg_catalog.repeat('a', 64), NULL, v_references[1], 'synthetic-approved-tx',
    'transaction.updated', 'approved', 1000, 'COP',
    pg_catalog.clock_timestamp(), NULL
  );
  IF v_event_result <> 'applied' THEN
    RAISE EXCEPTION 'A first approved event should apply, got %', v_event_result;
  END IF;

  v_event_result := public.process_verified_wompi_event_after_requote(
    pg_catalog.repeat('a', 64), NULL, v_references[1], 'synthetic-approved-tx',
    'transaction.updated', 'approved', 1000, 'COP',
    pg_catalog.clock_timestamp(), NULL
  );
  IF v_event_result <> 'duplicate' THEN
    RAISE EXCEPTION 'A repeated approved event should be duplicate, got %', v_event_result;
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (16, true, 'Duplicate approved event is idempotently rejected');

  IF NOT EXISTS (
    SELECT 1 FROM public.orders
    WHERE id = v_order_ids[1] AND status = 'paid' AND payment_status = 'paid'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.payments
    WHERE id = v_payment_ids[1] AND status = 'approved'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.inventory_reservations
    WHERE order_id = v_order_ids[1] AND status = 'consumed'
  ) THEN
    RAISE EXCEPTION 'Approved event must update order, payment, and reservation';
  END IF;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  IF v_stock <> 99 THEN
    RAISE EXCEPTION 'Approved duplicate processing must decrement inventory once; stock is %', v_stock;
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (17, true, 'Approved event updates payment/order and consumes inventory once');

  v_event_result := public.process_verified_wompi_event_after_requote(
    pg_catalog.repeat('b', 64), NULL, v_references[5], 'synthetic-voided-tx',
    'transaction.updated', 'voided', 1000, 'COP',
    pg_catalog.clock_timestamp(), NULL
  );
  IF v_event_result <> 'applied' THEN
    RAISE EXCEPTION 'A first VOIDED event should apply, got %', v_event_result;
  END IF;

  v_event_result := public.process_verified_wompi_event_after_requote(
    pg_catalog.repeat('b', 64), NULL, v_references[5], 'synthetic-voided-tx',
    'transaction.updated', 'voided', 1000, 'COP',
    pg_catalog.clock_timestamp(), NULL
  );
  IF v_event_result <> 'duplicate' THEN
    RAISE EXCEPTION 'A repeated VOIDED event should be duplicate, got %', v_event_result;
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (18, true, 'Duplicate VOIDED event is idempotently rejected');

  v_lookup := public.lookup_payment_link_session(
    'provider-link-voided', v_user_id, v_order_ids[5]
  );
  IF v_lookup ->> 'status' <> 'matched'
    OR v_lookup ->> 'session_state' <> 'voided' THEN
    RAISE EXCEPTION 'VOIDED payment links must remain correlatable';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.orders
    WHERE id = v_order_ids[5] AND status = 'cancelled' AND payment_status = 'cancelled'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.payments
    WHERE id = v_payment_ids[5] AND status = 'voided'
  ) THEN
    RAISE EXCEPTION 'VOIDED event must update the order and payment states';
  END IF;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  IF v_stock <> 99 THEN
    RAISE EXCEPTION 'VOIDED events must not decrement inventory; stock is %', v_stock;
  END IF;
  INSERT INTO pg_temp.wompi_session_tap_results VALUES
    (19, true, 'VOIDED event is correlatable and does not decrement inventory');
END;
$tests$;

SELECT CASE WHEN passed THEN 'ok ' ELSE 'not ok ' END || test_no || ' - ' || description
FROM pg_temp.wompi_session_tap_results
ORDER BY test_no;

SELECT CASE WHEN count(*) = 19
  THEN '# final plan check: 1..19 assertions recorded'
  ELSE '# final plan mismatch: expected 19, recorded ' || count(*)::text
END
FROM pg_temp.wompi_session_tap_results;

ROLLBACK;