BEGIN;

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
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_order public.orders%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_quote public.shipping_quotes%ROWTYPE;
  v_old_quote public.shipping_quotes%ROWTYPE;
  v_rate public.shipping_rates%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_product public.products%ROWTYPE;
  v_product_snapshot jsonb;
  v_old_attempt_ids jsonb;
  v_subtotal numeric(12,2) := 0;
  v_shipping numeric(12,2) := 0;
  v_total numeric(12,2);
  v_other_reserved integer;
  v_billable_weight numeric;
  v_handling numeric;
  v_package_count integer := 0;
  v_total_billable_weight numeric := 0;
  v_rate_snapshot jsonb;
  v_item_count integer;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may reprice pending orders'
      USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL OR p_user_id IS NULL OR p_shipping_quote_id IS NULL
    OR p_destination_code IS NULL OR p_destination_code !~ '^[0-9]{8}$'
    OR jsonb_typeof(p_address) IS DISTINCT FROM 'object'
    OR jsonb_typeof(p_items) IS DISTINCT FROM 'array'
    OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 20
    OR p_confirmed_total IS NULL OR p_confirmed_total < 0
    OR p_expected_updated_at IS NULL THEN
    RAISE EXCEPTION 'Invalid pending-order reprice request'
      USING ERRCODE = '22023';
  END IF;

  IF p_address ->> 'country' IS DISTINCT FROM 'CO'
    OR NOT (p_address ?& ARRAY[
      'recipientName', 'addressLine1', 'city', 'state',
      'postalCode', 'country', 'phone'
    ])
    OR EXISTS (
      SELECT 1
      FROM jsonb_array_elements(p_items) AS requested(value)
      WHERE jsonb_typeof(requested.value) IS DISTINCT FROM 'object'
        OR jsonb_typeof(requested.value -> 'productId') IS DISTINCT FROM 'string'
        OR (requested.value ->> 'productId')
          !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
        OR jsonb_typeof(requested.value -> 'quantity') IS DISTINCT FROM 'number'
        OR (requested.value ->> 'quantity') !~ '^[1-9][0-9]*$'
        OR (requested.value ->> 'quantity')::integer NOT BETWEEN 1 AND 20
    )
    OR (
      SELECT count(DISTINCT requested.value ->> 'productId')
      FROM jsonb_array_elements(p_items) AS requested(value)
    ) <> jsonb_array_length(p_items) THEN
    RAISE EXCEPTION 'Invalid address or cart'
      USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_order_id::text, 120120)
  );

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND OR v_order.user_id IS DISTINCT FROM p_user_id
    OR v_order.status <> 'pending_payment'
    OR v_order.expires_at <= v_now
    OR v_order.updated_at IS DISTINCT FROM p_expected_updated_at THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'order_unavailable');
  END IF;

  PERFORM attempt.id
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = p_order_id
  ORDER BY attempt.attempt_number, attempt.id
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.payment_attempts
    WHERE order_id = p_order_id
      AND (status IN ('created', 'pending')
        OR session_state IN ('creating', 'outcome_unknown'))
  ) OR EXISTS (
    SELECT 1 FROM public.payment_attempts
    WHERE order_id = p_order_id
      AND status NOT IN ('rejected', 'error', 'expired', 'voided')
  ) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'attempt_not_terminal');
  END IF;

  SELECT * INTO v_payment
  FROM public.payments
  WHERE order_id = p_order_id
  FOR UPDATE;

  IF NOT FOUND OR v_payment.currency <> 'COP'
    OR v_payment.amount IS DISTINCT FROM v_order.total
    OR v_payment.status NOT IN ('pending', 'rejected', 'error') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'payment_unavailable');
  END IF;

  PERFORM quote.id
  FROM public.shipping_quotes AS quote
  WHERE quote.id = p_shipping_quote_id OR quote.id = v_order.shipping_quote_id
  ORDER BY quote.id
  FOR UPDATE;

  SELECT * INTO v_quote
  FROM public.shipping_quotes
  WHERE id = p_shipping_quote_id;

  IF NOT FOUND OR v_quote.user_id IS DISTINCT FROM p_user_id
    OR v_quote.status <> 'issued'
    OR v_quote.expires_at <= v_now
    OR v_quote.destination_code IS DISTINCT FROM p_destination_code
    OR v_quote.address_snapshot IS DISTINCT FROM p_address
    OR v_quote.items_snapshot IS DISTINCT FROM p_items
    OR v_quote.covered IS NOT TRUE
    OR v_quote.currency <> 'COP' THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'quote_unavailable');
  END IF;

  SELECT * INTO v_rate
  FROM public.shipping_rates
  WHERE id = v_quote.rate_id
  FOR SHARE;

  IF NOT FOUND OR v_rate.is_active IS NOT TRUE
    OR v_rate.carrier <> 'coordinadora'
    OR v_rate.destination_code IS DISTINCT FROM p_destination_code
    OR v_rate.destination_city IS DISTINCT FROM (p_address ->> 'city')
    OR v_rate.destination_department IS DISTINCT FROM (p_address ->> 'state')
    OR (v_now AT TIME ZONE 'America/Bogota')::date
      NOT BETWEEN v_rate.valid_from AND v_rate.valid_until THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'rate_changed');
  END IF;

  v_rate_snapshot := jsonb_build_object(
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

  IF v_quote.rate_snapshot IS DISTINCT FROM v_rate_snapshot THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'rate_snapshot_changed');
  END IF;

  PERFORM reservation.id
  FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = p_order_id
  ORDER BY reservation.product_id, reservation.id
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.inventory_reservations
    WHERE order_id = p_order_id AND status = 'consumed'
  ) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'reservation_consumed');
  END IF;

  SELECT count(*)::integer INTO v_item_count
  FROM public.order_items
  WHERE order_id = p_order_id;

  IF v_item_count <> jsonb_array_length(p_items)
    OR v_item_count <> (
      SELECT count(*) FROM jsonb_array_elements(v_quote.products_snapshot)
    ) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'cart_changed');
  END IF;

  PERFORM product.id
  FROM public.products AS product
  WHERE product.id IN (
    SELECT item.product_id FROM public.order_items AS item WHERE item.order_id = p_order_id
  )
  ORDER BY product.id
  FOR UPDATE;

  FOR v_item IN
    SELECT * FROM public.order_items
    WHERE order_id = p_order_id
    ORDER BY product_id
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM jsonb_array_elements(p_items) AS requested(value)
      WHERE requested.value ->> 'productId' = v_item.product_id::text
        AND (requested.value ->> 'quantity')::integer = v_item.quantity
    ) THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'cart_changed');
    END IF;

    SELECT * INTO v_product FROM public.products WHERE id = v_item.product_id;
    SELECT snapshot.value INTO v_product_snapshot
    FROM jsonb_array_elements(v_quote.products_snapshot) AS snapshot(value)
    WHERE snapshot.value ->> 'productId' = v_item.product_id::text;

    IF NOT FOUND OR v_product.is_active IS NOT TRUE
      OR v_product.sku IS DISTINCT FROM (v_product_snapshot ->> 'sku')
      OR v_product.shipping_weight_grams IS DISTINCT FROM
        (v_product_snapshot ->> 'realWeightGrams')::integer
      OR v_product.shipping_length_cm IS DISTINCT FROM
        (v_product_snapshot ->> 'lengthCm')::numeric
      OR v_product.shipping_width_cm IS DISTINCT FROM
        (v_product_snapshot ->> 'widthCm')::numeric
      OR v_product.shipping_height_cm IS DISTINCT FROM
        (v_product_snapshot ->> 'heightCm')::numeric
      OR v_product.shipping_declared_value_cop IS DISTINCT FROM
        (v_product_snapshot ->> 'declaredValueCop')::numeric
      OR v_product.shipping_units_per_guide IS DISTINCT FROM
        (v_product_snapshot ->> 'unitsPerGuide')::integer
      OR v_item.quantity IS DISTINCT FROM
        (v_product_snapshot ->> 'quantity')::integer THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'product_changed');
    END IF;

    v_subtotal := v_subtotal + v_product.price * v_item.quantity;
    IF v_product.shipping_weight_grams IS NULL
      OR v_product.shipping_length_cm IS NULL
      OR v_product.shipping_width_cm IS NULL
      OR v_product.shipping_height_cm IS NULL
      OR v_product.shipping_declared_value_cop IS NULL
      OR v_product.shipping_units_per_guide IS DISTINCT FROM 1 THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'shipping_data_missing');
    END IF;

    v_billable_weight := greatest(
      v_product.shipping_weight_grams,
      v_product.shipping_length_cm * v_product.shipping_width_cm
        * v_product.shipping_height_cm * 1000 / 2500
    );
    IF v_billable_weight < v_rate.min_billable_weight_grams
      OR v_billable_weight > v_rate.max_billable_weight_grams THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'weight_band_changed');
    END IF;

    SELECT COALESCE(sum(quantity), 0)::integer INTO v_other_reserved
    FROM public.inventory_reservations
    WHERE product_id = v_product.id AND order_id <> p_order_id
      AND status = 'active' AND expires_at > v_now;
    IF v_product.stock - v_other_reserved < v_item.quantity THEN
      RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'inventory_unavailable');
    END IF;

    v_handling := CASE
      WHEN v_rate.handling_type = 'percentage'
        AND v_rate.handling_basis = 'declared_value'
        THEN v_product.shipping_declared_value_cop * v_rate.handling_value / 100
      WHEN v_rate.handling_type = 'percentage'
        THEN v_rate.base_rate_cop * v_rate.handling_value / 100
      ELSE v_rate.handling_value
    END;
    v_handling := CASE v_rate.handling_rounding
      WHEN 'nearest_peso' THEN round(v_handling)
      WHEN 'up_peso' THEN ceil(v_handling)
      WHEN 'down_peso' THEN floor(v_handling)
      ELSE v_handling
    END;
    v_shipping := v_shipping + (v_rate.base_rate_cop + v_handling) * v_item.quantity;
    v_total_billable_weight := v_total_billable_weight + v_billable_weight * v_item.quantity;
    v_package_count := v_package_count + v_item.quantity;
  END LOOP;

  IF pg_catalog.abs(v_subtotal - v_quote.subtotal_cop) > 0.000001
    OR pg_catalog.abs(v_shipping - v_quote.amount_cop) > 0.000001
    OR v_package_count IS DISTINCT FROM v_quote.package_count
    OR pg_catalog.abs(v_total_billable_weight - v_quote.billable_weight_grams) > 0.000001 THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'quote_stale');
  END IF;

  v_total := v_subtotal - v_order.discount_amount + v_quote.amount_cop;
  IF p_confirmed_total IS DISTINCT FROM v_total THEN
    RETURN pg_catalog.jsonb_build_object(
      'status', 'confirmation_required',
      'previous_total', v_order.total,
      'subtotal', v_subtotal,
      'shipping', v_quote.amount_cop,
      'total', v_total
    );
  END IF;

  SELECT COALESCE(jsonb_agg(attempt.id ORDER BY attempt.attempt_number), '[]'::jsonb)
  INTO v_old_attempt_ids
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = p_order_id;

  INSERT INTO public.audit_logs (actor_id, action, entity, entity_id, after_data)
  VALUES (p_user_id, 'pending_order_requoted', 'orders', p_order_id::text,
    jsonb_build_object(
      'old_attempt_ids', v_old_attempt_ids,
      'previous_quote_id', v_order.shipping_quote_id,
      'new_quote_id', v_quote.id,
      'previous_total', v_order.total,
      'new_total', v_total
    ));

  IF v_order.shipping_quote_id IS NOT NULL THEN
    SELECT * INTO v_old_quote FROM public.shipping_quotes
    WHERE id = v_order.shipping_quote_id FOR UPDATE;
    IF FOUND AND v_old_quote.status = 'consumed'
      AND v_old_quote.consumed_order_id = p_order_id THEN
      UPDATE public.shipping_quotes
      SET status = 'expired', consumed_order_id = NULL, consumed_at = NULL
      WHERE id = v_old_quote.id;
    END IF;
  END IF;

  UPDATE public.order_items AS item
  SET unit_price = product.price, total_price = product.price * item.quantity
  FROM public.products AS product
  WHERE item.order_id = p_order_id AND product.id = item.product_id;

  INSERT INTO public.inventory_reservations
    (order_id, product_id, quantity, status, expires_at)
  SELECT item.order_id, item.product_id, item.quantity, 'active', v_now + interval '20 minutes'
  FROM public.order_items AS item
  WHERE item.order_id = p_order_id
  ON CONFLICT (order_id, product_id) DO UPDATE
  SET quantity = EXCLUDED.quantity, status = 'active', expires_at = EXCLUDED.expires_at;

  UPDATE public.orders
  SET subtotal = v_subtotal, shipping_amount = v_quote.amount_cop,
      total = v_total, shipping_provider = 'coordinadora',
      shipping_quote_id = v_quote.id, shipping_quote_snapshot = v_quote.quote_snapshot,
      shipping_address = p_address, updated_at = v_now
  WHERE id = p_order_id AND user_id = p_user_id
    AND status = 'pending_payment' AND expires_at > v_now
    AND updated_at = p_expected_updated_at;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order changed during reprice' USING ERRCODE = '40001';
  END IF;

  UPDATE public.payments
  SET amount = v_total
  WHERE id = v_payment.id AND order_id = p_order_id
    AND amount = v_order.total AND status IN ('pending', 'rejected', 'error')
    AND currency = 'COP';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Payment changed during reprice' USING ERRCODE = '40001';
  END IF;

  UPDATE public.shipping_quotes
  SET status = 'consumed', consumed_order_id = p_order_id, consumed_at = v_now
  WHERE id = v_quote.id AND status = 'issued'
    AND expires_at > v_now AND consumed_order_id IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Quote changed during reprice' USING ERRCODE = '40001';
  END IF;

  RETURN pg_catalog.jsonb_build_object(
    'status', 'updated', 'order_id', p_order_id, 'total', v_total,
    'shipping_quote_id', v_quote.id, 'expires_at', v_order.expires_at,
    'reservation_expires_at', v_now + interval '20 minutes'
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.confirm_pending_order_requote(
  uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_pending_order_requote(
  uuid, uuid, uuid, text, jsonb, jsonb, numeric, timestamptz
) TO service_role;

CREATE OR REPLACE FUNCTION public.claim_payment_session(
  p_order_id uuid,
  p_user_id uuid,
  p_claim_token uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_quote public.shipping_quotes%ROWTYPE;
  v_attempt_found boolean := false;
  v_attempt_count integer;
  v_item_count integer;
  v_attempt_number integer;
  v_now timestamptz := pg_catalog.clock_timestamp();
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may claim payment sessions'
      USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL OR p_user_id IS NULL OR p_claim_token IS NULL THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'invalid_request');
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_order_id::text, 120120)
  );

  SELECT order_row.* INTO v_order
  FROM public.orders AS order_row
  WHERE order_row.id = p_order_id
  FOR UPDATE;

  IF NOT FOUND OR v_order.user_id IS DISTINCT FROM p_user_id
    OR v_order.status <> 'pending_payment' OR v_order.expires_at <= v_now THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'order_unavailable');
  END IF;

  PERFORM attempt.id
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = p_order_id
  ORDER BY attempt.attempt_number, attempt.id
  FOR UPDATE;

  SELECT attempt.* INTO v_attempt
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = p_order_id
    AND attempt.status IN ('created', 'pending')
  ORDER BY attempt.attempt_number DESC, attempt.id
  LIMIT 1;
  v_attempt_found := FOUND;

  SELECT pg_catalog.count(*) INTO v_attempt_count
  FROM public.payments AS payment
  WHERE payment.order_id = p_order_id;
  IF v_attempt_count <> 1 THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'payment_unavailable');
  END IF;

  SELECT payment.* INTO v_payment
  FROM public.payments AS payment
  WHERE payment.order_id = p_order_id
  FOR UPDATE;

  IF v_payment.amount <> v_order.total OR v_payment.currency <> v_order.currency
    OR v_payment.status = 'approved' OR (v_attempt_found AND v_payment.status <> 'pending') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'payment_unavailable');
  END IF;

  SELECT quote.* INTO v_quote
  FROM public.shipping_quotes AS quote
  WHERE quote.id = v_order.shipping_quote_id
  FOR UPDATE;
  IF NOT FOUND OR v_quote.status <> 'consumed'
    OR v_quote.consumed_order_id IS DISTINCT FROM p_order_id
    OR v_quote.expires_at <= v_now THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'quote_expired');
  END IF;

  IF v_attempt_found AND v_attempt.session_state = 'outcome_unknown' THEN
    RETURN pg_catalog.jsonb_build_object(
      'status', 'outcome_unknown', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference
    );
  END IF;

  PERFORM reservation.id
  FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = p_order_id
  ORDER BY reservation.product_id, reservation.id
  FOR UPDATE;

  PERFORM product.id
  FROM public.products AS product
  JOIN public.order_items AS item ON item.product_id = product.id
  WHERE item.order_id = p_order_id
  ORDER BY product.id
  FOR UPDATE OF product;

  SELECT pg_catalog.count(*) INTO v_item_count
  FROM public.order_items AS item
  WHERE item.order_id = p_order_id;

  IF v_item_count = 0
    OR EXISTS (
      SELECT 1 FROM public.order_items AS item
      LEFT JOIN public.inventory_reservations AS reservation
        ON reservation.order_id = item.order_id AND reservation.product_id = item.product_id
      WHERE item.order_id = p_order_id
        AND (reservation.id IS NULL OR reservation.status <> 'active'
          OR reservation.expires_at <= v_now OR reservation.quantity <> item.quantity)
    )
    OR EXISTS (
      SELECT 1 FROM public.inventory_reservations AS reservation
      LEFT JOIN public.order_items AS item
        ON item.order_id = reservation.order_id AND item.product_id = reservation.product_id
      WHERE reservation.order_id = p_order_id AND item.id IS NULL
    ) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'reservation_unavailable');
  END IF;

  IF NOT v_attempt_found AND v_payment.status IN ('rejected', 'error') THEN
    UPDATE public.payments SET status = 'pending' WHERE id = v_payment.id;
    v_payment.status := 'pending';
  END IF;

  IF NOT v_attempt_found THEN
    SELECT COALESCE(pg_catalog.max(attempt.attempt_number), 0) + 1 INTO v_attempt_number
    FROM public.payment_attempts AS attempt
    WHERE attempt.order_id = p_order_id;
    INSERT INTO public.payment_attempts (
      order_id, payment_id, reference, attempt_number, status, expected_amount, currency
    ) VALUES (
      p_order_id, v_payment.id,
      'sess_' || pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''),
      v_attempt_number, 'created', v_payment.amount, v_payment.currency
    ) RETURNING * INTO v_attempt;
  ELSIF v_attempt.payment_id <> v_payment.id
    OR v_attempt.expected_amount <> v_payment.amount
    OR v_attempt.currency <> v_payment.currency THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'attempt_unavailable');
  END IF;

  IF v_attempt.session_state = 'ready' THEN
    IF v_attempt.checkout_expires_at > v_now THEN
      RETURN pg_catalog.jsonb_build_object(
        'status', 'ready', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference,
        'checkout_url', v_attempt.checkout_url, 'checkout_expires_at', v_attempt.checkout_expires_at
      );
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'status', 'conflict', 'reason', 'session_expired',
      'attempt_id', v_attempt.id, 'reference', v_attempt.reference
    );
  END IF;

  IF v_attempt.session_state = 'creating' THEN
    IF v_attempt.session_claim_expires_at > v_now THEN
      RETURN pg_catalog.jsonb_build_object(
        'status', 'in_progress', 'attempt_id', v_attempt.id,
        'reference', v_attempt.reference, 'claim_expires_at', v_attempt.session_claim_expires_at
      );
    END IF;
    UPDATE public.payment_attempts
    SET session_state = 'outcome_unknown', session_claim_token = NULL,
        session_claim_expires_at = NULL, session_error_code = 'claim_expired',
        updated_at = pg_catalog.clock_timestamp()
    WHERE id = v_attempt.id
    RETURNING * INTO v_attempt;
    RETURN pg_catalog.jsonb_build_object(
      'status', 'outcome_unknown', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference
    );
  END IF;

  IF v_attempt.session_state = 'failed' THEN
    RETURN pg_catalog.jsonb_build_object(
      'status', 'conflict', 'reason', 'session_failed',
      'attempt_id', v_attempt.id, 'reference', v_attempt.reference
    );
  END IF;

  UPDATE public.payment_attempts
  SET session_state = 'creating', session_claim_token = p_claim_token,
      session_claim_expires_at = v_now + interval '2 minutes', session_error_code = NULL,
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = v_attempt.id
  RETURNING * INTO v_attempt;

  RETURN pg_catalog.jsonb_build_object(
    'status', 'claimed', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference,
    'attempt_number', v_attempt.attempt_number, 'expected_amount', v_attempt.expected_amount,
    'currency', v_attempt.currency, 'claim_token', v_attempt.session_claim_token,
    'claim_expires_at', v_attempt.session_claim_expires_at
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_payment_session(
  p_attempt_id uuid,
  p_claim_token uuid,
  p_outcome text,
  p_transaction_id text,
  p_checkout_url text,
  p_expires_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_quote public.shipping_quotes%ROWTYPE;
  v_order_id uuid;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_reservation_valid boolean;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may complete payment sessions'
      USING ERRCODE = '42501';
  END IF;

  IF p_attempt_id IS NULL OR p_claim_token IS NULL OR p_outcome IS NULL
    OR p_outcome NOT IN ('ready', 'retryable', 'outcome_unknown', 'failed')
    OR (p_transaction_id IS NOT NULL AND pg_catalog.length(p_transaction_id) NOT BETWEEN 1 AND 128)
    OR (p_outcome = 'ready' AND (
      p_checkout_url IS NULL OR pg_catalog.length(p_checkout_url) NOT BETWEEN 9 AND 2048
      OR p_checkout_url !~ '^https://[^[:space:]]+$' OR p_expires_at IS NULL OR p_expires_at <= v_now
    ))
    OR (p_outcome <> 'ready' AND (p_checkout_url IS NOT NULL OR p_expires_at IS NOT NULL))
    OR (p_outcome IN ('retryable', 'failed') AND p_transaction_id IS NOT NULL) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'invalid_outcome');
  END IF;

  SELECT attempt.order_id INTO v_order_id
  FROM public.payment_attempts AS attempt WHERE attempt.id = p_attempt_id;
  IF NOT FOUND THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'claim_obsolete');
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_order_id::text, 120120)
  );

  SELECT order_row.* INTO v_order
  FROM public.orders AS order_row WHERE order_row.id = v_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'order_unavailable');
  END IF;

  PERFORM attempt.id
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = v_order_id
  ORDER BY attempt.attempt_number, attempt.id
  FOR UPDATE;

  SELECT attempt.* INTO v_attempt
  FROM public.payment_attempts AS attempt
  WHERE attempt.id = p_attempt_id AND attempt.order_id = v_order_id
  FOR UPDATE;
  IF NOT FOUND OR v_attempt.session_state <> 'creating'
    OR v_attempt.session_claim_token IS DISTINCT FROM p_claim_token
    OR v_attempt.session_claim_expires_at <= v_now THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'claim_obsolete');
  END IF;

  SELECT payment.* INTO v_payment
  FROM public.payments AS payment
  WHERE payment.id = v_attempt.payment_id AND payment.order_id = v_order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN pg_catalog.jsonb_build_object('status', 'conflict', 'reason', 'payment_unavailable');
  END IF;

  SELECT quote.* INTO v_quote
  FROM public.shipping_quotes AS quote WHERE quote.id = v_order.shipping_quote_id FOR UPDATE;

  PERFORM reservation.id
  FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = v_order_id
  ORDER BY reservation.product_id, reservation.id
  FOR UPDATE;

  PERFORM product.id
  FROM public.products AS product
  JOIN public.order_items AS item ON item.product_id = product.id
  WHERE item.order_id = v_order_id
  ORDER BY product.id
  FOR UPDATE OF product;

  SELECT pg_catalog.count(*) > 0
    AND NOT EXISTS (
      SELECT 1 FROM public.order_items AS item
      LEFT JOIN public.inventory_reservations AS reservation
        ON reservation.order_id = item.order_id AND reservation.product_id = item.product_id
      WHERE item.order_id = v_order_id
        AND (reservation.id IS NULL OR reservation.status <> 'active'
          OR reservation.expires_at <= v_now OR reservation.quantity <> item.quantity)
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.inventory_reservations AS reservation
      LEFT JOIN public.order_items AS item
        ON item.order_id = reservation.order_id AND item.product_id = reservation.product_id
      WHERE reservation.order_id = v_order_id AND item.id IS NULL
    )
  INTO v_reservation_valid
  FROM public.order_items AS item WHERE item.order_id = v_order_id;
  v_reservation_valid := COALESCE(v_reservation_valid, false);

  IF p_outcome = 'ready' AND (
    v_order.status <> 'pending_payment' OR v_order.expires_at <= v_now
    OR v_payment.status <> 'pending' OR v_payment.amount <> v_order.total
    OR v_payment.currency <> v_order.currency OR NOT v_reservation_valid
    OR v_quote.id IS NULL OR v_quote.status <> 'consumed'
    OR v_quote.consumed_order_id IS DISTINCT FROM v_order_id OR v_quote.expires_at <= v_now
  ) THEN
    UPDATE public.payment_attempts
    SET session_state = 'outcome_unknown', session_claim_token = NULL,
        session_claim_expires_at = NULL, session_created_at = v_now,
        session_error_code = CASE
          WHEN v_quote.id IS NULL OR v_quote.status <> 'consumed'
            OR v_quote.consumed_order_id IS DISTINCT FROM v_order_id OR v_quote.expires_at <= v_now
            THEN 'quote_unavailable'
          ELSE 'reservation_invalid'
        END,
        transaction_id = COALESCE(transaction_id, p_transaction_id),
        updated_at = pg_catalog.clock_timestamp()
    WHERE id = v_attempt.id;
    RETURN pg_catalog.jsonb_build_object(
      'status', 'outcome_unknown', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference
    );
  END IF;

  IF p_outcome = 'ready' THEN
    UPDATE public.payment_attempts
    SET session_state = 'ready', session_claim_token = NULL, session_claim_expires_at = NULL,
        checkout_url = p_checkout_url, checkout_expires_at = p_expires_at,
        session_created_at = v_now, session_error_code = NULL,
        transaction_id = COALESCE(transaction_id, p_transaction_id), updated_at = pg_catalog.clock_timestamp()
    WHERE id = v_attempt.id;
    RETURN pg_catalog.jsonb_build_object(
      'status', 'ready', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference,
      'checkout_url', p_checkout_url, 'checkout_expires_at', p_expires_at
    );
  END IF;

  IF p_outcome = 'outcome_unknown' THEN
    UPDATE public.payment_attempts
    SET session_state = 'outcome_unknown', session_claim_token = NULL,
        session_claim_expires_at = NULL,
        session_created_at = CASE WHEN p_transaction_id IS NULL THEN session_created_at ELSE v_now END,
        session_error_code = 'provider_outcome_unknown',
        transaction_id = COALESCE(transaction_id, p_transaction_id), updated_at = pg_catalog.clock_timestamp()
    WHERE id = v_attempt.id;
    RETURN pg_catalog.jsonb_build_object(
      'status', 'outcome_unknown', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference
    );
  END IF;

  IF p_outcome = 'retryable' THEN
    UPDATE public.payment_attempts
    SET session_state = 'retryable', session_claim_token = NULL,
        session_claim_expires_at = NULL, checkout_url = NULL, checkout_expires_at = NULL,
        session_error_code = 'provider_retryable', updated_at = pg_catalog.clock_timestamp()
    WHERE id = v_attempt.id;
    RETURN pg_catalog.jsonb_build_object(
      'status', 'retryable', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference
    );
  END IF;

  UPDATE public.payment_attempts
  SET status = 'error', session_state = 'failed', session_claim_token = NULL,
      session_claim_expires_at = NULL, checkout_url = NULL, checkout_expires_at = NULL,
      session_error_code = 'provider_rejected', updated_at = pg_catalog.clock_timestamp()
  WHERE id = v_attempt.id;
  RETURN pg_catalog.jsonb_build_object(
    'status', 'failed', 'attempt_id', v_attempt.id, 'reference', v_attempt.reference
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_verified_wompi_event_after_requote(
  p_event_fingerprint text, p_provider_event_id text, p_reference text,
  p_transaction_id text, p_event_type text, p_provider_status text,
  p_amount numeric, p_currency text, p_received_at timestamptz,
  p_provider_transaction_reference text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_result text;
  v_event public.payment_events%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_order_id uuid;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may process payment events'
      USING ERRCODE = '42501';
  END IF;

  SELECT attempt.order_id INTO v_order_id
  FROM public.payment_attempts AS attempt
  WHERE attempt.reference = p_reference;

  IF FOUND THEN
    PERFORM pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(v_order_id::text, 120120)
    );

    SELECT order_row.* INTO v_order
    FROM public.orders AS order_row
    WHERE order_row.id = v_order_id
    FOR UPDATE;

    IF FOUND THEN
      PERFORM attempt.id
      FROM public.payment_attempts AS attempt
      WHERE attempt.order_id = v_order_id
      ORDER BY attempt.attempt_number, attempt.id
      FOR UPDATE;

      PERFORM payment.id
      FROM public.payments AS payment
      WHERE payment.order_id = v_order_id
      ORDER BY payment.id
      FOR UPDATE;

      PERFORM quote.id
      FROM public.shipping_quotes AS quote
      WHERE quote.id = v_order.shipping_quote_id
      ORDER BY quote.id
      FOR UPDATE;

      PERFORM reservation.id
      FROM public.inventory_reservations AS reservation
      WHERE reservation.order_id = v_order_id
      ORDER BY reservation.product_id, reservation.id
      FOR UPDATE;

      PERFORM product.id
      FROM public.products AS product
      JOIN public.order_items AS item ON item.product_id = product.id
      WHERE item.order_id = v_order_id
      ORDER BY product.id
      FOR UPDATE OF product;
    END IF;
  END IF;

  v_result := public.process_verified_wompi_event(
    p_event_fingerprint, p_provider_event_id, p_reference, p_transaction_id,
    p_event_type, p_provider_status, p_amount, p_currency, p_received_at,
    p_provider_transaction_reference
  );
  IF v_result <> 'stale' OR p_provider_status <> 'approved' THEN
    RETURN v_result;
  END IF;

  SELECT * INTO v_event FROM public.payment_events
  WHERE event_fingerprint = p_event_fingerprint AND provider_reference = p_reference
  FOR UPDATE;
  IF NOT FOUND OR v_event.attempt_id IS NULL OR v_event.order_id IS NULL THEN
    RETURN v_result;
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = v_event.order_id FOR UPDATE;
  PERFORM attempt.id FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = v_event.order_id
  ORDER BY attempt.attempt_number, attempt.id FOR UPDATE;
  SELECT * INTO v_attempt FROM public.payment_attempts
  WHERE id = v_event.attempt_id AND order_id = v_event.order_id FOR UPDATE;
  SELECT * INTO v_payment FROM public.payments
  WHERE id = v_attempt.payment_id AND order_id = v_attempt.order_id FOR UPDATE;

  IF NOT FOUND OR v_order.status NOT IN ('pending_payment', 'payment_review')
    OR v_order.shipping_quote_id IS NULL
    OR v_attempt.status NOT IN ('rejected', 'error', 'expired', 'voided')
    OR v_attempt.session_state IN ('creating', 'outcome_unknown')
    OR p_amount IS DISTINCT FROM v_attempt.expected_amount
    OR p_currency IS DISTINCT FROM v_attempt.currency
    OR (v_order.total = v_attempt.expected_amount
      AND v_payment.amount = v_attempt.expected_amount)
    OR NOT EXISTS (
      SELECT 1 FROM public.audit_logs AS audit
      WHERE audit.entity = 'orders' AND audit.entity_id = v_order.id::text
        AND audit.action = 'pending_order_requoted'
        AND audit.after_data -> 'old_attempt_ids' ? v_attempt.id::text
    ) THEN
    RETURN v_result;
  END IF;

  UPDATE public.payment_events
  SET processing_result = 'review_required', processed_at = pg_catalog.clock_timestamp()
  WHERE id = v_event.id AND processing_result = 'stale';
  UPDATE public.inventory_reservations SET status = 'released'
  WHERE order_id = v_order.id AND status = 'active';
  UPDATE public.orders SET status = 'payment_review'
  WHERE id = v_order.id AND status = 'pending_payment';
  RETURN 'review_required';
END;
$function$;

REVOKE ALL ON FUNCTION public.process_verified_wompi_event_after_requote(
  text, text, text, text, text, text, numeric, text, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_verified_wompi_event_after_requote(
  text, text, text, text, text, text, numeric, text, timestamptz, text
) TO service_role;

COMMIT;