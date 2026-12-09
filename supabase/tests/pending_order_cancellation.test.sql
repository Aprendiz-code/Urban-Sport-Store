BEGIN;

DO $tests$
DECLARE
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_other_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()
  ];
  v_order_cancel uuid := pg_catalog.gen_random_uuid();
  v_order_nonpending uuid := pg_catalog.gen_random_uuid();
  v_order_session uuid := pg_catalog.gen_random_uuid();
  v_order_late_approval uuid := pg_catalog.gen_random_uuid();
  v_order_approval_first uuid := pg_catalog.gen_random_uuid();
  v_order_foreign uuid := pg_catalog.gen_random_uuid();
  v_payment_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()
  ];
  v_rate_id uuid := pg_catalog.gen_random_uuid();
  v_quote_id uuid := pg_catalog.gen_random_uuid();
  v_claim_token uuid := pg_catalog.gen_random_uuid();
  v_attempt_id uuid;
  v_reference text;
  v_provider_session_id text;
  v_result jsonb;
  v_event_result text;
  v_rejected boolean;
  v_released_count integer;
  v_stock integer;
  v_attempt_status text;
  v_session_state text;
  v_checkout_url text;
  v_cancel_definition text;
  v_claim_definition text;
  v_event_definition text;
  v_link_expiry timestamptz := pg_catalog.clock_timestamp() + interval '10 minutes';
  v_address jsonb := '{
    "recipientName":"Synthetic Buyer",
    "addressLine1":"Synthetic Street 1",
    "city":"Bogota",
    "state":"Cundinamarca",
    "postalCode":"110111",
    "country":"CO",
    "phone":"3000000000"
  }'::jsonb;
