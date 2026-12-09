BEGIN;

CREATE TEMP TABLE create_pending_order_test_scope (id boolean PRIMARY KEY DEFAULT true CHECK (id));

CREATE FUNCTION pg_temp.create_pending_order_test_quote(
  p_quote_id uuid,
  p_user_id uuid,
  p_product_id uuid,
  p_rate_id uuid,
  p_address jsonb,
  p_items jsonb,
  p_expires_at timestamptz,
  p_status text DEFAULT 'issued',
  p_consumed_order_id uuid DEFAULT NULL,
  p_subtotal numeric DEFAULT 10000,
  p_shipping numeric DEFAULT 1000
)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_product public.products%ROWTYPE;
  v_rate public.shipping_rates%ROWTYPE;
  v_products_snapshot jsonb;
  v_rate_snapshot jsonb;
BEGIN
  SELECT * INTO v_product
  FROM public.products
  WHERE id = p_product_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Test product is missing'; END IF;

  SELECT * INTO v_rate
  FROM public.shipping_rates
  WHERE id = p_rate_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Test rate is missing'; END IF;

  v_products_snapshot := pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
    'productId', v_product.id::text,
    'sku', v_product.sku,
    'quantity', (p_items -> 0 ->> 'quantity')::integer,
    'realWeightGrams', v_product.shipping_weight_grams,
    'lengthCm', v_product.shipping_length_cm,
    'widthCm', v_product.shipping_width_cm,
    'heightCm', v_product.shipping_height_cm,
    'declaredValueCop', v_product.shipping_declared_value_cop,
    'unitsPerGuide', v_product.shipping_units_per_guide
  ));

  v_rate_snapshot := pg_catalog.jsonb_build_object(
    'originCode', v_rate.origin_code,
    'originCity', v_rate.origin_city,
    'originDepartment', v_rate.origin_department,
    'destinationCode', v_rate.destination_code,
    'destinationCity', v_rate.destination_city,
    'destinationDepartment', v_rate.destination_department,
    'routeCategory', v_rate.route_category,
    'minBillableWeightGrams', v_rate.min_billable_weight_grams,
    'maxBillableWeightGrams', v_rate.max_billable_weight_grams,
    'baseRateCop', v_rate.base_rate_cop,
    'handlingType', v_rate.handling_type,
    'handlingValue', v_rate.handling_value,
    'handlingBasis', v_rate.handling_basis,
    'handlingRounding', v_rate.handling_rounding,
    'estimatedDeliveryBusinessDays', v_rate.estimated_delivery_business_days,
    'validFrom', v_rate.valid_from,
    'validUntil', v_rate.valid_until
  );

  INSERT INTO public.shipping_quotes (
    id, user_id, carrier, currency, amount_cop, covered,
    estimated_delivery_business_days, billable_weight_grams, package_count,
    origin_code, destination_code, address_snapshot, items_snapshot,
    products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot,
    expires_at, status, consumed_order_id, consumed_at
  ) VALUES (
    p_quote_id, p_user_id, 'coordinadora', 'COP', p_shipping, true,
    2, 1000, 1, v_rate.origin_code, v_rate.destination_code,
    p_address, p_items, v_products_snapshot, p_subtotal, p_rate_id,
    v_rate_snapshot, pg_catalog.jsonb_build_object('fixture', true),
    p_expires_at, p_status, p_consumed_order_id,
    CASE WHEN p_status = 'consumed' THEN pg_catalog.clock_timestamp() ELSE NULL END
  );
END;
$function$;

CREATE FUNCTION pg_temp.fail_selected_payment_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF pg_catalog.current_setting('wompi.test.fail_payment_insert', true) = 'on' THEN
    RAISE EXCEPTION 'synthetic payment insert failure';
  END IF;
  RETURN NEW;
END;
$function$;

