BEGIN;

ALTER TABLE public.shipping_quotes
  ALTER COLUMN rate_id DROP NOT NULL;

GRANT INSERT ON TABLE public.shipping_quotes TO service_role;

DO $$
BEGIN
  IF to_regprocedure('public.create_pending_order(uuid,uuid,jsonb)') IS NOT NULL
     AND to_regprocedure('public.create_pending_order_coordinadora(uuid,uuid,jsonb)') IS NULL THEN
    ALTER FUNCTION public.create_pending_order(uuid, uuid, jsonb)
      RENAME TO create_pending_order_coordinadora;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.create_pending_order_tariff(
  p_user_id uuid,
  p_idempotency_key uuid,
  p_request jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_address jsonb;
  v_items jsonb;
  v_item jsonb;
  v_product public.products%ROWTYPE;
  v_product_snapshot jsonb;
  v_quote public.shipping_quotes%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_email text;
  v_profile_active boolean;
  v_request_hash text;
  v_order_id uuid;
  v_order_number text;
  v_subtotal numeric(12,2) := 0;
  v_base_rate numeric(12,2);
  v_insurance numeric(12,2);
  v_shipping numeric(12,2);
  v_total numeric(12,2);
  v_product_weight_grams numeric(12,2) := 0;
  v_packaging_weight_grams numeric(12,2) := 0;
  v_billable_weight_grams numeric(12,2);
  v_quantity integer;
  v_package_count integer := 0;
  v_locked_product_count integer;
  v_other_reserved bigint;
  v_reservation_expires_at timestamptz;
  v_order_expires_at timestamptz;
  v_item_count integer;
  v_items_json jsonb;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may create pending orders'
      USING ERRCODE = '42501';
  END IF;

  IF p_user_id IS NULL OR p_idempotency_key IS NULL
    OR pg_catalog.substring(p_idempotency_key::text, 15, 1) <> '4'
    OR pg_catalog.substring(p_idempotency_key::text, 20, 1) NOT IN ('8', '9', 'a', 'b')
    OR p_request IS NULL OR pg_catalog.jsonb_typeof(p_request) IS DISTINCT FROM 'object'
    OR pg_catalog.octet_length(p_request::text) > 16384
    OR NOT (p_request ?& ARRAY['shippingQuoteId', 'address', 'items'])
    OR (p_request - 'shippingQuoteId' - 'address' - 'items' - 'note') <> '{}'::jsonb THEN
    RAISE EXCEPTION 'Invalid order request object'
      USING ERRCODE = '22023';
  END IF;

  v_address := p_request -> 'address';
  v_items := p_request -> 'items';
  IF pg_catalog.jsonb_typeof(v_address) IS DISTINCT FROM 'object'
    OR NOT (v_address ?& ARRAY['recipientName', 'addressLine1', 'city', 'state', 'postalCode', 'country', 'phone'])
    OR (v_address - 'recipientName' - 'addressLine1' - 'addressLine2' - 'city' - 'state' - 'postalCode' - 'country' - 'phone') <> '{}'::jsonb
    OR v_address ->> 'country' IS DISTINCT FROM 'CO'
    OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'recipientName')) NOT BETWEEN 2 AND 120
    OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'addressLine1')) NOT BETWEEN 5 AND 180
    OR (v_address ? 'addressLine2' AND pg_catalog.length(pg_catalog.btrim(v_address ->> 'addressLine2')) > 120)
    OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'city')) NOT BETWEEN 2 AND 100
    OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'state')) NOT BETWEEN 2 AND 100
    OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'postalCode')) NOT BETWEEN 3 AND 20
    OR (v_address ->> 'phone') !~ '^\+?[0-9 ()-]{7,20}$'
    OR pg_catalog.jsonb_typeof(v_items) IS DISTINCT FROM 'array'
    OR pg_catalog.jsonb_array_length(v_items) NOT BETWEEN 1 AND 20 THEN
    RAISE EXCEPTION 'Invalid inline shipping address or order items'
      USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
    WHERE pg_catalog.jsonb_typeof(requested.value) IS DISTINCT FROM 'object'
      OR NOT (requested.value ?& ARRAY['productId', 'quantity'])
      OR (requested.value - 'productId' - 'quantity') <> '{}'::jsonb
      OR (requested.value ->> 'productId') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
      OR (requested.value ->> 'quantity') !~ '^[1-9][0-9]?$'
      OR (requested.value ->> 'quantity')::integer NOT BETWEEN 1 AND 20
  ) OR (
    SELECT pg_catalog.count(DISTINCT requested.value ->> 'productId')
    FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
  ) <> pg_catalog.jsonb_array_length(v_items) THEN
    RAISE EXCEPTION 'Invalid or duplicate order products'
      USING ERRCODE = '22023';
  END IF;

  IF (p_request ->> 'shippingQuoteId') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN
    RAISE EXCEPTION 'A valid shipping quote is required'
      USING ERRCODE = '22023';
  END IF;
  IF p_request ? 'note' AND pg_catalog.length(p_request ->> 'note') > 500 THEN
    RAISE EXCEPTION 'Invalid order note' USING ERRCODE = '22023';
  END IF;

  v_request_hash := pg_catalog.encode(extensions.digest(p_request::text, 'sha256'), 'hex');
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_idempotency_key::text, 120121));

  SELECT order_row.* INTO v_order
  FROM public.orders AS order_row
  WHERE order_row.idempotency_key = p_idempotency_key
  FOR UPDATE;
  IF FOUND THEN
    RETURN public.create_pending_order_coordinadora(p_user_id, p_idempotency_key, p_request);
  END IF;

  SELECT profile.is_active, auth_user.email INTO v_profile_active, v_email
  FROM public.profiles AS profile
  JOIN auth.users AS auth_user ON auth_user.id = profile.id
  WHERE profile.id = p_user_id
  FOR SHARE OF profile;
  IF NOT FOUND OR v_profile_active IS NOT TRUE OR v_email IS NULL
    OR pg_catalog.length(pg_catalog.btrim(v_email)) = 0 THEN
    RAISE EXCEPTION 'An active account with an email is required' USING ERRCODE = '42501';
  END IF;

  SELECT quote.* INTO v_quote
  FROM public.shipping_quotes AS quote
  WHERE quote.id = (p_request ->> 'shippingQuoteId')::uuid
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shipping quote is unavailable' USING ERRCODE = '22023'; END IF;

  IF v_quote.rate_id IS NOT NULL
    OR v_quote.user_id IS DISTINCT FROM p_user_id
    OR v_quote.carrier <> 'coordinadora'
    OR v_quote.currency <> 'COP'
    OR v_quote.covered IS NOT TRUE
    OR v_quote.status <> 'issued'
    OR v_quote.consumed_order_id IS NOT NULL
    OR v_quote.expires_at <= v_now
    OR v_quote.address_snapshot IS DISTINCT FROM v_address
    OR v_quote.items_snapshot IS DISTINCT FROM v_items
    OR v_quote.quote_snapshot ->> 'pricingModel' IS DISTINCT FROM 'urban_sport_store_tariffs_v1'
    OR v_quote.rate_snapshot ->> 'pricingModel' IS DISTINCT FROM 'urban_sport_store_tariffs_v1'
    OR pg_catalog.jsonb_array_length(v_quote.products_snapshot) <> pg_catalog.jsonb_array_length(v_items)
    OR v_quote.quote_snapshot -> 'products' IS DISTINCT FROM v_quote.products_snapshot THEN
    RAISE EXCEPTION 'Shipping quote is expired, incompatible, or unavailable' USING ERRCODE = '22023';
  END IF;

  PERFORM product.id
  FROM public.products AS product
  JOIN pg_catalog.jsonb_array_elements(v_items) AS requested(value)
    ON product.id = (requested.value ->> 'productId')::uuid
  WHERE product.is_active IS TRUE
  ORDER BY product.id
  FOR UPDATE OF product;
  GET DIAGNOSTICS v_locked_product_count = ROW_COUNT;
  IF v_locked_product_count <> pg_catalog.jsonb_array_length(v_items) THEN
    RAISE EXCEPTION 'A requested product is unavailable' USING ERRCODE = '22023';
  END IF;

  FOR v_item IN
    SELECT requested.value FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
    ORDER BY requested.value ->> 'productId'
  LOOP
    v_quantity := (v_item ->> 'quantity')::integer;
    SELECT product.* INTO v_product
    FROM public.products AS product
    WHERE product.id = (v_item ->> 'productId')::uuid AND product.is_active IS TRUE;

    SELECT snapshot.value INTO v_product_snapshot
    FROM pg_catalog.jsonb_array_elements(v_quote.products_snapshot) AS snapshot(value)
    WHERE snapshot.value ->> 'productId' = v_product.id::text;
    IF NOT FOUND
      OR v_product.sku IS DISTINCT FROM (v_product_snapshot ->> 'sku')
      OR v_product.category_id::text IS DISTINCT FROM v_product_snapshot ->> 'categoryId'
      OR v_product.price IS DISTINCT FROM (v_product_snapshot ->> 'unitPriceCop')::numeric
      OR v_quantity IS DISTINCT FROM (v_product_snapshot ->> 'quantity')::integer
      OR (v_product_snapshot ->> 'unitWeightGrams')::integer <= 0 THEN
      RAISE EXCEPTION 'Product or package changed after quote creation' USING ERRCODE = '22023';
    END IF;

    v_subtotal := v_subtotal + v_product.price * v_quantity;
    v_product_weight_grams := v_product_weight_grams
      + (v_product_snapshot ->> 'unitWeightGrams')::numeric * v_quantity;
    v_package_count := v_package_count + v_quantity;

    SELECT COALESCE(pg_catalog.sum(reservation.quantity), 0)
    INTO v_other_reserved
    FROM public.inventory_reservations AS reservation
    WHERE reservation.product_id = v_product.id
      AND reservation.status = 'active'
      AND reservation.expires_at > v_now;
    IF v_product.stock - v_other_reserved < v_quantity THEN
      RAISE EXCEPTION 'Insufficient available inventory' USING ERRCODE = '23514';
    END IF;
  END LOOP;

  v_packaging_weight_grams := COALESCE((v_quote.quote_snapshot ->> 'packagingWeightGrams')::numeric, 0);
  v_billable_weight_grams := greatest(1000, ceil((v_product_weight_grams + v_packaging_weight_grams) / 1000) * 1000);
  v_base_rate := (v_quote.quote_snapshot ->> 'baseRateCop')::numeric;
  v_insurance := (v_quote.quote_snapshot ->> 'insuranceCop')::numeric;
  v_shipping := round(v_base_rate + v_insurance);

  IF pg_catalog.abs(v_subtotal - v_quote.subtotal_cop) > 0.000001
    OR pg_catalog.abs(v_subtotal - (v_quote.quote_snapshot ->> 'subtotalCop')::numeric) > 0.000001
    OR pg_catalog.abs(v_shipping - v_quote.amount_cop) > 0.000001
    OR pg_catalog.abs(v_shipping - (v_quote.quote_snapshot ->> 'amountCop')::numeric) > 0.000001
    OR pg_catalog.abs(v_product_weight_grams - (v_quote.quote_snapshot ->> 'totalProductWeightGrams')::numeric) > 0.000001
    OR v_package_count IS DISTINCT FROM v_quote.package_count
    OR v_package_count IS DISTINCT FROM (v_quote.quote_snapshot ->> 'packageCount')::integer
    OR pg_catalog.abs(v_billable_weight_grams - v_quote.billable_weight_grams) > 0.000001
    OR v_billable_weight_grams IS DISTINCT FROM (v_quote.quote_snapshot ->> 'billableWeightGrams')::numeric
    OR pg_catalog.abs(v_insurance - ((v_quote.quote_snapshot -> 'breakdown' ->> 'seguroPorcentaje')::numeric
      * greatest(0, v_subtotal - (v_quote.quote_snapshot -> 'breakdown' ->> 'seguroUmbralCop')::numeric))) > 0.000001 THEN
    RAISE EXCEPTION 'Quote totals no longer match current products and tariff snapshot' USING ERRCODE = '22023';
  END IF;

  v_total := v_subtotal + v_quote.amount_cop;
  IF v_total > 9999999999.99 THEN RAISE EXCEPTION 'Order total exceeds supported COP precision' USING ERRCODE = '22023'; END IF;
  v_order_id := pg_catalog.gen_random_uuid();
  v_order_number := 'ORD-' || pg_catalog.to_char(v_now AT TIME ZONE 'UTC', 'YYYYMMDD')
    || '-' || pg_catalog.upper(pg_catalog.replace(v_order_id::text, '-', ''));
  v_order_expires_at := v_now + interval '24 hours';
  v_reservation_expires_at := LEAST(v_now + interval '20 minutes', v_order_expires_at, v_quote.expires_at);

  INSERT INTO public.orders (
    id, order_number, user_id, email, customer_name, phone, status, payment_status,
    shipment_status, expires_at, currency, subtotal, discount_amount, shipping_amount,
    total, payment_provider, shipping_provider, shipping_method, shipping_quote_id,
    shipping_quote_snapshot, shipping_address, notes, idempotency_key, request_hash,
    created_at, updated_at
  ) VALUES (
    v_order_id, v_order_number, p_user_id, v_email, v_address ->> 'recipientName',
    v_address ->> 'phone', 'pending_payment', 'pending', 'pending', v_order_expires_at,
    'COP', v_subtotal, 0, v_quote.amount_cop, v_total, 'local', 'coordinadora',
    'Coordinadora', v_quote.id, v_quote.quote_snapshot, v_address,
    NULLIF(p_request ->> 'note', ''), p_idempotency_key, v_request_hash, v_now, v_now
  ) RETURNING * INTO v_order;

  FOR v_item IN
    SELECT requested.value FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
    ORDER BY requested.value ->> 'productId'
  LOOP
    SELECT product.* INTO v_product FROM public.products AS product
    WHERE product.id = (v_item ->> 'productId')::uuid;
    v_quantity := (v_item ->> 'quantity')::integer;
    INSERT INTO public.order_items (order_id, product_id, product_name, sku, image_path, quantity, unit_price, total_price, created_at)
    VALUES (v_order.id, v_product.id, v_product.name, v_product.sku, v_product.main_image,
      v_quantity, v_product.price, v_product.price * v_quantity, v_now);
    INSERT INTO public.inventory_reservations (order_id, product_id, quantity, status, expires_at, created_at)
    VALUES (v_order.id, v_product.id, v_quantity, 'active', v_reservation_expires_at, v_now);
  END LOOP;

  INSERT INTO public.payments (order_id, payment_provider, status, amount, currency, created_at)
  VALUES (v_order.id, 'local', 'pending', v_total, 'COP', v_now);

  UPDATE public.shipping_quotes
  SET status = 'consumed', consumed_order_id = v_order.id, consumed_at = v_now
  WHERE id = v_quote.id AND status = 'issued' AND consumed_order_id IS NULL AND expires_at > v_now;
  GET DIAGNOSTICS v_item_count = ROW_COUNT;
  IF v_item_count <> 1 THEN RAISE EXCEPTION 'Shipping quote was already consumed' USING ERRCODE = '40001'; END IF;

  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'id', item.id, 'orderId', item.order_id, 'productId', item.product_id,
    'productName', item.product_name, 'sku', item.sku, 'imagePath', item.image_path,
    'quantity', item.quantity, 'unitPrice', item.unit_price, 'totalPrice', item.total_price,
    'createdAt', item.created_at
  ) ORDER BY item.created_at, item.id), '[]'::jsonb)
  INTO v_items_json FROM public.order_items AS item WHERE item.order_id = v_order.id;

  RETURN pg_catalog.jsonb_build_object('order', pg_catalog.jsonb_build_object(
    'id', v_order.id, 'orderNumber', v_order.order_number, 'userId', v_order.user_id,
    'email', v_order.email, 'customerName', v_order.customer_name, 'phone', v_order.phone,
    'status', v_order.status, 'paymentStatus', v_order.payment_status,
    'shipmentStatus', v_order.shipment_status, 'currency', v_order.currency,
    'subtotal', v_order.subtotal, 'discountAmount', v_order.discount_amount,
    'shippingAmount', v_order.shipping_amount, 'total', v_order.total,
    'paymentProvider', v_order.payment_provider, 'shippingProvider', v_order.shipping_provider,
    'shippingMethod', v_order.shipping_method, 'shippingQuoteId', v_order.shipping_quote_id,
    'shippingQuoteSnapshot', v_order.shipping_quote_snapshot, 'shippingAddress', v_order.shipping_address,
    'notes', v_order.notes, 'reservationExpiresAt', v_reservation_expires_at,
    'items', v_items_json, 'createdAt', v_order.created_at, 'updatedAt', v_order.updated_at
  ));
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_pending_order(
  p_user_id uuid,
  p_idempotency_key uuid,
  p_request jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_rate_id uuid;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may create pending orders' USING ERRCODE = '42501';
  END IF;
  IF pg_catalog.jsonb_typeof(p_request -> 'shippingQuoteId') = 'string'
    AND (p_request ->> 'shippingQuoteId') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN
    SELECT quote.rate_id INTO v_rate_id FROM public.shipping_quotes AS quote
    WHERE quote.id = (p_request ->> 'shippingQuoteId')::uuid;
    IF FOUND AND v_rate_id IS NULL THEN
      RETURN public.create_pending_order_tariff(p_user_id, p_idempotency_key, p_request);
    END IF;
  END IF;
  RETURN public.create_pending_order_coordinadora(p_user_id, p_idempotency_key, p_request);
END;
$function$;

REVOKE ALL ON FUNCTION public.create_pending_order_tariff(uuid, uuid, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_pending_order_coordinadora(uuid, uuid, jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_pending_order_coordinadora(uuid, uuid, jsonb) TO service_role;
REVOKE ALL ON FUNCTION public.create_pending_order(uuid, uuid, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_pending_order(uuid, uuid, jsonb) TO service_role;

DO $$
BEGIN
  IF to_regprocedure('public.confirm_pending_order_requote(uuid,uuid,uuid,text,jsonb,jsonb,numeric,timestamptz)') IS NOT NULL
     AND to_regprocedure('public.confirm_pending_order_requote_coordinadora(uuid,uuid,uuid,text,jsonb,jsonb,numeric,timestamptz)') IS NULL THEN
    ALTER FUNCTION public.confirm_pending_order_requote(uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz)
      RENAME TO confirm_pending_order_requote_coordinadora;
  END IF;
END
$$;

CREATE OR REPLACE FUNCTION public.confirm_pending_order_requote_tariff(
  p_order_id uuid,
  p_user_id uuid,
  p_shipping_quote_id uuid,
  p_destination_code text,
  p_address jsonb,
  p_items jsonb,
  p_confirmed_total numeric,
  p_expected_updated_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_order public.orders%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_quote public.shipping_quotes%ROWTYPE;
  v_old_quote public.shipping_quotes%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_product public.products%ROWTYPE;
  v_snapshot jsonb;
  v_subtotal numeric(12,2) := 0;
  v_shipping numeric(12,2);
  v_base_rate numeric(12,2);
  v_insurance numeric(12,2);
  v_total numeric(12,2);
  v_product_weight_grams numeric(12,2) := 0;
  v_packaging_weight_grams numeric(12,2) := 0;
  v_billable_weight_grams numeric(12,2);
  v_quantity integer;
  v_package_count integer := 0;
  v_other_reserved bigint;
  v_old_attempt_ids jsonb;
  v_item_count integer;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may reprice pending orders' USING ERRCODE = '42501';
  END IF;
  IF p_order_id IS NULL OR p_user_id IS NULL OR p_shipping_quote_id IS NULL
    OR p_destination_code !~ '^[0-9]{8}$' OR p_address ->> 'country' IS DISTINCT FROM 'CO'
    OR pg_catalog.jsonb_typeof(p_items) IS DISTINCT FROM 'array'
    OR pg_catalog.jsonb_array_length(p_items) NOT BETWEEN 1 AND 20
    OR p_confirmed_total IS NULL OR p_expected_updated_at IS NULL THEN
    RAISE EXCEPTION 'Invalid pending-order reprice request' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_order_id::text, 120120));
  SELECT order_row.* INTO v_order FROM public.orders AS order_row WHERE order_row.id = p_order_id FOR UPDATE;
  IF NOT FOUND OR v_order.user_id IS DISTINCT FROM p_user_id OR v_order.status <> 'pending_payment'
    OR v_order.expires_at <= v_now OR v_order.updated_at IS DISTINCT FROM p_expected_updated_at THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'order_unavailable');
  END IF;

  IF EXISTS (SELECT 1 FROM public.payment_attempts AS attempt WHERE attempt.order_id = p_order_id
    AND (attempt.status IN ('created', 'pending') OR attempt.session_state IN ('creating', 'outcome_unknown')))
    OR EXISTS (SELECT 1 FROM public.payment_attempts AS attempt WHERE attempt.order_id = p_order_id
      AND attempt.status NOT IN ('rejected', 'error', 'expired', 'voided')) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'attempt_not_terminal');
  END IF;

  SELECT payment.* INTO v_payment FROM public.payments AS payment WHERE payment.order_id = p_order_id FOR UPDATE;
  IF NOT FOUND OR v_payment.currency <> 'COP' OR v_payment.amount IS DISTINCT FROM v_order.total
    OR v_payment.status NOT IN ('pending', 'rejected', 'error') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'payment_unavailable');
  END IF;

  PERFORM quote.id FROM public.shipping_quotes AS quote
  WHERE quote.id = p_shipping_quote_id OR quote.id = v_order.shipping_quote_id ORDER BY quote.id FOR UPDATE;
  SELECT quote.* INTO v_quote FROM public.shipping_quotes AS quote WHERE quote.id = p_shipping_quote_id;
  IF NOT FOUND OR v_quote.rate_id IS NOT NULL OR v_quote.user_id IS DISTINCT FROM p_user_id
    OR v_quote.status <> 'issued' OR v_quote.expires_at <= v_now
    OR v_quote.destination_code IS DISTINCT FROM p_destination_code
    OR v_quote.address_snapshot IS DISTINCT FROM p_address
    OR v_quote.items_snapshot IS DISTINCT FROM p_items OR v_quote.covered IS NOT TRUE
    OR v_quote.currency <> 'COP'
    OR v_quote.quote_snapshot ->> 'pricingModel' IS DISTINCT FROM 'urban_sport_store_tariffs_v1'
    OR pg_catalog.jsonb_array_length(v_quote.products_snapshot) <> pg_catalog.jsonb_array_length(p_items) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'quote_unavailable');
  END IF;

  PERFORM reservation.id FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = p_order_id ORDER BY reservation.product_id, reservation.id FOR UPDATE;
  IF EXISTS (SELECT 1 FROM public.inventory_reservations AS reservation
    WHERE reservation.order_id = p_order_id AND reservation.status = 'consumed') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'reservation_consumed');
  END IF;
  SELECT pg_catalog.count(*)::integer INTO v_item_count FROM public.order_items AS item WHERE item.order_id = p_order_id;
  IF v_item_count <> pg_catalog.jsonb_array_length(p_items)
    OR v_item_count <> pg_catalog.jsonb_array_length(v_quote.products_snapshot) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'cart_changed');
  END IF;
  PERFORM product.id FROM public.products AS product
  WHERE product.id IN (SELECT item.product_id FROM public.order_items AS item WHERE item.order_id = p_order_id)
  ORDER BY product.id FOR UPDATE;

  FOR v_item IN SELECT item.* FROM public.order_items AS item
    WHERE item.order_id = p_order_id ORDER BY item.product_id
  LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.jsonb_array_elements(p_items) AS requested(value)
      WHERE requested.value ->> 'productId' = v_item.product_id::text
        AND (requested.value ->> 'quantity')::integer = v_item.quantity) THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'cart_changed');
    END IF;
    SELECT product.* INTO v_product FROM public.products AS product WHERE product.id = v_item.product_id;
    SELECT snapshot.value INTO v_snapshot FROM pg_catalog.jsonb_array_elements(v_quote.products_snapshot) AS snapshot(value)
      WHERE snapshot.value ->> 'productId' = v_item.product_id::text;
    IF NOT FOUND OR v_product.is_active IS NOT TRUE
      OR v_product.sku IS DISTINCT FROM (v_snapshot ->> 'sku')
      OR v_product.category_id::text IS DISTINCT FROM v_snapshot ->> 'categoryId'
      OR v_product.price IS DISTINCT FROM (v_snapshot ->> 'unitPriceCop')::numeric
      OR v_item.quantity IS DISTINCT FROM (v_snapshot ->> 'quantity')::integer
      OR (v_snapshot ->> 'unitWeightGrams')::integer <= 0 THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'product_changed');
    END IF;
    v_subtotal := v_subtotal + v_product.price * v_item.quantity;
    v_product_weight_grams := v_product_weight_grams + (v_snapshot ->> 'unitWeightGrams')::numeric * v_item.quantity;
    v_package_count := v_package_count + v_item.quantity;
    SELECT COALESCE(pg_catalog.sum(reservation.quantity), 0) INTO v_other_reserved
    FROM public.inventory_reservations AS reservation
    WHERE reservation.product_id = v_product.id AND reservation.order_id <> p_order_id
      AND reservation.status = 'active' AND reservation.expires_at > v_now;
    IF v_product.stock - v_other_reserved < v_item.quantity THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'inventory_unavailable');
    END IF;
  END LOOP;

  v_packaging_weight_grams := COALESCE((v_quote.quote_snapshot ->> 'packagingWeightGrams')::numeric, 0);
  v_billable_weight_grams := greatest(1000, ceil((v_product_weight_grams + v_packaging_weight_grams) / 1000) * 1000);
  v_base_rate := (v_quote.quote_snapshot ->> 'baseRateCop')::numeric;
  v_insurance := (v_quote.quote_snapshot ->> 'insuranceCop')::numeric;
  v_shipping := round(v_base_rate + v_insurance);
  IF pg_catalog.abs(v_subtotal - v_quote.subtotal_cop) > 0.000001
    OR pg_catalog.abs(v_subtotal - (v_quote.quote_snapshot ->> 'subtotalCop')::numeric) > 0.000001
    OR pg_catalog.abs(v_shipping - v_quote.amount_cop) > 0.000001
    OR pg_catalog.abs(v_product_weight_grams - (v_quote.quote_snapshot ->> 'totalProductWeightGrams')::numeric) > 0.000001
    OR v_package_count IS DISTINCT FROM v_quote.package_count
    OR pg_catalog.abs(v_billable_weight_grams - v_quote.billable_weight_grams) > 0.000001 THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'quote_stale');
  END IF;

  v_total := v_subtotal - v_order.discount_amount + v_quote.amount_cop;
  IF p_confirmed_total IS DISTINCT FROM v_total THEN
    RETURN pg_catalog.jsonb_build_object('status', 'confirmation_required',
      'previous_total', v_order.total, 'subtotal', v_subtotal, 'shipping', v_quote.amount_cop, 'total', v_total);
  END IF;

  SELECT COALESCE(pg_catalog.jsonb_agg(attempt.id ORDER BY attempt.attempt_number), '[]'::jsonb)
  INTO v_old_attempt_ids FROM public.payment_attempts AS attempt WHERE attempt.order_id = p_order_id;
  INSERT INTO public.audit_logs (actor_id, action, entity, entity_id, after_data)
  VALUES (p_user_id, 'pending_order_requoted', 'orders', p_order_id::text,
    pg_catalog.jsonb_build_object('old_attempt_ids', v_old_attempt_ids,
      'previous_quote_id', v_order.shipping_quote_id, 'new_quote_id', v_quote.id,
      'previous_total', v_order.total, 'new_total', v_total));

  IF v_order.shipping_quote_id IS NOT NULL THEN
    SELECT quote.* INTO v_old_quote FROM public.shipping_quotes AS quote
    WHERE quote.id = v_order.shipping_quote_id FOR UPDATE;
    IF FOUND AND v_old_quote.status = 'consumed' AND v_old_quote.consumed_order_id = p_order_id THEN
      UPDATE public.shipping_quotes SET status = 'expired', consumed_order_id = NULL, consumed_at = NULL
      WHERE id = v_old_quote.id;
    END IF;
  END IF;

  UPDATE public.order_items AS item SET unit_price = product.price, total_price = product.price * item.quantity
  FROM public.products AS product WHERE item.order_id = p_order_id AND product.id = item.product_id;
  INSERT INTO public.inventory_reservations (order_id, product_id, quantity, status, expires_at)
  SELECT item.order_id, item.product_id, item.quantity, 'active', LEAST(v_now + interval '20 minutes', v_quote.expires_at)
  FROM public.order_items AS item WHERE item.order_id = p_order_id
  ON CONFLICT (order_id, product_id) DO UPDATE
  SET quantity = EXCLUDED.quantity, status = 'active', expires_at = EXCLUDED.expires_at;

  UPDATE public.orders SET subtotal = v_subtotal, shipping_amount = v_quote.amount_cop, total = v_total,
    shipping_provider = 'coordinadora', shipping_method = 'Coordinadora',
    shipping_quote_id = v_quote.id, shipping_quote_snapshot = v_quote.quote_snapshot,
    shipping_address = p_address, updated_at = v_now
  WHERE id = p_order_id AND user_id = p_user_id AND status = 'pending_payment'
    AND expires_at > v_now AND updated_at = p_expected_updated_at;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order changed during reprice' USING ERRCODE = '40001'; END IF;

  UPDATE public.payments SET amount = v_total
  WHERE id = v_payment.id AND order_id = p_order_id AND amount = v_order.total
    AND status IN ('pending', 'rejected', 'error') AND currency = 'COP';
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment changed during reprice' USING ERRCODE = '40001'; END IF;
  UPDATE public.shipping_quotes SET status = 'consumed', consumed_order_id = p_order_id, consumed_at = v_now
  WHERE id = v_quote.id AND status = 'issued' AND expires_at > v_now AND consumed_order_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Quote changed during reprice' USING ERRCODE = '40001'; END IF;

  RETURN pg_catalog.jsonb_build_object('status', 'updated', 'order_id', p_order_id, 'total', v_total,
    'shipping_quote_id', v_quote.id, 'expires_at', v_order.expires_at,
    'reservation_expires_at', LEAST(v_now + interval '20 minutes', v_quote.expires_at));