BEGIN
  IF NOT has_function_privilege(
    'service_role', 'public.cancel_pending_order(uuid)', 'EXECUTE'
  ) OR has_function_privilege(
    'anon', 'public.cancel_pending_order(uuid)', 'EXECUTE'
  ) OR has_function_privilege(
    'authenticated', 'public.cancel_pending_order(uuid)', 'EXECUTE'
  ) THEN
    RAISE EXCEPTION 'Cancellation RPC execute privilege must be service_role-only';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS function_row
    WHERE function_row.oid = 'public.cancel_pending_order(uuid)'::regprocedure
      AND function_row.prosecdef
      AND 'search_path=""' = ANY(function_row.proconfig)
      AND function_row.proargnames = ARRAY['p_order_id']
  ) THEN
    RAISE EXCEPTION 'Cancellation RPC must be SECURITY DEFINER with a fixed search_path and no user-id argument';
  END IF;

  SELECT pg_catalog.pg_get_functiondef(
    'public.cancel_pending_order(uuid)'::regprocedure
  ) INTO v_cancel_definition;
  SELECT pg_catalog.pg_get_functiondef(
    'public.claim_payment_session(uuid,uuid,uuid)'::regprocedure
  ) INTO v_claim_definition;
  SELECT pg_catalog.pg_get_functiondef(
    'public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamptz,text)'::regprocedure
  ) INTO v_event_definition;

  IF pg_catalog.strpos(v_cancel_definition, 'pg_advisory_xact_lock') = 0
    OR pg_catalog.strpos(v_cancel_definition, '120120') = 0
    OR pg_catalog.strpos(v_cancel_definition, 'FOR UPDATE') = 0
    OR pg_catalog.strpos(v_claim_definition, 'pg_advisory_xact_lock') = 0
    OR pg_catalog.strpos(v_claim_definition, '120120') = 0
    OR pg_catalog.strpos(v_event_definition, 'FOR UPDATE') = 0 THEN
    RAISE EXCEPTION 'Cancellation, session creation, and event reconciliation must serialize on the order';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) VALUES
    (v_user_id, 'authenticated', 'authenticated',
      'cancel-test-' || v_user_id::text || '@example.invalid', '',
      pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
      pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()),
    (v_other_user_id, 'authenticated', 'authenticated',
      'cancel-test-' || v_other_user_id::text || '@example.invalid', '',
      pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
      pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp());

  INSERT INTO public.profiles (id, role, is_active)
  VALUES (v_user_id, 'CUSTOMER', true), (v_other_user_id, 'CUSTOMER', true);

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id, 'Cancellation test category',
    'cancel-test-' || v_category_id::text, true
  );

  INSERT INTO public.products (
    id, category_id, name, slug, sku, brand, price, stock, is_active,
    shipping_weight_grams, shipping_length_cm, shipping_width_cm,
    shipping_height_cm, shipping_declared_value_cop, shipping_units_per_guide
  ) VALUES
    (
      v_product_ids[1], v_category_id, 'Synthetic cancellation product 1',
      'cancel-test-' || v_product_ids[1]::text,
      'CANCEL-' || pg_catalog.substr(pg_catalog.replace(v_product_ids[1]::text, '-', ''), 1, 12),
      'Test', 1000, 20, true, 1000, 10, 10, 10, 1000, 1
    ),
    (
      v_product_ids[2], v_category_id, 'Synthetic cancellation product 2',
      'cancel-test-' || v_product_ids[2]::text,
      'CANCEL-' || pg_catalog.substr(pg_catalog.replace(v_product_ids[2]::text, '-', ''), 1, 12),
      'Test', 1000, 20, true, 1000, 10, 10, 10, 1000, 1
    );

  INSERT INTO public.shipping_rates (
    id, carrier, origin_code, origin_city, origin_department,
    destination_code, destination_city, destination_department,
    route_category, min_billable_weight_grams, max_billable_weight_grams,
    base_rate_cop, handling_type, handling_value, handling_basis,
    handling_rounding, estimated_delivery_business_days, valid_from, valid_until,
    is_active
  ) VALUES (
    v_rate_id, 'coordinadora', '11001000', 'Bogota', 'Cundinamarca',
    '11001000', 'Bogota', 'Cundinamarca', 'Local', 1, 100000,
    1, 'fixed', 0, 'per_guide', 'exact', 1,
    CURRENT_DATE, CURRENT_DATE + 30, true
  );

  INSERT INTO public.orders (
    id, order_number, user_id, email, customer_name, phone, status,
    payment_status, expires_at, currency, subtotal, discount_amount,
    shipping_amount, total, payment_provider, shipping_address,
    idempotency_key, request_hash
  ) VALUES
    (
      v_order_cancel, 'CANCEL-' || v_order_cancel::text, v_user_id,
      'cancel-test@example.invalid', 'Synthetic Buyer', '3000000000',
      'pending_payment', 'pending', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local', v_address,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('a', 64)
    ),
    (
      v_order_nonpending, 'CANCEL-' || v_order_nonpending::text, v_user_id,
      'cancel-test@example.invalid', 'Synthetic Buyer', '3000000000',
      'payment_review', 'pending', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local', v_address,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('b', 64)
    ),
    (
      v_order_session, 'CANCEL-' || v_order_session::text, v_user_id,
      'cancel-test@example.invalid', 'Synthetic Buyer', '3000000000',
      'pending_payment', 'pending', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local', v_address,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('c', 64)
    ),
    (
      v_order_late_approval, 'CANCEL-' || v_order_late_approval::text, v_user_id,
      'cancel-test@example.invalid', 'Synthetic Buyer', '3000000000',
      'pending_payment', 'pending', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local', v_address,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('d', 64)
    ),
    (
      v_order_approval_first, 'CANCEL-' || v_order_approval_first::text, v_user_id,
      'cancel-test@example.invalid', 'Synthetic Buyer', '3000000000',
      'pending_payment', 'pending', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local', v_address,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('e', 64)
    ),
    (
      v_order_foreign, 'CANCEL-' || v_order_foreign::text, v_other_user_id,
      'cancel-test-foreign@example.invalid', 'Synthetic Other Buyer', '3000000000',
      'pending_payment', 'pending', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local', v_address,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('f', 64)
    );

  INSERT INTO public.shipping_quotes (
    id, user_id, carrier, currency, amount_cop, covered,
    estimated_delivery_business_days, billable_weight_grams, package_count,
    origin_code, destination_code, address_snapshot, items_snapshot,
    products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot,
    expires_at, status, consumed_order_id, consumed_at
  ) VALUES (
    v_quote_id, v_user_id, 'coordinadora', 'COP', 1, true,
    1, 1000, 1, '11001000', '11001000', v_address,
    '[{"productId":"synthetic","quantity":1}]'::jsonb,
    '[{"productId":"synthetic","quantity":1}]'::jsonb,
    1000, v_rate_id, '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp() + interval '1 hour',
    'consumed', v_order_session, pg_catalog.clock_timestamp()
  );

  UPDATE public.orders
  SET shipping_quote_id = v_quote_id, shipping_provider = 'coordinadora'
  WHERE id = v_order_session;

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity, unit_price, total_price
  ) VALUES
    (v_order_session, v_product_ids[1], 'Synthetic session product', 'CANCEL-SESSION', 1, 1000, 1000),
    (v_order_late_approval, v_product_ids[1], 'Synthetic late approval product', 'CANCEL-LATE', 1, 1000, 1000),
    (v_order_approval_first, v_product_ids[1], 'Synthetic approval product', 'CANCEL-APPROVAL', 1, 1000, 1000);

  INSERT INTO public.inventory_reservations (
    order_id, product_id, quantity, status, expires_at
  ) VALUES
    (v_order_cancel, v_product_ids[1], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_cancel, v_product_ids[2], 1, 'released', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_nonpending, v_product_ids[1], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_session, v_product_ids[1], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_late_approval, v_product_ids[1], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_approval_first, v_product_ids[1], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_foreign, v_product_ids[1], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes');

  INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
  SELECT payment_id, order_id, 'local', 'pending', 1000, 'COP'
  FROM unnest(
    v_payment_ids,
    ARRAY[
      v_order_cancel, v_order_nonpending, v_order_session,
      v_order_late_approval, v_order_approval_first, v_order_foreign
    ]
  ) AS payment_fixture(payment_id, order_id);

  INSERT INTO public.payment_attempts (
    order_id, payment_id, reference, attempt_number, status, expected_amount, currency
  ) VALUES
    (
      v_order_late_approval, v_payment_ids[4],
      'cancel-late-' || pg_catalog.replace(v_order_late_approval::text, '-', ''),
      1, 'pending', 1000, 'COP'
    ),
    (
      v_order_approval_first, v_payment_ids[5],
      'cancel-first-' || pg_catalog.replace(v_order_approval_first::text, '-', ''),
      1, 'pending', 1000, 'COP'
    );

  -- The authenticated owner below is deliberately not the order's owner.
  -- SQL can enforce the RPC role boundary; end-user ownership is verified by the API unit test.
  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    pg_catalog.jsonb_build_object('role', 'authenticated', 'sub', v_user_id::text)::text,
    true
  );
  v_rejected := false;
  BEGIN
    PERFORM public.cancel_pending_order(v_order_foreign);
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'An authenticated direct caller was allowed to invoke the service-role RPC';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  v_result := public.cancel_pending_order(v_order_cancel);
  IF v_result ->> 'status' <> 'cancelled'
    OR (v_result ->> 'released_reservations')::integer <> 1
    OR (SELECT status::text FROM public.orders WHERE id = v_order_cancel) <> 'cancelled'
    OR (SELECT status FROM public.inventory_reservations
        WHERE order_id = v_order_cancel AND product_id = v_product_ids[1]) <> 'released'
    OR (SELECT status FROM public.inventory_reservations
        WHERE order_id = v_order_cancel AND product_id = v_product_ids[2]) <> 'released'
    OR (SELECT payment_status FROM public.orders WHERE id = v_order_cancel) <> 'pending'
    OR (SELECT stock FROM public.products WHERE id = v_product_ids[1]) <> 20 THEN
    RAISE EXCEPTION 'Valid cancellation must cancel the order, release only active reservations, and preserve stock';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.cancel_pending_order(v_order_cancel);
  EXCEPTION WHEN SQLSTATE '55000' THEN
    v_rejected := true;
  END;
  SELECT pg_catalog.count(*)::integer INTO v_released_count
  FROM public.inventory_reservations
  WHERE order_id = v_order_cancel AND status = 'released';
  IF NOT v_rejected OR v_released_count <> 2 THEN
    RAISE EXCEPTION 'A repeated cancellation must conflict without releasing reservations again';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.cancel_pending_order(v_order_nonpending);
  EXCEPTION WHEN SQLSTATE '55000' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected
    OR (SELECT status FROM public.inventory_reservations WHERE order_id = v_order_nonpending) <> 'active' THEN
    RAISE EXCEPTION 'A non-pending order must remain unchanged';
  END IF;

  v_result := public.claim_payment_session(
    v_order_session, v_user_id, v_claim_token
  );
  IF v_result ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'Synthetic session fixture could not be claimed';
  END IF;
  v_attempt_id := (v_result ->> 'attempt_id')::uuid;

  PERFORM public.cancel_pending_order(v_order_session);
  v_result := public.claim_payment_session(
    v_order_session, v_user_id, pg_catalog.gen_random_uuid()
  );
  IF v_result ->> 'status' <> 'conflict' THEN
    RAISE EXCEPTION 'A session claim after cancellation must be rejected';
  END IF;

  v_provider_session_id :=
    'cancel-test-link-' || pg_catalog.replace(v_order_session::text, '-', '');
  v_result := public.complete_payment_session_with_provider_session(
    v_attempt_id,
    v_claim_token,
    'ready',
    NULL,
    'https://checkout.wompi.co/l/synthetic-cancel-test',
    v_link_expiry,
    v_provider_session_id,
    'payment_link',
    v_link_expiry
  );
  SELECT attempt.status, attempt.session_state, attempt.checkout_url
  INTO v_attempt_status, v_session_state, v_checkout_url
  FROM public.payment_attempts AS attempt
  WHERE attempt.id = v_attempt_id;
  IF v_result ->> 'status' <> 'outcome_unknown'
    OR v_attempt_status <> 'created'
    OR v_session_state <> 'outcome_unknown'
    OR v_checkout_url IS NOT NULL
    OR (SELECT provider_session_id FROM public.payment_attempts WHERE id = v_attempt_id)
      IS DISTINCT FROM v_provider_session_id THEN
    RAISE EXCEPTION 'A session completing after cancellation must retain its ID without exposing a ready link';
  END IF;

  PERFORM public.cancel_pending_order(v_order_late_approval);
  v_reference :=
    'cancel-late-' || pg_catalog.replace(v_order_late_approval::text, '-', '');
  v_event_result := public.process_verified_wompi_event(
    pg_catalog.repeat('a', 64), NULL, v_reference,
    'cancel-late-tx-' || pg_catalog.replace(v_order_late_approval::text, '-', ''),
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp(), NULL
  );
  IF v_event_result <> 'review_required'
    OR (SELECT status::text FROM public.orders WHERE id = v_order_late_approval) <> 'payment_review'
    OR (SELECT payment_status FROM public.orders WHERE id = v_order_late_approval) <> 'paid'
    OR (SELECT status FROM public.inventory_reservations WHERE order_id = v_order_late_approval) <> 'released'
    OR (SELECT status FROM public.payment_attempts WHERE order_id = v_order_late_approval) <> 'approved'
    OR (SELECT status FROM public.payments WHERE order_id = v_order_late_approval) <> 'approved'
    OR (SELECT processing_result FROM public.payment_events
        WHERE event_fingerprint = pg_catalog.repeat('a', 64)) <> 'review_required'
    OR (SELECT stock FROM public.products WHERE id = v_product_ids[1]) <> 20 THEN
    RAISE EXCEPTION 'A late approval must be traceable for review and must not consume released stock';
  END IF;
  IF public.process_verified_wompi_event(
    pg_catalog.repeat('a', 64), NULL, v_reference,
    'cancel-late-tx-' || pg_catalog.replace(v_order_late_approval::text, '-', ''),
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp(), NULL
  ) <> 'duplicate' THEN
    RAISE EXCEPTION 'A repeated late-approval event must remain idempotent';
  END IF;

  v_reference :=
    'cancel-first-' || pg_catalog.replace(v_order_approval_first::text, '-', '');
  v_event_result := public.process_verified_wompi_event(
    pg_catalog.repeat('b', 64), NULL, v_reference,
    'cancel-first-tx-' || pg_catalog.replace(v_order_approval_first::text, '-', ''),
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp(), NULL
  );
  IF v_event_result <> 'applied'
    OR (SELECT status::text FROM public.orders WHERE id = v_order_approval_first) <> 'paid'
    OR (SELECT status FROM public.inventory_reservations WHERE order_id = v_order_approval_first) <> 'consumed' THEN
    RAISE EXCEPTION 'An approval that wins the order lock must consume its reservation';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.cancel_pending_order(v_order_approval_first);
  EXCEPTION WHEN SQLSTATE '55000' THEN
    v_rejected := true;
  END;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[1];
  IF NOT v_rejected OR v_stock <> 19
    OR (SELECT status FROM public.inventory_reservations WHERE order_id = v_order_approval_first) <> 'consumed' THEN
    RAISE EXCEPTION 'Cancellation after approval must not release consumed stock';
  END IF;
END;
$tests$;

ROLLBACK;