DO $tests$
DECLARE
  v_user uuid := pg_catalog.gen_random_uuid();
  v_other_user uuid := pg_catalog.gen_random_uuid();
  v_category uuid := pg_catalog.gen_random_uuid();
  v_product uuid := pg_catalog.gen_random_uuid();
  v_rate uuid := pg_catalog.gen_random_uuid();
  v_valid_quote uuid := pg_catalog.gen_random_uuid();
  v_foreign_quote uuid := pg_catalog.gen_random_uuid();
  v_expired_quote uuid := pg_catalog.gen_random_uuid();
  v_incompatible_quote uuid := pg_catalog.gen_random_uuid();
  v_price_quote uuid := pg_catalog.gen_random_uuid();
  v_package_quote uuid := pg_catalog.gen_random_uuid();
  v_total_quote uuid := pg_catalog.gen_random_uuid();
  v_inactive_quote uuid := pg_catalog.gen_random_uuid();
  v_stock_quote uuid := pg_catalog.gen_random_uuid();
  v_rollback_quote uuid := pg_catalog.gen_random_uuid();
  v_key uuid := pg_catalog.gen_random_uuid();
  v_other_key uuid := pg_catalog.gen_random_uuid();
  v_expired_key uuid := pg_catalog.gen_random_uuid();
  v_incompatible_key uuid := pg_catalog.gen_random_uuid();
  v_price_key uuid := pg_catalog.gen_random_uuid();
  v_package_key uuid := pg_catalog.gen_random_uuid();
  v_total_key uuid := pg_catalog.gen_random_uuid();
  v_inactive_key uuid := pg_catalog.gen_random_uuid();
  v_stock_key uuid := pg_catalog.gen_random_uuid();
  v_rollback_key uuid := pg_catalog.gen_random_uuid();
  v_claim_token uuid := pg_catalog.gen_random_uuid();
  v_address jsonb := '{
    "recipientName":"Synthetic Buyer",
    "addressLine1":"Calle Ficticia 123",
    "addressLine2":"Apto 2",
    "city":"Bogota",
    "state":"Cundinamarca",
    "postalCode":"110111",
    "country":"CO",
    "phone":"3000000000"
  }'::jsonb;
  v_items jsonb;
  v_request jsonb;
  v_result jsonb;
  v_order_id uuid;
  v_rejected boolean;
  v_before_orders bigint;
  v_before_items bigint;
  v_before_payments bigint;
  v_before_reservations bigint;
  v_claim jsonb;
  v_status text;
