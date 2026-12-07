BEGIN;

DO $assertions$
DECLARE
  v_rate public.shipping_rates%ROWTYPE;
  v_wrapper text;
  v_internal_creator text;
  v_order_total_constraint text;
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_product_id uuid := pg_catalog.gen_random_uuid();
  v_quote_id uuid := pg_catalog.gen_random_uuid();
  v_expired_quote_id uuid := pg_catalog.gen_random_uuid();
  v_incompatible_quote_id uuid := pg_catalog.gen_random_uuid();
  v_stale_product_quote_id uuid := pg_catalog.gen_random_uuid();
  v_rate_id uuid;
  v_order_id uuid;
  v_result jsonb;
  v_address jsonb := '{"recipientName":"Quote Test","addressLine1":"Cra 15 #84-25","city":"Bogotá","state":"Cundinamarca","postalCode":"110221","country":"CO","phone":"+57 311 234 5678"}'::jsonb;
  v_items jsonb;
  v_request jsonb;
  v_order_count integer;
  v_reservation_count integer;
BEGIN
  IF (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'products'
      AND column_name IN (
        'shipping_weight_grams', 'shipping_length_cm', 'shipping_width_cm',
        'shipping_height_cm', 'shipping_declared_value_cop', 'shipping_units_per_guide'
      )
  ) <> 6 THEN
    RAISE EXCEPTION 'Product shipping metadata columns are incomplete';
  END IF;

  SELECT * INTO v_rate
  FROM public.shipping_rates
  WHERE carrier = 'coordinadora'
    AND origin_code = '11001000'
    AND destination_code = '11001000'
    AND route_category = 'Local'
    AND min_billable_weight_grams = 1000
    AND max_billable_weight_grams = 2000
    AND valid_from = DATE '2026-10-13'
    AND valid_until = DATE '2026-12-31'
    AND is_active IS TRUE;

  IF NOT FOUND
    OR v_rate.base_rate_cop <> 9000
    OR v_rate.handling_type <> 'percentage'
    OR v_rate.handling_value <> 1
    OR v_rate.handling_basis <> 'declared_value'
    OR v_rate.estimated_delivery_business_days <> 1
    OR v_rate.tax_status <> 'unspecified' THEN
    RAISE EXCEPTION 'The approved Coordinadora staging rate was not seeded exactly';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.shipping_rate_audit
    WHERE rate_id = v_rate.id AND action = 'seeded' AND actor_id IS NULL
      AND after_snapshot ->> 'base_rate_cop' = '9000.00'
  ) THEN
    RAISE EXCEPTION 'Initial rate configuration must have a truthful seed audit record';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_class
    WHERE oid = 'public.shipping_quotes'::regclass AND relrowsecurity
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'shipping_quotes'
      AND policyname = 'shipping_quotes_select_own'
      AND qual LIKE '%auth.uid()%user_id%'
  ) OR has_table_privilege('anon', 'public.shipping_quotes', 'SELECT')
    OR has_table_privilege('authenticated', 'public.shipping_quotes', 'INSERT') THEN
    RAISE EXCEPTION 'Quote rows must be isolated to their owner and writable only by the backend';
  END IF;

  IF has_function_privilege('anon', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR NOT has_function_privilege('service_role', 'public.create_pending_order(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('service_role', 'public.create_pending_order_without_shipping(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('anon', 'public.admin_upsert_coordinadora_shipping_rate(uuid,uuid,jsonb)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.admin_upsert_coordinadora_shipping_rate(uuid,uuid,jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Only backend RPCs may create orders or edit shipping rates';
  END IF;

  SELECT pg_catalog.pg_get_functiondef(
    'public.create_pending_order(uuid,uuid,jsonb)'::regprocedure
  ) INTO v_wrapper;
  SELECT pg_catalog.pg_get_functiondef(
    'public.create_pending_order_without_shipping(uuid,uuid,jsonb)'::regprocedure
  ) INTO v_internal_creator;
  SELECT pg_catalog.pg_get_constraintdef(oid)
  INTO v_order_total_constraint
  FROM pg_catalog.pg_constraint
  WHERE conrelid = 'public.orders'::regclass
    AND conname = 'orders_total_matches_components_check';

  IF v_wrapper NOT LIKE '%shippingQuoteId%'
    OR v_wrapper NOT LIKE '%v_quote.user_id <> p_user_id%'
    OR v_wrapper NOT LIKE '%v_quote.expires_at <= pg_catalog.clock_timestamp()%'
    OR v_wrapper NOT LIKE '%v_quote.currency <> ''COP''%'
    OR v_wrapper NOT LIKE '%v_quote.amount_cop%'
    OR v_wrapper NOT LIKE '%SET amount = v_total%'
    OR v_internal_creator NOT LIKE '%FOR UPDATE%'
    OR v_order_total_constraint NOT LIKE '%shipping_amount%' THEN
    RAISE EXCEPTION 'Order creation must validate shipping, preserve product row locks, and enforce the final total';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.orders
    WHERE status = 'cancelled'
      AND total <> subtotal - discount_amount + shipping_amount
  ) THEN
    RAISE EXCEPTION 'Existing cancelled order totals must remain unchanged and valid';
  END IF;

  SELECT id INTO v_rate_id
  FROM public.shipping_rates
  WHERE carrier = 'coordinadora'
    AND origin_code = '11001000'
    AND destination_code = '11001000'
    AND min_billable_weight_grams = 1000
    AND max_billable_weight_grams = 2000
    AND is_active IS TRUE;
  IF v_rate_id IS NULL THEN
    RAISE EXCEPTION 'The approved test tariff is required for order-flow tests';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'shipping-quote-' || v_user_id::text || '@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );
  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (v_category_id, 'Shipping quote test', 'shipping-quote-' || v_category_id::text, true);
  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active,
    shipping_weight_grams, shipping_length_cm, shipping_width_cm, shipping_height_cm,
    shipping_declared_value_cop, shipping_units_per_guide
  ) VALUES (
    v_product_id, v_category_id, 'shipping-quote-' || v_product_id::text,
    'Shipping quote fixture', 'Test', 1000, 'SHIPPING-QUOTE-' || v_product_id::text, 5, true,
    1000, 20, 20, 10, 1000, 1
  );
  v_items := pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
    'productId', v_product_id, 'quantity', 1
  ));
  v_request := pg_catalog.jsonb_build_object(
    'shippingQuoteId', v_quote_id,
    'address', v_address,
    'items', v_items
  );

  INSERT INTO public.shipping_quotes (
    id, user_id, carrier, currency, amount_cop, covered,
    estimated_delivery_business_days, billable_weight_grams, package_count,
    origin_code, destination_code, address_snapshot, items_snapshot,
    products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot, expires_at, status
  ) VALUES (
    v_quote_id, v_user_id, 'coordinadora', 'COP', 9010, true,
    1, 1600, 1, '11001000', '11001000', v_address, v_items,
    pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'productId', v_product_id,
      'sku', 'SHIPPING-QUOTE-' || v_product_id::text,
      'quantity', 1,
      'realWeightGrams', 1000,
      'lengthCm', 20,
      'widthCm', 20,
      'heightCm', 10,
      'declaredValueCop', 1000,
      'unitsPerGuide', 1
    )),
    1000, v_rate_id, pg_catalog.to_jsonb(v_rate),
    pg_catalog.jsonb_build_object('amountCop', 9010, 'currency', 'COP'),
    pg_catalog.clock_timestamp() + interval '30 minutes', 'issued'
  );

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v_result := public.create_pending_order(
    v_user_id,
    pg_catalog.gen_random_uuid(),
    v_request
  );
  v_order_id := (v_result #>> '{order,id}')::uuid;
  IF v_order_id IS NULL
    OR (v_result #>> '{order,subtotal}')::numeric <> 1000
    OR (v_result #>> '{order,shippingAmount}')::numeric <> 9010
    OR (v_result #>> '{order,total}')::numeric <> 10010
    OR v_result #>> '{order,shippingQuoteId}' <> v_quote_id::text THEN
    RAISE EXCEPTION 'Server-side order total must equal subtotal plus the persisted quote';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.orders
    WHERE id = v_order_id AND shipping_amount = 9010 AND total = 10010
      AND shipping_quote_id = v_quote_id AND shipping_provider = 'coordinadora'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.payments
    WHERE order_id = v_order_id AND amount = 10010 AND currency = 'COP'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.shipping_quotes
    WHERE id = v_quote_id AND status = 'consumed' AND consumed_order_id = v_order_id
  ) THEN
    RAISE EXCEPTION 'Order, payment and quote persistence must share the final COP total';
  END IF;

  INSERT INTO public.shipping_quotes (
    id, user_id, carrier, currency, amount_cop, covered,
    estimated_delivery_business_days, billable_weight_grams, package_count,
    origin_code, destination_code, address_snapshot, items_snapshot,
    products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot, expires_at, status
  ) VALUES
    (
      v_expired_quote_id, v_user_id, 'coordinadora', 'COP', 9010, true,
      1, 1600, 1, '11001000', '11001000', v_address, v_items,
      '[]'::jsonb, 1000, v_rate_id, pg_catalog.to_jsonb(v_rate),
      '{"amountCop":9010}'::jsonb, pg_catalog.clock_timestamp() - interval '1 minute', 'issued'
    ),
    (
      v_incompatible_quote_id, v_user_id, 'coordinadora', 'COP', 9010, true,
      1, 1600, 1, '11001000', '11001000',
      pg_catalog.jsonb_set(v_address, '{city}', '"Cali"'::jsonb), v_items,
      '[]'::jsonb, 1000, v_rate_id, pg_catalog.to_jsonb(v_rate),
      '{"amountCop":9010}'::jsonb, pg_catalog.clock_timestamp() + interval '30 minutes', 'issued'
    ),
    (
      v_stale_product_quote_id, v_user_id, 'coordinadora', 'COP', 9010, true,
      1, 1600, 1, '11001000', '11001000', v_address, v_items,
      pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'productId', v_product_id,
        'sku', 'SHIPPING-QUOTE-' || v_product_id::text,
        'quantity', 1,
        'realWeightGrams', 1000,
        'lengthCm', 20,
        'widthCm', 20,
        'heightCm', 10,
        'declaredValueCop', 1000,
        'unitsPerGuide', 1
      )),
      1000, v_rate_id, pg_catalog.to_jsonb(v_rate),
      '{"amountCop":9010}'::jsonb, pg_catalog.clock_timestamp() + interval '30 minutes', 'issued'
    );

  UPDATE public.products SET shipping_length_cm = 30 WHERE id = v_product_id;

  SELECT count(*) INTO v_order_count FROM public.orders WHERE user_id = v_user_id;
  SELECT count(*) INTO v_reservation_count FROM public.inventory_reservations WHERE product_id = v_product_id;
  BEGIN
    PERFORM public.create_pending_order(
      v_user_id,
      pg_catalog.gen_random_uuid(),
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_expired_quote_id::text))
    );
    RAISE EXCEPTION 'Expired shipping quote unexpectedly created an order';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    NULL;
  END;
  BEGIN
    PERFORM public.create_pending_order(
      v_user_id,
      pg_catalog.gen_random_uuid(),
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_stale_product_quote_id::text))
    );
    RAISE EXCEPTION 'Product shipping data changed after quote but unexpectedly created an order';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    NULL;
  END;
  BEGIN
    PERFORM public.create_pending_order(
      v_user_id,
      pg_catalog.gen_random_uuid(),
      pg_catalog.jsonb_set(v_request, '{shippingQuoteId}', pg_catalog.to_jsonb(v_incompatible_quote_id::text))
    );
    RAISE EXCEPTION 'Address-incompatible shipping quote unexpectedly created an order';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    NULL;
  END;
  IF (SELECT count(*) FROM public.orders WHERE user_id = v_user_id) <> v_order_count
    OR (SELECT count(*) FROM public.inventory_reservations WHERE product_id = v_product_id) <> v_reservation_count THEN
    RAISE EXCEPTION 'Invalid quotes must fail before creating another order or inventory reservation';
  END IF;
END;
$assertions$;

ROLLBACK;