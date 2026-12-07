BEGIN;

DO $tests$
DECLARE
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_id uuid := pg_catalog.gen_random_uuid();
  v_order_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()
  ];
  v_payment_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid()
  ];
  v_link_ids text[] := ARRAY[
    'cancel-active-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
    'cancel-unknown-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
    'cancel-safe-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', '')
  ];
  v_references text[] := ARRAY[
    'cancel-active-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
    'cancel-unknown-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
    'cancel-safe-' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', '')
  ];
  v_result jsonb;
  v_definition text;
  v_attempt_status text;
  v_payment_status text;
  v_reservation_status text;
  v_session_created_at timestamptz;
  v_session_expires_at timestamptz;
  i integer;
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'cancel-rpc-' || v_user_id::text || '@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );

  INSERT INTO public.profiles (id, role, is_active)
  VALUES (v_user_id, 'CUSTOMER', true)
  ON CONFLICT (id) DO UPDATE SET role = 'CUSTOMER', is_active = true;

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (v_category_id, 'Cancellation RPC test', 'cancel-rpc-' || v_category_id::text, true);

  INSERT INTO public.products (id, category_id, name, slug, sku, price, stock, is_active)
  VALUES (v_product_id, v_category_id, 'Cancellation fixture', 'cancel-rpc-' || v_product_id::text,
          'CANCEL-' || pg_catalog.replace(v_product_id::text, '-', ''), 1000, 5, true);

  FOR i IN 1..6 LOOP
    INSERT INTO public.orders (
      id, order_number, user_id, email, customer_name, status, payment_status,
      currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
      shipping_address, expires_at, idempotency_key, request_hash
    ) VALUES (
      v_order_ids[i], 'CANCEL-' || pg_catalog.replace(v_order_ids[i]::text, '-', ''),
      v_user_id, 'cancel-rpc-' || v_user_id::text || '@example.invalid', 'SQL fixture',
      (CASE WHEN i = 2 THEN 'cancelled' ELSE 'pending_payment' END)::public.order_status,
      'pending', 'COP', 1000, 0, 0, 1000, 'wompi', '{}'::jsonb,
      pg_catalog.clock_timestamp() + interval '20 minutes',
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('a', 64)
    );
  END LOOP;

  FOR i IN 1..4 LOOP
    INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
    VALUES (
      v_payment_ids[i], v_order_ids[i + 2], 'wompi',
      CASE WHEN i = 4 THEN 'approved' ELSE 'pending' END, 1000, 'COP'
    );
  END LOOP;

  FOR i IN 1..3 LOOP
    v_session_created_at := pg_catalog.clock_timestamp();
    v_session_expires_at := v_session_created_at + interval '20 minutes';
    INSERT INTO public.payment_attempts (
      order_id, payment_id, reference, attempt_number, status, expected_amount,
      currency, session_state, checkout_url, checkout_expires_at, session_created_at,
      provider_session_id, provider_session_type, provider_session_expires_at
    ) VALUES (
      v_order_ids[i + 2], v_payment_ids[i], v_references[i], 1, 'created',
      1000, 'COP', 'ready', 'https://checkout.wompi.co/l/' || v_link_ids[i],
      v_session_expires_at, v_session_created_at,
      v_link_ids[i], 'payment_link', v_session_expires_at
    );
  END LOOP;

  INSERT INTO public.payment_attempts (
    order_id, payment_id, reference, attempt_number, status, expected_amount, currency
  ) VALUES (
    v_order_ids[6], v_payment_ids[4], 'cancel-approved-' || v_order_ids[6]::text,
    1, 'approved', 1000, 'COP'
  );

  INSERT INTO public.inventory_reservations (order_id, product_id, quantity, status, expires_at)
  VALUES (v_order_ids[5], v_product_id, 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes');

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  v_result := public.cancel_pending_order(pg_catalog.gen_random_uuid(), v_user_id, '[]'::jsonb);
  IF v_result ->> 'status' <> 'not_found_or_not_owned' THEN
    RAISE EXCEPTION 'Nonexistent order was not hidden';
  END IF;

  v_result := public.cancel_pending_order(v_order_ids[1], pg_catalog.gen_random_uuid(), '[]'::jsonb);
  IF v_result ->> 'status' <> 'not_found_or_not_owned' THEN
    RAISE EXCEPTION 'Foreign order ownership was not enforced';
  END IF;

  v_result := public.cancel_pending_order(v_order_ids[2], v_user_id, '[]'::jsonb);
  IF v_result ->> 'status' <> 'cancelled' THEN
    RAISE EXCEPTION 'Already-cancelled order was not idempotent';
  END IF;

  v_result := public.cancel_pending_order(
    v_order_ids[3], v_user_id,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'provider_session_id', v_link_ids[1], 'reference', v_references[1],
      'link_active', true, 'transactions_terminal', true,
      'verified_at', pg_catalog.clock_timestamp()
    ))
  );
  IF v_result ->> 'status' <> 'payment_link_active' THEN
    RAISE EXCEPTION 'Active Payment Link did not block cancellation';
  END IF;

  v_result := public.cancel_pending_order(v_order_ids[4], v_user_id, '[]'::jsonb);
  IF v_result ->> 'status' <> 'payment_link_unknown' THEN
    RAISE EXCEPTION 'Unknown Payment Link did not fail closed';
  END IF;

  v_result := public.cancel_pending_order(
    v_order_ids[5], v_user_id,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'provider_session_id', v_link_ids[3], 'reference', v_references[3],
      'link_active', false, 'transactions_terminal', true,
      'verified_at', pg_catalog.clock_timestamp()
    ))
  );
  IF v_result ->> 'status' <> 'cancelled'
     OR (v_result ->> 'released_reservations')::integer <> 1 THEN
    RAISE EXCEPTION 'Verified terminal Payment Link did not cancel and release reservation';
  END IF;

  v_result := public.cancel_pending_order(
    v_order_ids[5], v_user_id,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'provider_session_id', v_link_ids[3], 'reference', v_references[3],
      'link_active', false, 'transactions_terminal', true,
      'verified_at', pg_catalog.clock_timestamp()
    ))
  );
  IF v_result ->> 'status' <> 'cancelled'
     OR (v_result ->> 'released_reservations')::integer <> 0 THEN
    RAISE EXCEPTION 'Repeated cancellation released inventory more than once';
  END IF;

  SELECT attempt.status INTO v_attempt_status
  FROM public.payment_attempts AS attempt WHERE attempt.order_id = v_order_ids[5];
  SELECT payment.status INTO v_payment_status
  FROM public.payments AS payment WHERE payment.order_id = v_order_ids[5];
  SELECT reservation.status INTO v_reservation_status
  FROM public.inventory_reservations AS reservation WHERE reservation.order_id = v_order_ids[5];
  IF v_attempt_status <> 'voided' OR v_payment_status <> 'voided'
     OR v_reservation_status <> 'released'
     OR (SELECT count(*) FROM public.inventory_reservations WHERE order_id = v_order_ids[5]) <> 1 THEN
    RAISE EXCEPTION 'Cancellation did not preserve and terminalize payment/reservation history';
  END IF;

  v_result := public.cancel_pending_order(v_order_ids[6], v_user_id, '[]'::jsonb);
  IF v_result ->> 'status' <> 'payment_approved' THEN
    RAISE EXCEPTION 'Approved payment was not protected from cancellation';
  END IF;

  SELECT pg_catalog.pg_get_functiondef(
    'public.cancel_pending_order(uuid,uuid,jsonb)'::regprocedure
  ) INTO v_definition;
  IF v_definition NOT LIKE '%pg_advisory_xact_lock%'
     OR v_definition NOT LIKE '%FOR UPDATE%' THEN
    RAISE EXCEPTION 'Cancellation RPC is missing advisory or row locks';
  END IF;
END;
$tests$;

ROLLBACK;