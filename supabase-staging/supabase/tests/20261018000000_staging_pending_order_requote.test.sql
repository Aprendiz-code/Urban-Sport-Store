BEGIN;

CREATE TEMP TABLE gate3_tap_results (
  test_no integer PRIMARY KEY,
  passed boolean NOT NULL,
  description text NOT NULL
) ON COMMIT DROP;

SELECT '1..20';

DO $assertions$
DECLARE
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_today date := (pg_catalog.clock_timestamp() AT TIME ZONE 'America/Bogota')::date;
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_id uuid := pg_catalog.gen_random_uuid();
  v_order_id uuid := pg_catalog.gen_random_uuid();
  v_rate_id uuid := pg_catalog.gen_random_uuid();
  v_old_quote_id uuid := pg_catalog.gen_random_uuid();
  v_new_quote_id uuid := pg_catalog.gen_random_uuid();
  v_payment_id uuid := pg_catalog.gen_random_uuid();
  v_attempt_id uuid := pg_catalog.gen_random_uuid();
  v_order_expires_at timestamptz;
  v_old_idempotency uuid := pg_catalog.gen_random_uuid();
  v_old_request_hash text := pg_catalog.repeat('a', 64);
  v_address jsonb := '{
    "recipientName":"Synthetic Customer",
    "addressLine1":"Synthetic Street 1",
    "city":"Bogotá",
    "state":"Cundinamarca",
    "postalCode":"110111",
    "country":"CO",
    "phone":"+573000000000"
  }'::jsonb;
  v_items jsonb;
  v_products_snapshot jsonb;
  v_rate_snapshot jsonb;
  v_quote_snapshot jsonb;
  v_result jsonb;
  v_claim_result jsonb;
  v_complete_result jsonb;
  v_event_result text;
  v_claim_token uuid := pg_catalog.gen_random_uuid();
  v_retry_claim_token uuid := pg_catalog.gen_random_uuid();
  v_order_updated_at timestamptz;
  v_order_total_before numeric;
  v_payment_amount_before numeric;
  v_quote_status_before text;
  v_reservation_expiry_before timestamptz;
  v_stock_before integer;
  v_attempt_count_before integer;
  v_total numeric;
  v_payment_amount numeric;
  v_stock integer;
  v_order_status text;
  v_payment_status text;
  v_reservation_status text;
  v_reservation_expiry timestamptz;
  v_before_expiry timestamptz;
  v_fingerprint text := pg_catalog.encode(
    extensions.digest('synthetic-late-approval-after-requote', 'sha256'), 'hex'
  );