END;
$function$;

CREATE OR REPLACE FUNCTION public.confirm_pending_order_requote(
  p_order_id uuid,
  p_user_id uuid,
  p_shipping_quote_id uuid,
  p_destination_code text,
  p_address jsonb,
  p_items jsonb,
  p_confirmed_total numeric,
  p_expected_updated_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_rate_id uuid;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may reprice pending orders' USING ERRCODE = '42501';
  END IF;
  SELECT quote.rate_id INTO v_rate_id FROM public.shipping_quotes AS quote WHERE quote.id = p_shipping_quote_id;
  IF FOUND AND v_rate_id IS NULL THEN
    RETURN public.confirm_pending_order_requote_tariff(
      p_order_id, p_user_id, p_shipping_quote_id, p_destination_code,
      p_address, p_items, p_confirmed_total, p_expected_updated_at
    );
  END IF;
  RETURN public.confirm_pending_order_requote_coordinadora(
    p_order_id, p_user_id, p_shipping_quote_id, p_destination_code,
    p_address, p_items, p_confirmed_total, p_expected_updated_at
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.confirm_pending_order_requote_tariff(uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.confirm_pending_order_requote_coordinadora(uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_pending_order_requote_coordinadora(uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz)
  TO service_role;
REVOKE ALL ON FUNCTION public.confirm_pending_order_requote(uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.confirm_pending_order_requote(uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz)
  TO service_role;

COMMIT;