BEGIN
  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  IF NOT has_function_privilege('service_role', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('anon', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc AS function_row
      WHERE function_row.oid = 'public.create_pending_order(uuid,uuid,jsonb)'::regprocedure
        AND function_row.prosecdef
        AND 'search_path=""' = ANY(function_row.proconfig)
    ) THEN
    RAISE EXCEPTION 'create_pending_order security or execute privileges are incorrect';
  END IF;
  RAISE NOTICE 'PASS SECURITY DEFINER, empty search_path, service_role-only execute';

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(NULL, NULL, NULL);
  EXCEPTION WHEN SQLSTATE '42501' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Authenticated JWT was allowed to create an order'; END IF;
  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
  RAISE NOTICE 'PASS authenticated JWT rejected by backend-role guard';

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) VALUES
    (v_user, 'authenticated', 'authenticated',
      'pending-order-' || v_user::text || '@example.invalid', '',
      pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
      pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()),
    (v_other_user, 'authenticated', 'authenticated',
      'pending-order-' || v_other_user::text || '@example.invalid', '',
      pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
      pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp());

  INSERT INTO public.profiles (id, role, is_active)
  VALUES (v_user, 'CUSTOMER', true), (v_other_user, 'CUSTOMER', true);

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (v_category, 'Synthetic category', 'test-' || v_category::text, true);

  INSERT INTO public.products (
    id, category_id, name, slug, sku, brand, price, stock, is_active,
    shipping_weight_grams, shipping_length_cm, shipping_width_cm,
    shipping_height_cm, shipping_declared_value_cop, shipping_units_per_guide
  ) VALUES (
    v_product, v_category, 'Synthetic product', 'test-' || v_product::text,
    'TEST-' || pg_catalog.substr(pg_catalog.replace(v_product::text, '-', ''), 1, 12),
    'Test', 10000, 3, true, 1000, 10, 10, 10, 10000, 1
  );

  INSERT INTO public.shipping_rates (
    id, carrier, origin_code, origin_city, origin_department,
    destination_code, destination_city, destination_department, route_category,
    min_billable_weight_grams, max_billable_weight_grams, base_rate_cop,
    handling_type, handling_value, handling_basis, handling_rounding,
    estimated_delivery_business_days, valid_from, valid_until, is_active
  ) VALUES (
    v_rate, 'coordinadora', '11001000', 'Bogota', 'Cundinamarca',
    '11001001', 'Bogota', 'Cundinamarca', 'Local',
    1, 100000, 1000, 'fixed', 0, 'per_guide', 'exact',
    2, CURRENT_DATE - 1, CURRENT_DATE + 30, true
  );

  v_items := pg_catalog.jsonb_build_array(
    pg_catalog.jsonb_build_object('productId', v_product::text, 'quantity', 1)
  );
  v_request := pg_catalog.jsonb_build_object(
    'shippingQuoteId', v_valid_quote,
    'address', v_address,
    'items', v_items,
    'note', 'synthetic test'
  );

  PERFORM pg_temp.create_pending_order_test_quote(
    v_valid_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_foreign_quote, v_other_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_expired_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() - interval '1 second', 'expired'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_incompatible_quote, v_user, v_product, v_rate,
    pg_catalog.jsonb_set(v_address, '{city}', '"Medellin"'::jsonb), v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_price_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_package_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_total_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes', 'issued', NULL,
    9999999999.99, 1000
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_inactive_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_stock_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );
  PERFORM pg_temp.create_pending_order_test_quote(
    v_rollback_quote, v_user, v_product, v_rate, v_address, v_items,
    pg_catalog.clock_timestamp() + interval '30 minutes'
  );

  v_result := public.create_pending_order(v_user, v_key, v_request);
  IF v_result #>> '{order,status}' <> 'pending_payment'
    OR v_result #>> '{order,paymentStatus}' <> 'pending'
    OR v_result #>> '{order,shipmentStatus}' <> 'pending'
    OR v_result #>> '{order,currency}' <> 'COP'
    OR (v_result #>> '{order,subtotal}')::numeric <> 10000
    OR (v_result #>> '{order,shippingAmount}')::numeric <> 1000
    OR (v_result #>> '{order,total}')::numeric <> 11000
    OR v_result #>> '{order,shippingProvider}' <> 'coordinadora'
    OR v_result #>> '{order,shippingMethod}' <> 'Coordinadora'
    OR v_result #>> '{order,shippingQuoteId}' <> v_valid_quote::text
    OR pg_catalog.jsonb_array_length(v_result #> '{order,items}') <> 1 THEN
    RAISE EXCEPTION 'Valid-create response does not match the endpoint contract';
  END IF;
  v_order_id := (v_result #>> '{order,id}')::uuid;
  RAISE NOTICE 'PASS valid create returns complete endpoint response';

  IF (SELECT status FROM public.shipping_quotes WHERE id = v_valid_quote) <> 'consumed'
    OR (SELECT status FROM public.inventory_reservations WHERE order_id = v_order_id) <> 'active'
    OR (SELECT expires_at > pg_catalog.clock_timestamp() FROM public.inventory_reservations WHERE order_id = v_order_id) IS NOT TRUE
    OR (SELECT stock FROM public.products WHERE id = v_product) <> 3 THEN
    RAISE EXCEPTION 'Valid create must consume quote, reserve stock, and not decrement stock';
  END IF;
  RAISE NOTICE 'PASS quote consumed, reservation active, physical stock unchanged';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user,
      pg_catalog.gen_random_uuid(),
      pg_catalog.jsonb_set(
        v_request,
        '{items,0,quantity}',
        '999999999999999999999999999999999999'::jsonb
      )
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Oversized quantity did not return controlled validation'; END IF;
  RAISE NOTICE 'PASS oversized quantity rejected before integer cast';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user,
      pg_catalog.gen_random_uuid(),
      pg_catalog.jsonb_set(
        v_request,
        '{address,addressLine2}',
        pg_catalog.to_jsonb(pg_catalog.repeat('x', 121)),
        true
      )
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Oversized addressLine2 was accepted'; END IF;
  RAISE NOTICE 'PASS provided addressLine2 over 120 characters rejected';

  v_result := public.create_pending_order(v_user, v_key, v_request);
  IF (v_result #>> '{order,id}')::uuid IS DISTINCT FROM v_order_id
    OR (SELECT count(*) FROM public.orders WHERE idempotency_key = v_key) <> 1
    OR (SELECT count(*) FROM public.payments WHERE order_id = v_order_id) <> 1
    OR (SELECT count(*) FROM public.inventory_reservations WHERE order_id = v_order_id) <> 1 THEN
    RAISE EXCEPTION 'Idempotent retry duplicated or changed the order';
  END IF;
  RAISE NOTICE 'PASS idempotent retry returns same order without duplicate payment/reservation';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(v_other_user, v_key, v_request);
  EXCEPTION WHEN SQLSTATE '23505' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Same idempotency key with another user was accepted'; END IF;
  RAISE NOTICE 'PASS same idempotency key with another user is rejected';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_key, v_request || pg_catalog.jsonb_build_object('note', 'different payload')
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Same idempotency key with another payload was accepted'; END IF;
  RAISE NOTICE 'PASS same idempotency key with another payload is rejected';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_other_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_foreign_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Another user shipping quote was accepted'; END IF;
  RAISE NOTICE 'PASS foreign quote rejected';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_expired_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_expired_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Expired quote was accepted'; END IF;
  RAISE NOTICE 'PASS expired quote rejected';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, pg_catalog.gen_random_uuid(),
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_valid_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Consumed quote was accepted'; END IF;
  RAISE NOTICE 'PASS consumed quote rejected';

  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_incompatible_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_incompatible_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Incompatible address snapshot was accepted'; END IF;
  RAISE NOTICE 'PASS incompatible quote/address snapshot rejected';

  UPDATE public.products SET price = 12000 WHERE id = v_product;
  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_price_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_price_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  UPDATE public.products SET price = 10000 WHERE id = v_product;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Price changed after quote was accepted'; END IF;
  RAISE NOTICE 'PASS price change after quote rejected';

  UPDATE public.products SET price = 9999999999.99 WHERE id = v_product;
  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_total_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_total_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  UPDATE public.products SET price = 10000 WHERE id = v_product;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Out-of-range numeric(12,2) total was accepted'; END IF;
  RAISE NOTICE 'PASS total beyond numeric(12,2) precision rejected before insert';

  UPDATE public.products SET shipping_length_cm = 20 WHERE id = v_product;
  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_package_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_package_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  UPDATE public.products SET shipping_length_cm = 10 WHERE id = v_product;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Package change after quote was accepted'; END IF;
  RAISE NOTICE 'PASS package change after quote rejected';

  UPDATE public.products SET is_active = false WHERE id = v_product;
  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_inactive_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_inactive_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN v_rejected := true;
  END;
  UPDATE public.products SET is_active = true WHERE id = v_product;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Inactive product was accepted'; END IF;
  RAISE NOTICE 'PASS inactive product rejected';

  UPDATE public.products SET stock = 1 WHERE id = v_product;
  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_stock_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_stock_quote::text))
    );
  EXCEPTION WHEN SQLSTATE '23514' THEN v_rejected := true;
  END;
  UPDATE public.products SET stock = 3 WHERE id = v_product;
  IF NOT v_rejected THEN RAISE EXCEPTION 'Insufficient stock was accepted'; END IF;
  RAISE NOTICE 'PASS insufficient available stock rejected';

  EXECUTE 'CREATE TRIGGER wompi_test_fail_payment_insert
    BEFORE INSERT ON public.payments
    FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_selected_payment_insert()';
  PERFORM pg_catalog.set_config('wompi.test.fail_payment_insert', 'on', true);
  v_rejected := false;
  BEGIN
    PERFORM public.create_pending_order(
      v_user, v_rollback_key,
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_rollback_quote::text))
    );
  EXCEPTION WHEN OTHERS THEN v_rejected := true;
  END;
  PERFORM pg_catalog.set_config('wompi.test.fail_payment_insert', 'off', true);
  EXECUTE 'DROP TRIGGER wompi_test_fail_payment_insert ON public.payments';
  IF NOT v_rejected
    OR EXISTS (SELECT 1 FROM public.orders WHERE idempotency_key = v_rollback_key)
    OR EXISTS (
      SELECT 1 FROM public.order_items AS item
      JOIN public.orders AS order_row ON order_row.id = item.order_id
      WHERE order_row.idempotency_key = v_rollback_key
    )
    OR EXISTS (
      SELECT 1 FROM public.inventory_reservations AS reservation
      JOIN public.orders AS order_row ON order_row.id = reservation.order_id
      WHERE order_row.idempotency_key = v_rollback_key
    ) THEN
    RAISE EXCEPTION 'Failure after order writes did not roll back all rows';
  END IF;
  RAISE NOTICE 'PASS injected payment insert failure rolls back order/items/reservations';

  v_claim := public.claim_payment_session(v_order_id, v_user, v_claim_token);
  IF v_claim ->> 'status' <> 'claimed' THEN
    RAISE EXCEPTION 'Created order is incompatible with claim_payment_session: %', v_claim;
  END IF;
  RAISE NOTICE 'PASS created pending order can be claimed by claim_payment_session';

  SELECT status INTO v_status FROM public.orders WHERE id = v_order_id;
  IF v_status <> 'pending_payment'
    OR NOT EXISTS (
      SELECT 1 FROM public.inventory_reservations
      WHERE order_id = v_order_id AND status = 'active'
    ) THEN
    RAISE EXCEPTION 'Created order does not satisfy pending cancellation preconditions';
  END IF;
  IF pg_catalog.to_regprocedure('public.cancel_pending_order(uuid)') IS NULL THEN
    RAISE NOTICE 'LIMITATION cancel_pending_order RPC is absent in the Production catalog; endpoint cancellation cannot be exercised';
  ELSE
    RAISE NOTICE 'NOTE cancel_pending_order exists; execution not included in this creation test';
  END IF;
  RAISE NOTICE 'PASS created order retains pending_payment and active reservation cancellation preconditions';

  IF EXISTS (
    SELECT 1 FROM public.orders
    WHERE idempotency_key IN (
      v_other_key, v_expired_key, v_incompatible_key, v_price_key,
      v_total_key, v_package_key, v_inactive_key, v_stock_key, v_rollback_key
    )
  ) THEN
    RAISE EXCEPTION 'Rejected scenarios left partial orders';
  END IF;
  RAISE NOTICE 'PASS rejected scenarios leave no partial order rows';
END;
$tests$;

ROLLBACK;