BEGIN
  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'requote-' || v_user_id::text || '@example.invalid', '', v_now,
    '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb,
    v_now, v_now
  );

  INSERT INTO pg_temp.gate3_tap_results VALUES (1, EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = v_user_id AND role = 'CUSTOMER' AND is_active IS TRUE
  ), 'synthetic auth user receives active customer profile');

  INSERT INTO public.categories (id, name, slug, is_active, sort_order)
  VALUES (v_category_id, 'Requote synthetic category',
    'requote-' || v_category_id::text, true, 0);

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active,
    shipping_weight_grams, shipping_length_cm, shipping_width_cm,
    shipping_height_cm, shipping_declared_value_cop, shipping_units_per_guide
  ) VALUES (
    v_product_id, v_category_id, 'requote-' || v_product_id::text,
    'Synthetic shipping product', 'Test', 1000, 'REQUOTE-' || v_product_id::text,
    10, true, 1000, 20, 20, 10, 1000, 1
  );

  INSERT INTO public.shipping_rates (
    id, carrier, origin_code, origin_city, origin_department,
    destination_code, destination_city, destination_department, route_category,
    min_billable_weight_grams, max_billable_weight_grams, base_rate_cop,
    handling_type, handling_value, handling_basis, handling_rounding,
    tax_status, estimated_delivery_business_days, valid_from, valid_until,
    is_active, created_at, updated_at
  ) VALUES (
    v_rate_id, 'coordinadora', '11001000', 'Bogotá', 'Cundinamarca',
    '11001000', 'Bogotá', 'Cundinamarca', 'Local',
    1000, 2000, 9000, 'percentage', 1, 'declared_value', 'exact',
    'unspecified', 1, v_today - 1, v_today + 30, true, v_now, v_now
  );

  v_items := pg_catalog.jsonb_build_array(
    pg_catalog.jsonb_build_object('productId', v_product_id, 'quantity', 1)
  );
  v_products_snapshot := pg_catalog.jsonb_build_array(
    pg_catalog.jsonb_build_object(
      'productId', v_product_id,
      'sku', 'REQUOTE-' || v_product_id::text,
      'quantity', 1,
      'realWeightGrams', 1000,
      'lengthCm', 20,
      'widthCm', 20,
      'heightCm', 10,
      'declaredValueCop', 1000,
      'unitsPerGuide', 1
    )
  );
  v_rate_snapshot := pg_catalog.jsonb_build_object(
    'originCode', '11001000',
    'originCity', 'Bogotá',
    'originDepartment', 'Cundinamarca',
    'destinationCode', '11001000',
    'destinationCity', 'Bogotá',
    'destinationDepartment', 'Cundinamarca',
    'routeCategory', 'Local',
    'minBillableWeightGrams', 1000,
    'maxBillableWeightGrams', 2000,
    'baseRateCop', 9000,
    'handlingType', 'percentage',
    'handlingValue', 1,
    'handlingBasis', 'declared_value',
    'handlingRounding', 'exact',
    'estimatedDeliveryBusinessDays', 1,
    'validFrom', (v_today - 1)::text,
    'validUntil', (v_today + 30)::text
  );

  INSERT INTO public.shipping_quotes (
    id, user_id, carrier, currency, amount_cop, covered,
    estimated_delivery_business_days, billable_weight_grams, package_count,
    origin_code, destination_code, address_snapshot, items_snapshot,
    products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot,
    expires_at, status, created_at
  ) VALUES (
    v_old_quote_id, v_user_id, 'coordinadora', 'COP', 1, true, 1, 1600, 1,
    '11001000', '11001000', v_address, v_items, v_products_snapshot,
    1000, v_rate_id, v_rate_snapshot,
    '{"provider":"coordinadora","calculatedBy":"urban_sport_store"}'::jsonb,
    v_now + interval '30 minutes', 'issued', v_now
  );

  v_order_expires_at := v_now + interval '24 hours';
  INSERT INTO public.orders (
    id, order_number, user_id, email, customer_name, phone, status, expires_at,
    currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
    shipping_address, idempotency_key, request_hash, shipping_provider,
    shipping_quote_id, shipping_quote_snapshot, created_at, updated_at
  ) VALUES (
    v_order_id, 'REQ-' || v_order_id::text, v_user_id,
    'synthetic-' || v_user_id::text || '@example.invalid', 'Synthetic Customer',
    '+573000000000', 'pending_payment', v_order_expires_at, 'COP', 1000, 0,
    1, 1001, 'local', v_address, v_old_idempotency, v_old_request_hash,
    'coordinadora', v_old_quote_id,
    '{"provider":"coordinadora","calculatedBy":"urban_sport_store"}'::jsonb,
    v_now, v_now
  );

  UPDATE public.shipping_quotes
  SET status = 'consumed', consumed_order_id = v_order_id, consumed_at = v_now
  WHERE id = v_old_quote_id;

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity,
    unit_price, total_price, created_at
  ) VALUES (
    v_order_id, v_product_id, 'Synthetic shipping product',
    'REQUOTE-' || v_product_id::text, 1, 1000, 1000, v_now
  );

  INSERT INTO public.payments (
    id, order_id, payment_provider, status, amount, currency, created_at
  ) VALUES (v_payment_id, v_order_id, 'local', 'pending', 1001, 'COP', v_now);

  INSERT INTO public.payment_attempts (
    id, order_id, payment_id, reference, attempt_number, status,
    transaction_id, expected_amount, currency, session_state,
    session_error_code, created_at, updated_at
  ) VALUES (
    v_attempt_id, v_order_id, v_payment_id,
    'terminal-' || v_attempt_id::text, 1, 'error', NULL, 1001,
    'COP', 'failed', 'provider_rejected', v_now, v_now
  );

  INSERT INTO public.inventory_reservations (
    order_id, product_id, quantity, status, expires_at, created_at
  ) VALUES (
    v_order_id, v_product_id, 1, 'active', v_now - interval '1 minute', v_now - interval '21 minutes'
  );

  INSERT INTO public.shipping_quotes (
    id, user_id, carrier, currency, amount_cop, covered,
    estimated_delivery_business_days, billable_weight_grams, package_count,
    origin_code, destination_code, address_snapshot, items_snapshot,
    products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot,
    expires_at, status, created_at
  ) VALUES (
    v_new_quote_id, v_user_id, 'coordinadora', 'COP', 9010, true, 1, 1600, 1,
    '11001000', '11001000', v_address, v_items, v_products_snapshot,
    1000, v_rate_id, v_rate_snapshot,
    pg_catalog.jsonb_build_object(
      'id', v_new_quote_id,
      'provider', 'coordinadora',
      'calculatedBy', 'urban_sport_store',
      'currency', 'COP',
      'amountCop', 9010,
      'coverage', pg_catalog.jsonb_build_object(
        'covered', true, 'originCode', '11001000', 'destinationCode', '11001000'
      ),
      'estimatedDeliveryBusinessDays', 1,
      'billableWeightGrams', 1600,
      'packageCount', 1,
      'subtotalCop', 1000,
      'rateId', v_rate_id,
      'rate', v_rate_snapshot,
      'address', v_address,
      'items', v_items,
      'products', v_products_snapshot,
      'expiresAt', (v_now + interval '30 minutes')
    ),
    v_now + interval '30 minutes', 'issued', v_now
  );

  UPDATE public.inventory_reservations
  SET expires_at = v_now + interval '20 minutes'
  WHERE order_id = v_order_id AND product_id = v_product_id;

  v_claim_result := public.claim_payment_session(v_order_id, v_user_id, v_claim_token);
  INSERT INTO pg_temp.gate3_tap_results VALUES (2,
    COALESCE(v_claim_result ->> 'status' = 'claimed', false),
    'claim before requote creates a payment session');

  v_result := public.confirm_pending_order_requote(
    v_order_id, v_user_id, v_new_quote_id, '11001000', v_address, v_items,
    10010, (SELECT updated_at FROM public.orders WHERE id = v_order_id)
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (3,
    COALESCE(v_result ->> 'status' = 'conflict'
      AND v_result ->> 'reason' = 'attempt_not_terminal', false),
    'claim before requote blocks requote');

  UPDATE public.payment_attempts
  SET status = 'error', session_state = 'failed', session_claim_token = NULL,
      session_claim_expires_at = NULL, session_error_code = 'provider_rejected',
      updated_at = v_now
  WHERE id = (v_claim_result ->> 'attempt_id')::uuid;
  UPDATE public.inventory_reservations
  SET expires_at = v_now - interval '1 minute'
  WHERE order_id = v_order_id AND product_id = v_product_id;

  SELECT total, updated_at INTO v_order_total_before, v_order_updated_at
  FROM public.orders WHERE id = v_order_id;
  SELECT amount INTO v_payment_amount_before FROM public.payments WHERE id = v_payment_id;
  SELECT status INTO v_quote_status_before FROM public.shipping_quotes WHERE id = v_new_quote_id;
  SELECT expires_at INTO v_reservation_expiry_before
  FROM public.inventory_reservations WHERE order_id = v_order_id AND product_id = v_product_id;
  SELECT stock INTO v_stock_before FROM public.products WHERE id = v_product_id;

  v_result := public.confirm_pending_order_requote(
    v_order_id, v_user_id, v_new_quote_id, '11001000', v_address, v_items,
    9000, v_order_updated_at
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (4,
    COALESCE(v_result ->> 'status' = 'confirmation_required'
      AND (v_result ->> 'total')::numeric = 10010, false),
    'changed total requires explicit confirmation');

  INSERT INTO pg_temp.gate3_tap_results VALUES (5, NOT (
    (SELECT total FROM public.orders WHERE id = v_order_id) IS DISTINCT FROM v_order_total_before
    OR (SELECT updated_at FROM public.orders WHERE id = v_order_id) IS DISTINCT FROM v_order_updated_at
    OR (SELECT amount FROM public.payments WHERE id = v_payment_id) IS DISTINCT FROM v_payment_amount_before
    OR (SELECT status FROM public.shipping_quotes WHERE id = v_new_quote_id) IS DISTINCT FROM v_quote_status_before
    OR (SELECT expires_at FROM public.inventory_reservations
      WHERE order_id = v_order_id AND product_id = v_product_id) IS DISTINCT FROM v_reservation_expiry_before
    OR (SELECT stock FROM public.products WHERE id = v_product_id) IS DISTINCT FROM v_stock_before
    OR EXISTS (SELECT 1 FROM public.audit_logs
      WHERE entity = 'orders' AND entity_id = v_order_id::text
        AND action = 'pending_order_requoted')
  ), 'confirmation required leaves order payment quote reservation audit and stock unchanged');

  SELECT expires_at INTO v_before_expiry FROM public.orders WHERE id = v_order_id;

  v_result := public.confirm_pending_order_requote(
    v_order_id, v_user_id, v_new_quote_id, '11001000', v_address, v_items,
    10010, (SELECT updated_at FROM public.orders WHERE id = v_order_id)
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (6,
    COALESCE(v_result ->> 'status' = 'updated', false),
    'explicitly confirmed requote succeeds');

  INSERT INTO pg_temp.gate3_tap_results VALUES (7, COALESCE(
    (SELECT total FROM public.orders WHERE id = v_order_id) = 10010
    AND (SELECT amount FROM public.payments WHERE id = v_payment_id) = 10010
    AND (SELECT expires_at FROM public.orders WHERE id = v_order_id) IS NOT DISTINCT FROM v_before_expiry
    AND (SELECT status FROM public.shipping_quotes WHERE id = v_new_quote_id) = 'consumed'
    AND (SELECT consumed_order_id FROM public.shipping_quotes WHERE id = v_new_quote_id) = v_order_id
    AND (SELECT count(*) FROM public.shipping_quotes
      WHERE consumed_order_id = v_order_id AND status = 'consumed') = 1, false),
    'requote keeps payment expiration and single quote consumption coherent');

  SELECT status, expires_at INTO v_reservation_status, v_reservation_expiry
  FROM public.inventory_reservations
  WHERE order_id = v_order_id AND product_id = v_product_id;
  INSERT INTO pg_temp.gate3_tap_results VALUES (8, COALESCE(
    v_reservation_status = 'active'
      AND v_reservation_expiry >= v_now + interval '19 minutes'
      AND v_reservation_expiry <= v_now + interval '21 minutes', false),
    'requote renews inventory reservation');

  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;
  INSERT INTO pg_temp.gate3_tap_results VALUES (9, v_stock = 10,
    'requote does not decrement stock');

  v_result := public.confirm_pending_order_requote(
    v_order_id, v_user_id, v_new_quote_id, '11001000', v_address, v_items,
    10010, (SELECT updated_at FROM public.orders WHERE id = v_order_id)
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (10, COALESCE(
    v_result ->> 'status' = 'conflict'
      AND v_result ->> 'reason' = 'quote_unavailable'
      AND (SELECT count(*) FROM public.shipping_quotes
        WHERE consumed_order_id = v_order_id AND status = 'consumed') = 1, false),
    'consumed quote cannot be consumed twice');

  v_retry_claim_token := pg_catalog.gen_random_uuid();
  v_claim_result := public.claim_payment_session(v_order_id, v_user_id, v_retry_claim_token);
  INSERT INTO pg_temp.gate3_tap_results VALUES (11,
    COALESCE(v_claim_result ->> 'status' = 'claimed', false),
    'requote before claim permits a payment session');
  SELECT count(*)::integer INTO v_attempt_count_before
  FROM public.payment_attempts WHERE order_id = v_order_id;

  v_result := public.claim_payment_session(v_order_id, v_user_id, pg_catalog.gen_random_uuid());
  INSERT INTO pg_temp.gate3_tap_results VALUES (12, COALESCE(
    v_result ->> 'status' = 'in_progress'
      AND (SELECT count(*) FROM public.payment_attempts WHERE order_id = v_order_id) = v_attempt_count_before, false),
    'second claim does not create another attempt or session');

  UPDATE public.inventory_reservations
  SET expires_at = v_now - interval '1 minute'
  WHERE order_id = v_order_id AND product_id = v_product_id;
  v_result := public.claim_payment_session(v_order_id, v_user_id, pg_catalog.gen_random_uuid());
  INSERT INTO pg_temp.gate3_tap_results VALUES (13,
    COALESCE(v_result ->> 'status' = 'conflict'
      AND v_result ->> 'reason' = 'reservation_unavailable', false),
    'expired inventory reservation blocks payment claim');
  UPDATE public.inventory_reservations
  SET expires_at = v_now + interval '20 minutes'
  WHERE order_id = v_order_id AND product_id = v_product_id;

  v_complete_result := public.complete_payment_session(
    (v_claim_result ->> 'attempt_id')::uuid, v_retry_claim_token, 'ready',
    'synthetic-current-transaction', 'https://checkout.wompi.co/l/synthetic-session',
    v_now + interval '10 minutes'
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (14,
    COALESCE(v_complete_result ->> 'status' = 'ready', false),
    'current claim completes one payment session');
  v_result := public.complete_payment_session(
    (v_claim_result ->> 'attempt_id')::uuid, v_retry_claim_token, 'ready',
    'synthetic-current-transaction', 'https://checkout.wompi.co/l/synthetic-session',
    v_now + interval '10 minutes'
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (15,
    COALESCE(v_result ->> 'status' = 'conflict'
      AND v_result ->> 'reason' = 'claim_obsolete', false),
    'completed claim cannot create a second session');

  UPDATE public.shipping_quotes SET expires_at = v_now - interval '1 minute'
  WHERE id = v_new_quote_id;
  v_result := public.claim_payment_session(v_order_id, v_user_id, pg_catalog.gen_random_uuid());
  INSERT INTO pg_temp.gate3_tap_results VALUES (16,
    COALESCE(v_result ->> 'status' = 'conflict'
      AND v_result ->> 'reason' = 'quote_expired', false),
    'expired consumed quote blocks payment claim');

  v_event_result := public.process_verified_wompi_event_after_requote(
    v_fingerprint, 'synthetic-late-event-' || v_attempt_id::text,
    'terminal-' || v_attempt_id::text, 'synthetic-old-transaction',
    'transaction.updated', 'approved', 1001, 'COP',
    pg_catalog.clock_timestamp(), 'synthetic-provider-reference'
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (17, v_event_result = 'review_required',
    'late approved payment enters payment review');

  v_event_result := public.process_verified_wompi_event_after_requote(
    v_fingerprint, 'synthetic-late-event-' || v_attempt_id::text,
    'terminal-' || v_attempt_id::text, 'synthetic-old-transaction',
    'transaction.updated', 'approved', 1001, 'COP',
    pg_catalog.clock_timestamp(), 'synthetic-provider-reference'
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (18, v_event_result = 'duplicate',
    'duplicate event is idempotent');

  v_event_result := public.process_verified_wompi_event_after_requote(
    pg_catalog.encode(extensions.digest('synthetic-wrong-amount', 'sha256'), 'hex'),
    'synthetic-wrong-amount-event-' || v_attempt_id::text,
    'terminal-' || v_attempt_id::text, 'synthetic-wrong-transaction',
    'transaction.updated', 'approved', 999, 'COP',
    pg_catalog.clock_timestamp(), 'synthetic-provider-reference-wrong'
  );
  INSERT INTO pg_temp.gate3_tap_results VALUES (19, v_event_result = 'stale',
    'incorrect previous-attempt amount is rejected as stale');

  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_id;
  SELECT amount, status INTO v_payment_amount, v_payment_status
  FROM public.payments WHERE id = v_payment_id;
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_id;

  INSERT INTO pg_temp.gate3_tap_results VALUES (20, COALESCE(
    v_order_status = 'payment_review'
    AND v_payment_status = 'pending'
    AND v_payment_amount = 10010
    AND v_stock = 10
    AND NOT EXISTS (
      SELECT 1 FROM public.inventory_reservations
      WHERE order_id = v_order_id AND status = 'consumed'
    )
    AND (SELECT processing_result FROM public.payment_events
      WHERE event_fingerprint = v_fingerprint) = 'review_required'
    AND (SELECT processing_result FROM public.payment_events
      WHERE event_fingerprint = pg_catalog.encode(
        extensions.digest('synthetic-wrong-amount', 'sha256'), 'hex'
      )) = 'stale', false),
    'late approval preserves pending payment and stock without partial inventory consumption');
END;
$assertions$;

SELECT CASE WHEN passed THEN 'ok ' ELSE 'not ok ' END || test_no || ' - ' || description
FROM pg_temp.gate3_tap_results
ORDER BY test_no;

SELECT CASE WHEN count(*) = 20
  THEN '# final plan check: 1..20 assertions recorded'
  ELSE '# final plan mismatch: expected 20, recorded ' || count(*)::text
END
FROM pg_temp.gate3_tap_results;

ROLLBACK;