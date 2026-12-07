BEGIN;

DO $assertions$
DECLARE
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_other_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_id uuid := pg_catalog.gen_random_uuid();
  v_order_id uuid := pg_catalog.gen_random_uuid();
  v_other_order_id uuid := pg_catalog.gen_random_uuid();
  v_late_order_id uuid := pg_catalog.gen_random_uuid();
  v_payment_id uuid := pg_catalog.gen_random_uuid();
  v_other_payment_id uuid := pg_catalog.gen_random_uuid();
  v_late_payment_id uuid := pg_catalog.gen_random_uuid();
  v_attempt_id uuid := pg_catalog.gen_random_uuid();
  v_other_attempt_id uuid := pg_catalog.gen_random_uuid();
  v_late_attempt_id uuid := pg_catalog.gen_random_uuid();
  v_session_id text := 'stage-session-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', '');
  v_other_session_id text := 'stage-session-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', '');
  v_late_session_id text := 'stage-session-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', '');
  v_expires_at timestamptz := pg_catalog.clock_timestamp() + interval '15 minutes';
  v_result jsonb;
  v_function_oid regprocedure;
  v_order_status text;
  v_payment_status text;
  v_attempt_status text;
  v_reservation_status text;
  v_stock integer;
  v_payment_count integer;
BEGIN
  v_function_oid := 'public.process_verified_wompi_event_by_provider_session(text,text,text,text,text,text,numeric,text,timestamptz,text,uuid,uuid)'::regprocedure;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS function_row
    WHERE function_row.oid = v_function_oid
      AND function_row.prorettype = 'jsonb'::regtype
      AND function_row.prosecdef
      AND 'search_path=""' = ANY(function_row.proconfig)
  ) THEN
    RAISE EXCEPTION 'Provider-session reconciliation RPC must be jsonb SECURITY DEFINER with an empty search_path';
  END IF;

  IF has_function_privilege('anon', v_function_oid, 'EXECUTE')
    OR has_function_privilege('authenticated', v_function_oid, 'EXECUTE')
    OR NOT has_function_privilege('service_role', v_function_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'Provider-session reconciliation RPC must be executable only by service_role';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES
    (
      v_user_id, 'authenticated', 'authenticated',
      'provider-session-' || v_user_id::text || '@example.invalid', '', v_now,
      '{}'::jsonb, '{}'::jsonb, v_now, v_now
    ),
    (
      v_other_user_id, 'authenticated', 'authenticated',
      'provider-session-' || v_other_user_id::text || '@example.invalid', '', v_now,
      '{}'::jsonb, '{}'::jsonb, v_now, v_now
    );

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id,
    'Provider session test category',
    'provider-session-' || v_category_id::text,
    true
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active
  )
  VALUES (
    v_product_id,
    v_category_id,
    'provider-session-' || v_product_id::text,
    'Provider session test product',
    'Synthetic',
    1000,
    'PROVIDER-SESSION-' || v_product_id::text,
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
      v_order_id, 'PROVIDER-SESSION-' || v_order_id::text,
      v_user_id, 'provider-session-' || v_user_id::text || '@example.invalid',
      'Synthetic Customer', '3000000000', 'pending_payment', v_now + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local',
      '{"recipientName":"Synthetic Customer","addressLine1":"Test Road 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('a', 64)
    ),
    (
      v_other_order_id, 'PROVIDER-SESSION-OTHER-' || v_other_order_id::text,
      v_other_user_id, 'provider-session-' || v_other_user_id::text || '@example.invalid',
      'Synthetic Customer', '3000000000', 'pending_payment', v_now + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local',
      '{"recipientName":"Synthetic Customer","addressLine1":"Test Road 2","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('b', 64)
    ),
    (
      v_late_order_id, 'PROVIDER-SESSION-LATE-' || v_late_order_id::text,
      v_user_id, 'provider-session-' || v_user_id::text || '@example.invalid',
      'Synthetic Customer', '3000000000', 'cancelled', v_now + interval '24 hours',
      'COP', 1000, 0, 0, 1000, 'local',
      '{"recipientName":"Synthetic Customer","addressLine1":"Test Road 3","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('c', 64)
    );

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity, unit_price, total_price
  )
  VALUES
    (v_order_id, v_product_id, 'Synthetic product', 'PROVIDER-SESSION-ITEM-1', 1, 1000, 1000),
    (v_other_order_id, v_product_id, 'Synthetic product', 'PROVIDER-SESSION-ITEM-2', 1, 1000, 1000),
    (v_late_order_id, v_product_id, 'Synthetic product', 'PROVIDER-SESSION-ITEM-3', 1, 1000, 1000);

  INSERT INTO public.inventory_reservations (
    order_id, product_id, quantity, status, expires_at
  )
  VALUES
    (v_order_id, v_product_id, 1, 'active', v_expires_at),
    (v_other_order_id, v_product_id, 1, 'active', v_expires_at),
    (v_late_order_id, v_product_id, 1, 'released', v_now - interval '1 minute');

  INSERT INTO public.payments (
    id, order_id, payment_provider, status, amount, currency
  )
  VALUES
    (v_payment_id, v_order_id, 'local', 'pending', 1000, 'COP'),
    (v_other_payment_id, v_other_order_id, 'local', 'pending', 1000, 'COP'),
    (v_late_payment_id, v_late_order_id, 'local', 'pending', 1000, 'COP');

  INSERT INTO public.payment_attempts (
    id, order_id, payment_id, reference, attempt_number, status,
    expected_amount, currency, session_state, checkout_url,
    checkout_expires_at, session_created_at, provider_session_id,
    provider_session_type, provider_session_expires_at
  )
  VALUES
    (
      v_attempt_id, v_order_id, v_payment_id,
      'provider-ref-' || v_order_id::text, 1, 'pending', 1000, 'COP',
      'ready', 'https://checkout.wompi.co/l/' || v_session_id,
      v_expires_at, v_now, v_session_id, 'payment_link', v_expires_at
    ),
    (
      v_other_attempt_id, v_other_order_id, v_other_payment_id,
      'provider-ref-' || v_other_order_id::text, 1, 'pending', 1000, 'COP',
      'ready', 'https://checkout.wompi.co/l/' || v_other_session_id,
      v_expires_at, v_now, v_other_session_id, 'payment_link', v_expires_at
    ),
    (
      v_late_attempt_id, v_late_order_id, v_late_payment_id,
      'provider-ref-' || v_late_order_id::text, 1, 'pending', 1000, 'COP',
      'ready', 'https://checkout.wompi.co/l/' || v_late_session_id,
      v_expires_at, v_now, v_late_session_id, 'payment_link', v_expires_at
    );

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-wrong-user', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-wrong-user', 'transaction.updated', 'approved',
    1000, 'COP', v_now, NULL, v_other_user_id, v_order_id
  );
  IF v_result ->> 'status' <> 'unmatched' THEN
    RAISE EXCEPTION 'A session queried as another user must be unmatched';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-wrong-order', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-wrong-order', 'transaction.updated', 'approved',
    1000, 'COP', v_now, NULL, v_user_id, v_other_order_id
  );
  IF v_result ->> 'status' <> 'unmatched' THEN
    RAISE EXCEPTION 'A session queried as another order must be unmatched';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-unknown-link', 'sha256'), 'hex'),
    NULL, 'unknown-payment-link', 'stage-tx-unknown-link', 'transaction.updated', 'approved',
    1000, 'COP', v_now, NULL, v_user_id, v_order_id
  );
  IF v_result ->> 'status' <> 'unmatched' THEN
    RAISE EXCEPTION 'An unknown Payment Link must be unmatched';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-wrong-amount', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-wrong-amount', 'transaction.updated', 'approved',
    999, 'COP', v_now, NULL, v_user_id, v_order_id
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_id;
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_id;
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_id;
  SELECT status INTO v_reservation_status
  FROM public.inventory_reservations
  WHERE order_id = v_order_id AND product_id = v_product_id;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  IF v_result ->> 'status' <> 'stale'
    OR v_order_status <> 'pending_payment'
    OR v_payment_status <> 'pending'
    OR v_attempt_status <> 'pending'
    OR v_reservation_status <> 'active'
    OR v_stock <> 10 THEN
    RAISE EXCEPTION 'An amount mismatch must be classified as stale';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-wrong-currency', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-wrong-currency', 'transaction.updated', 'approved',
    1000, 'USD', v_now, NULL, v_user_id, v_order_id
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_id;
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_id;
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_id;
  SELECT status INTO v_reservation_status
  FROM public.inventory_reservations
  WHERE order_id = v_order_id AND product_id = v_product_id;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  IF v_result ->> 'status' <> 'stale'
    OR v_order_status <> 'pending_payment'
    OR v_payment_status <> 'pending'
    OR v_attempt_status <> 'pending'
    OR v_reservation_status <> 'active'
    OR v_stock <> 10 THEN
    RAISE EXCEPTION 'A currency mismatch must be classified as stale';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-valid-approved', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-valid-approved', 'transaction.updated', 'approved',
    1000, 'COP', v_now, 'provider-reference-valid', v_user_id, v_order_id
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_id;
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_id;
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_id;
  SELECT status INTO v_reservation_status
  FROM public.inventory_reservations
  WHERE order_id = v_order_id AND product_id = v_product_id;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  SELECT pg_catalog.count(*) INTO v_payment_count
  FROM public.payments WHERE order_id = v_order_id;
  IF v_result ->> 'status' <> 'applied'
    OR (v_result ->> 'order_id')::uuid <> v_order_id
    OR (v_result ->> 'attempt_id')::uuid <> v_attempt_id
    OR v_order_status <> 'paid'
    OR v_payment_status <> 'approved'
    OR v_attempt_status <> 'approved'
    OR v_reservation_status <> 'consumed'
    OR v_stock <> 9
    OR v_payment_count <> 1 THEN
    RAISE EXCEPTION 'A valid approval must apply payment, consume its reservation and decrement stock exactly once';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-valid-approved', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-valid-approved', 'transaction.updated', 'approved',
    1000, 'COP', v_now, 'provider-reference-valid', v_user_id, v_order_id
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_id;
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_id;
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_id;
  SELECT status INTO v_reservation_status
  FROM public.inventory_reservations
  WHERE order_id = v_order_id AND product_id = v_product_id;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  SELECT pg_catalog.count(*) INTO v_payment_count
  FROM public.payments WHERE order_id = v_order_id;
  IF v_result ->> 'status' <> 'duplicate'
    OR v_order_status <> 'paid'
    OR v_payment_status <> 'approved'
    OR v_attempt_status <> 'approved'
    OR v_reservation_status <> 'consumed'
    OR v_stock <> 9
    OR v_payment_count <> 1 THEN
    RAISE EXCEPTION 'A duplicate event must not add a payment, change order state or consume stock again';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-late-approval', 'sha256'), 'hex'),
    NULL, v_late_session_id, 'stage-tx-late-approval', 'transaction.updated', 'approved',
    1000, 'COP', v_now, NULL, v_user_id, v_late_order_id
  );
  SELECT status INTO v_order_status
  FROM public.orders
  WHERE id = v_late_order_id;
  SELECT status INTO v_payment_status
  FROM public.payments
  WHERE id = v_late_payment_id;
  SELECT status INTO v_attempt_status
  FROM public.payment_attempts
  WHERE id = v_late_attempt_id;
  SELECT status INTO v_reservation_status
  FROM public.inventory_reservations
  WHERE order_id = v_late_order_id AND product_id = v_product_id;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  IF v_result ->> 'status' <> 'review_required'
    OR v_order_status <> 'payment_review'
    OR v_payment_status <> 'approved'
    OR v_attempt_status <> 'approved'
    OR v_reservation_status <> 'released'
    OR v_stock <> 9 THEN
    RAISE EXCEPTION 'A late approval for a cancelled order must enter review without consuming released stock';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-null-user', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-null-user', 'transaction.updated', 'approved',
    1000, 'COP', v_now, NULL, NULL, v_order_id
  );
  IF v_result ->> 'status' <> 'invalid' THEN
    RAISE EXCEPTION 'A null expected user must be rejected';
  END IF;

  v_result := public.process_verified_wompi_event_by_provider_session(
    pg_catalog.encode(extensions.digest('provider-session-null-order', 'sha256'), 'hex'),
    NULL, v_session_id, 'stage-tx-null-order', 'transaction.updated', 'approved',
    1000, 'COP', v_now, NULL, v_user_id, NULL
  );
  IF v_result ->> 'status' <> 'invalid' THEN
    RAISE EXCEPTION 'A null expected order must be rejected';
  END IF;
END;
$assertions$;

ROLLBACK;