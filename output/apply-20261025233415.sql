BEGIN;

CREATE FUNCTION public.create_pending_order(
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
	v_now timestamptz;
	v_address jsonb;
	v_items jsonb;
	v_item jsonb;
	v_product public.products%ROWTYPE;
	v_quote public.shipping_quotes%ROWTYPE;
	v_rate public.shipping_rates%ROWTYPE;
	v_order public.orders%ROWTYPE;
	v_product_snapshot jsonb;
	v_rate_snapshot jsonb;
	v_snapshot_found boolean;
	v_email text;
	v_profile_active boolean;
	v_request_hash text;
	v_order_id uuid;
	v_order_number text;
	v_subtotal numeric := 0;
	v_shipping numeric := 0;
	v_total numeric;
	v_billable_weight numeric;
	v_handling numeric;
	v_item_count integer;
	v_locked_product_count integer;
	v_package_count integer := 0;
	v_total_billable_weight numeric := 0;
	v_other_reserved bigint;
	v_quantity integer;
	v_order_expires_at timestamptz;
	v_reservation_expires_at timestamptz;
	v_existing boolean := false;
	v_items_json jsonb;
	v_result jsonb;
BEGIN
	IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
		RAISE EXCEPTION 'Only the authorized backend may create pending orders'
			USING ERRCODE = '42501';
	END IF;

	IF p_user_id IS NULL
		OR p_idempotency_key IS NULL
		OR pg_catalog.substring(p_idempotency_key::text, 15, 1) <> '4'
		OR pg_catalog.substring(p_idempotency_key::text, 20, 1) NOT IN ('8', '9', 'a', 'b') THEN
		RAISE EXCEPTION 'A UUID v4 Idempotency-Key is required'
			USING ERRCODE = '22023';
	END IF;

	IF p_request IS NULL
		OR pg_catalog.jsonb_typeof(p_request) IS DISTINCT FROM 'object'
		OR pg_catalog.octet_length(p_request::text) > 16384
		OR NOT (p_request ?& ARRAY['shippingQuoteId', 'address', 'items'])
		OR (p_request - 'shippingQuoteId' - 'address' - 'items' - 'note') <> '{}'::jsonb THEN
		RAISE EXCEPTION 'Invalid order request object'
			USING ERRCODE = '22023';
	END IF;

	v_address := p_request -> 'address';
	v_items := p_request -> 'items';

	IF pg_catalog.jsonb_typeof(v_address) IS DISTINCT FROM 'object'
		OR NOT (v_address ?& ARRAY[
			'recipientName', 'addressLine1', 'city', 'state',
			'postalCode', 'country', 'phone'
		])
		OR (v_address - 'recipientName' - 'addressLine1' - 'addressLine2'
			- 'city' - 'state' - 'postalCode' - 'country' - 'phone') <> '{}'::jsonb
		OR v_address ->> 'country' IS DISTINCT FROM 'CO'
		OR pg_catalog.jsonb_typeof(v_address -> 'recipientName') IS DISTINCT FROM 'string'
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'recipientName')) NOT BETWEEN 2 AND 120
		OR pg_catalog.jsonb_typeof(v_address -> 'addressLine1') IS DISTINCT FROM 'string'
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'addressLine1')) NOT BETWEEN 5 AND 180
		OR (v_address ? 'addressLine2' AND (
			pg_catalog.jsonb_typeof(v_address -> 'addressLine2') IS DISTINCT FROM 'string'
			OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'addressLine2')) > 120
		))
		OR pg_catalog.jsonb_typeof(v_address -> 'city') IS DISTINCT FROM 'string'
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'city')) NOT BETWEEN 2 AND 100
		OR pg_catalog.jsonb_typeof(v_address -> 'state') IS DISTINCT FROM 'string'
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'state')) NOT BETWEEN 2 AND 100
		OR pg_catalog.jsonb_typeof(v_address -> 'postalCode') IS DISTINCT FROM 'string'
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'postalCode')) NOT BETWEEN 3 AND 20
		OR pg_catalog.jsonb_typeof(v_address -> 'phone') IS DISTINCT FROM 'string'
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> 'phone')) NOT BETWEEN 7 AND 20
		OR (v_address ->> 'phone') !~ '^\+?[0-9 ()-]{7,20}$' THEN
		RAISE EXCEPTION 'Invalid inline shipping address'
			USING ERRCODE = '22023';
	END IF;

	IF p_request ? 'note' AND (
		pg_catalog.jsonb_typeof(p_request -> 'note') IS DISTINCT FROM 'string'
		OR pg_catalog.length(p_request ->> 'note') > 500
	) THEN
		RAISE EXCEPTION 'Invalid order note'
			USING ERRCODE = '22023';
	END IF;

	IF pg_catalog.jsonb_typeof(v_items) IS DISTINCT FROM 'array'
		OR pg_catalog.jsonb_array_length(v_items) NOT BETWEEN 1 AND 20 THEN
		RAISE EXCEPTION 'Order must contain between 1 and 20 products'
			USING ERRCODE = '22023';
	END IF;

	IF EXISTS (
		SELECT 1
		FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
		WHERE pg_catalog.jsonb_typeof(requested.value) IS DISTINCT FROM 'object'
			OR NOT (requested.value ?& ARRAY['productId', 'quantity'])
			OR (requested.value - 'productId' - 'quantity') <> '{}'::jsonb
			OR pg_catalog.jsonb_typeof(requested.value -> 'productId') IS DISTINCT FROM 'string'
			OR (requested.value ->> 'productId')
				!~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
			OR pg_catalog.jsonb_typeof(requested.value -> 'quantity') IS DISTINCT FROM 'number'
			OR (requested.value ->> 'quantity') !~ '^[1-9][0-9]?$'
			OR (requested.value ->> 'quantity')::numeric NOT BETWEEN 1 AND 20
	) OR (
		SELECT pg_catalog.count(DISTINCT requested.value ->> 'productId')
		FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
	) <> pg_catalog.jsonb_array_length(v_items) THEN
		RAISE EXCEPTION 'Invalid or duplicate order products'
			USING ERRCODE = '22023';
	END IF;

	IF pg_catalog.jsonb_typeof(p_request -> 'shippingQuoteId') IS DISTINCT FROM 'string'
		OR (p_request ->> 'shippingQuoteId')
			!~* '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN
		RAISE EXCEPTION 'A valid shipping quote is required'
			USING ERRCODE = '22023';
	END IF;

	SELECT profile.is_active, auth_user.email
	INTO v_profile_active, v_email
	FROM public.profiles AS profile
	JOIN auth.users AS auth_user ON auth_user.id = profile.id
	WHERE profile.id = p_user_id
	FOR SHARE OF profile;

	IF NOT FOUND OR v_profile_active IS NOT TRUE
		OR v_email IS NULL OR pg_catalog.length(pg_catalog.btrim(v_email)) = 0 THEN
		RAISE EXCEPTION 'An active account with an email is required'
			USING ERRCODE = '42501';
	END IF;

	v_request_hash := pg_catalog.encode(
		extensions.digest(p_request::text, 'sha256'),
		'hex'
	);

	PERFORM pg_catalog.pg_advisory_xact_lock(
		pg_catalog.hashtextextended(p_idempotency_key::text, 120121)
	);

	SELECT order_row.*
	INTO v_order
	FROM public.orders AS order_row
	WHERE order_row.idempotency_key = p_idempotency_key
	FOR UPDATE;
	v_existing := FOUND;

	IF v_existing THEN
		IF v_order.user_id IS DISTINCT FROM p_user_id
			OR v_order.request_hash IS DISTINCT FROM v_request_hash THEN
			RAISE EXCEPTION 'Idempotency-Key was already used for a different request'
				USING ERRCODE = '23505',
							CONSTRAINT = 'orders_idempotency_key_key';
		END IF;

		SELECT min(reservation.expires_at)
		INTO v_reservation_expires_at
		FROM public.inventory_reservations AS reservation
		WHERE reservation.order_id = v_order.id
			AND reservation.status = 'active';
	ELSE
		SELECT quote.*
		INTO v_quote
		FROM public.shipping_quotes AS quote
		WHERE quote.id = (p_request ->> 'shippingQuoteId')::uuid
		FOR UPDATE;

		IF NOT FOUND THEN
			RAISE EXCEPTION 'Shipping quote is unavailable'
				USING ERRCODE = '22023';
		END IF;

		SELECT rate.*
		INTO v_rate
		FROM public.shipping_rates AS rate
		WHERE rate.id = v_quote.rate_id
		FOR SHARE;

		IF NOT FOUND THEN
			RAISE EXCEPTION 'Shipping rate is unavailable'
				USING ERRCODE = '22023';
		END IF;

		PERFORM product.id
		FROM public.products AS product
		JOIN pg_catalog.jsonb_array_elements(v_items) AS requested(value)
			ON product.id = (requested.value ->> 'productId')::uuid
		WHERE product.is_active IS TRUE
		ORDER BY product.id
		FOR UPDATE OF product;
		GET DIAGNOSTICS v_locked_product_count = ROW_COUNT;

		v_now := pg_catalog.clock_timestamp();

		IF v_locked_product_count <> pg_catalog.jsonb_array_length(v_items)
			OR v_quote.user_id IS DISTINCT FROM p_user_id
			OR v_quote.carrier <> 'coordinadora'
			OR v_quote.currency <> 'COP'
			OR v_quote.covered IS NOT TRUE
			OR v_quote.status <> 'issued'
			OR v_quote.consumed_order_id IS NOT NULL
			OR v_quote.expires_at <= v_now
			OR v_quote.address_snapshot IS DISTINCT FROM v_address
			OR v_quote.items_snapshot IS DISTINCT FROM v_items
			OR pg_catalog.jsonb_array_length(v_quote.products_snapshot)
				<> pg_catalog.jsonb_array_length(v_items) THEN
			RAISE EXCEPTION 'Shipping quote is expired, incompatible, or unavailable'
				USING ERRCODE = '22023';
		END IF;

		IF v_rate.is_active IS NOT TRUE
			OR v_rate.carrier <> 'coordinadora'
			OR v_rate.destination_code IS DISTINCT FROM v_quote.destination_code
			OR v_rate.destination_city IS DISTINCT FROM (v_address ->> 'city')
			OR v_rate.destination_department IS DISTINCT FROM (v_address ->> 'state')
			OR (v_now AT TIME ZONE 'America/Bogota')::date
				NOT BETWEEN v_rate.valid_from AND v_rate.valid_until THEN
			RAISE EXCEPTION 'Shipping rate is no longer valid for this quote'
				USING ERRCODE = '22023';
		END IF;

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

		IF v_quote.rate_snapshot IS DISTINCT FROM v_rate_snapshot THEN
			RAISE EXCEPTION 'Shipping rate changed after quote creation'
				USING ERRCODE = '22023';
		END IF;

		FOR v_item IN
			SELECT requested.value
			FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
			ORDER BY requested.value ->> 'productId'
		LOOP
			v_quantity := (v_item ->> 'quantity')::integer;

			SELECT product.*
			INTO v_product
			FROM public.products AS product
			WHERE product.id = (v_item ->> 'productId')::uuid
				AND product.is_active IS TRUE;

			IF NOT FOUND THEN
				RAISE EXCEPTION 'A requested product is unavailable'
					USING ERRCODE = '22023';
			END IF;

			SELECT snapshot.value
			INTO v_product_snapshot
			FROM pg_catalog.jsonb_array_elements(v_quote.products_snapshot) AS snapshot(value)
			WHERE snapshot.value ->> 'productId' = v_product.id::text;
			v_snapshot_found := FOUND;

			IF NOT v_snapshot_found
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
				OR v_quantity IS DISTINCT FROM (v_product_snapshot ->> 'quantity')::integer
				OR v_product.shipping_weight_grams IS NULL
				OR v_product.shipping_length_cm IS NULL
				OR v_product.shipping_width_cm IS NULL
				OR v_product.shipping_height_cm IS NULL
				OR v_product.shipping_declared_value_cop IS NULL
				OR v_product.shipping_units_per_guide IS DISTINCT FROM 1 THEN
				RAISE EXCEPTION 'Product or package changed after quote creation'
					USING ERRCODE = '22023';
			END IF;

			v_subtotal := v_subtotal + v_product.price * v_quantity;
			v_billable_weight := greatest(
				v_product.shipping_weight_grams,
				v_product.shipping_length_cm * v_product.shipping_width_cm
					* v_product.shipping_height_cm * 1000 / 2500
			);

			IF v_billable_weight < v_rate.min_billable_weight_grams
				OR v_billable_weight > v_rate.max_billable_weight_grams THEN
				RAISE EXCEPTION 'Product package no longer matches the shipping rate band'
					USING ERRCODE = '22023';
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
			v_shipping := v_shipping + (v_rate.base_rate_cop + v_handling) * v_quantity;
			v_total_billable_weight := v_total_billable_weight + v_billable_weight * v_quantity;
			v_package_count := v_package_count + v_quantity;

			SELECT COALESCE(pg_catalog.sum(reservation.quantity), 0)
			INTO v_other_reserved
			FROM public.inventory_reservations AS reservation
			WHERE reservation.product_id = v_product.id
				AND reservation.status = 'active'
				AND reservation.expires_at > v_now;

			IF v_product.stock - v_other_reserved < v_quantity THEN
				RAISE EXCEPTION 'Insufficient available inventory'
					USING ERRCODE = '23514';
			END IF;
		END LOOP;

		IF pg_catalog.abs(v_subtotal - v_quote.subtotal_cop) > 0.000001
			OR pg_catalog.abs(v_shipping - v_quote.amount_cop) > 0.000001
			OR v_package_count IS DISTINCT FROM v_quote.package_count
			OR pg_catalog.abs(v_total_billable_weight - v_quote.billable_weight_grams) > 0.000001 THEN
			RAISE EXCEPTION 'Quote totals no longer match current products and rate'
				USING ERRCODE = '22023';
		END IF;

		v_order_id := pg_catalog.gen_random_uuid();
		v_order_number := 'ORD-'
			|| pg_catalog.to_char(v_now AT TIME ZONE 'UTC', 'YYYYMMDD')
			|| '-'
			|| pg_catalog.upper(pg_catalog.replace(v_order_id::text, '-', ''));
		v_order_expires_at := v_now + interval '24 hours';
		v_reservation_expires_at := LEAST(
			v_now + interval '20 minutes',
			v_order_expires_at,
			v_quote.expires_at
		);
		v_total := v_subtotal + v_quote.amount_cop;
		IF v_total > 9999999999.99 THEN
			RAISE EXCEPTION 'Order total exceeds the supported COP precision'
				USING ERRCODE = '22023';
		END IF;

		INSERT INTO public.orders (
			id, order_number, user_id, email, customer_name, phone, status,
			payment_status, shipment_status, expires_at, currency, subtotal,
			discount_amount, shipping_amount, total, payment_provider,
			shipping_provider, shipping_method, shipping_quote_id,
			shipping_quote_snapshot, shipping_address, notes, idempotency_key,
			request_hash, created_at, updated_at
		)
		VALUES (
			v_order_id, v_order_number, p_user_id, v_email,
			v_address ->> 'recipientName', v_address ->> 'phone',
			'pending_payment', 'pending', 'pending', v_order_expires_at, 'COP',
			v_subtotal, 0, v_quote.amount_cop, v_total, 'local',
			'coordinadora', 'Coordinadora', v_quote.id,
			v_quote.quote_snapshot, v_address, NULLIF(p_request ->> 'note', ''),
			p_idempotency_key, v_request_hash, v_now, v_now
		)
		RETURNING * INTO v_order;

		FOR v_item IN
			SELECT requested.value
			FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
			ORDER BY requested.value ->> 'productId'
		LOOP
			SELECT product.*
			INTO v_product
			FROM public.products AS product
			WHERE product.id = (v_item ->> 'productId')::uuid;

			v_quantity := (v_item ->> 'quantity')::integer;

			INSERT INTO public.order_items (
				order_id, product_id, product_name, sku, image_path,
				quantity, unit_price, total_price, created_at
			)
			VALUES (
				v_order.id, v_product.id, v_product.name, v_product.sku,
				v_product.main_image, v_quantity, v_product.price,
				v_product.price * v_quantity, v_now
			);

			INSERT INTO public.inventory_reservations (
				order_id, product_id, quantity, status, expires_at, created_at
			)
			VALUES (
				v_order.id, v_product.id, v_quantity, 'active',
				v_reservation_expires_at, v_now
			);
		END LOOP;

		INSERT INTO public.payments (
			order_id, payment_provider, status, amount, currency, created_at
		)
		VALUES (v_order.id, 'local', 'pending', v_total, 'COP', v_now);

		UPDATE public.shipping_quotes
		SET status = 'consumed',
				consumed_order_id = v_order.id,
				consumed_at = v_now
		WHERE id = v_quote.id
			AND status = 'issued'
			AND consumed_order_id IS NULL
			AND expires_at > v_now;

		GET DIAGNOSTICS v_item_count = ROW_COUNT;
		IF v_item_count <> 1 THEN
			RAISE EXCEPTION 'Shipping quote was already consumed'
				USING ERRCODE = '40001';
		END IF;
	END IF;

	SELECT COALESCE(
		pg_catalog.jsonb_agg(
			pg_catalog.jsonb_build_object(
				'id', order_item.id,
				'orderId', order_item.order_id,
				'productId', order_item.product_id,
				'productName', order_item.product_name,
				'sku', order_item.sku,
				'imagePath', order_item.image_path,
				'quantity', order_item.quantity,
				'unitPrice', order_item.unit_price,
				'totalPrice', order_item.total_price,
				'createdAt', order_item.created_at
			)
			ORDER BY order_item.created_at, order_item.id
		),
		'[]'::jsonb
	)
	INTO v_items_json
	FROM public.order_items AS order_item
	WHERE order_item.order_id = v_order.id;

	IF v_existing THEN
		SELECT min(reservation.expires_at)
		INTO v_reservation_expires_at
		FROM public.inventory_reservations AS reservation
		WHERE reservation.order_id = v_order.id
			AND reservation.status = 'active';
	END IF;

	v_result := pg_catalog.jsonb_build_object(
		'id', v_order.id,
		'orderNumber', v_order.order_number,
		'userId', v_order.user_id,
		'email', v_order.email,
		'customerName', v_order.customer_name,
		'phone', v_order.phone,
		'status', v_order.status,
		'paymentStatus', v_order.payment_status,
		'shipmentStatus', v_order.shipment_status,
		'currency', v_order.currency,
		'subtotal', v_order.subtotal,
		'discountAmount', v_order.discount_amount,
		'shippingAmount', v_order.shipping_amount,
		'total', v_order.total,
		'paymentProvider', v_order.payment_provider,
		'shippingProvider', v_order.shipping_provider,
		'shippingMethod', v_order.shipping_method,
		'shippingQuoteId', v_order.shipping_quote_id,
		'shippingQuoteSnapshot', v_order.shipping_quote_snapshot,
		'shippingAddress', v_order.shipping_address,
		'notes', v_order.notes,
		'reservationExpiresAt', v_reservation_expires_at,
		'items', v_items_json,
		'createdAt', v_order.created_at,
		'updatedAt', v_order.updated_at
	);

	RETURN pg_catalog.jsonb_build_object('order', v_result);
END;
$function$;

REVOKE ALL ON FUNCTION public.create_pending_order(uuid, uuid, jsonb)
	FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_pending_order(uuid, uuid, jsonb)
	TO service_role;

COMMIT;


BEGIN;
INSERT INTO supabase_migrations.schema_migrations (version, name, statements)
SELECT '20261025233415', 'production_create_pending_order', ARRAY['BEGIN;

CREATE FUNCTION public.create_pending_order(
	p_user_id uuid,
	p_idempotency_key uuid,
	p_request jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''''
AS $function$
DECLARE
	v_now timestamptz;
	v_address jsonb;
	v_items jsonb;
	v_item jsonb;
	v_product public.products%ROWTYPE;
	v_quote public.shipping_quotes%ROWTYPE;
	v_rate public.shipping_rates%ROWTYPE;
	v_order public.orders%ROWTYPE;
	v_product_snapshot jsonb;
	v_rate_snapshot jsonb;
	v_snapshot_found boolean;
	v_email text;
	v_profile_active boolean;
	v_request_hash text;
	v_order_id uuid;
	v_order_number text;
	v_subtotal numeric := 0;
	v_shipping numeric := 0;
	v_total numeric;
	v_billable_weight numeric;
	v_handling numeric;
	v_item_count integer;
	v_locked_product_count integer;
	v_package_count integer := 0;
	v_total_billable_weight numeric := 0;
	v_other_reserved bigint;
	v_quantity integer;
	v_order_expires_at timestamptz;
	v_reservation_expires_at timestamptz;
	v_existing boolean := false;
	v_items_json jsonb;
	v_result jsonb;
BEGIN
	IF COALESCE(auth.jwt() ->> ''role'', '''') <> ''service_role'' THEN
		RAISE EXCEPTION ''Only the authorized backend may create pending orders''
			USING ERRCODE = ''42501'';
	END IF;

	IF p_user_id IS NULL
		OR p_idempotency_key IS NULL
		OR pg_catalog.substring(p_idempotency_key::text, 15, 1) <> ''4''
		OR pg_catalog.substring(p_idempotency_key::text, 20, 1) NOT IN (''8'', ''9'', ''a'', ''b'') THEN
		RAISE EXCEPTION ''A UUID v4 Idempotency-Key is required''
			USING ERRCODE = ''22023'';
	END IF;

	IF p_request IS NULL
		OR pg_catalog.jsonb_typeof(p_request) IS DISTINCT FROM ''object''
		OR pg_catalog.octet_length(p_request::text) > 16384
		OR NOT (p_request ?& ARRAY[''shippingQuoteId'', ''address'', ''items''])
		OR (p_request - ''shippingQuoteId'' - ''address'' - ''items'' - ''note'') <> ''{}''::jsonb THEN
		RAISE EXCEPTION ''Invalid order request object''
			USING ERRCODE = ''22023'';
	END IF;

	v_address := p_request -> ''address'';
	v_items := p_request -> ''items'';

	IF pg_catalog.jsonb_typeof(v_address) IS DISTINCT FROM ''object''
		OR NOT (v_address ?& ARRAY[
			''recipientName'', ''addressLine1'', ''city'', ''state'',
			''postalCode'', ''country'', ''phone''
		])
		OR (v_address - ''recipientName'' - ''addressLine1'' - ''addressLine2''
			- ''city'' - ''state'' - ''postalCode'' - ''country'' - ''phone'') <> ''{}''::jsonb
		OR v_address ->> ''country'' IS DISTINCT FROM ''CO''
		OR pg_catalog.jsonb_typeof(v_address -> ''recipientName'') IS DISTINCT FROM ''string''
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> ''recipientName'')) NOT BETWEEN 2 AND 120
		OR pg_catalog.jsonb_typeof(v_address -> ''addressLine1'') IS DISTINCT FROM ''string''
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> ''addressLine1'')) NOT BETWEEN 5 AND 180
		OR (v_address ? ''addressLine2'' AND (
			pg_catalog.jsonb_typeof(v_address -> ''addressLine2'') IS DISTINCT FROM ''string''
			OR pg_catalog.length(pg_catalog.btrim(v_address ->> ''addressLine2'')) > 120
		))
		OR pg_catalog.jsonb_typeof(v_address -> ''city'') IS DISTINCT FROM ''string''
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> ''city'')) NOT BETWEEN 2 AND 100
		OR pg_catalog.jsonb_typeof(v_address -> ''state'') IS DISTINCT FROM ''string''
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> ''state'')) NOT BETWEEN 2 AND 100
		OR pg_catalog.jsonb_typeof(v_address -> ''postalCode'') IS DISTINCT FROM ''string''
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> ''postalCode'')) NOT BETWEEN 3 AND 20
		OR pg_catalog.jsonb_typeof(v_address -> ''phone'') IS DISTINCT FROM ''string''
		OR pg_catalog.length(pg_catalog.btrim(v_address ->> ''phone'')) NOT BETWEEN 7 AND 20
		OR (v_address ->> ''phone'') !~ ''^\+?[0-9 ()-]{7,20}$'' THEN
		RAISE EXCEPTION ''Invalid inline shipping address''
			USING ERRCODE = ''22023'';
	END IF;

	IF p_request ? ''note'' AND (
		pg_catalog.jsonb_typeof(p_request -> ''note'') IS DISTINCT FROM ''string''
		OR pg_catalog.length(p_request ->> ''note'') > 500
	) THEN
		RAISE EXCEPTION ''Invalid order note''
			USING ERRCODE = ''22023'';
	END IF;

	IF pg_catalog.jsonb_typeof(v_items) IS DISTINCT FROM ''array''
		OR pg_catalog.jsonb_array_length(v_items) NOT BETWEEN 1 AND 20 THEN
		RAISE EXCEPTION ''Order must contain between 1 and 20 products''
			USING ERRCODE = ''22023'';
	END IF;

	IF EXISTS (
		SELECT 1
		FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
		WHERE pg_catalog.jsonb_typeof(requested.value) IS DISTINCT FROM ''object''
			OR NOT (requested.value ?& ARRAY[''productId'', ''quantity''])
			OR (requested.value - ''productId'' - ''quantity'') <> ''{}''::jsonb
			OR pg_catalog.jsonb_typeof(requested.value -> ''productId'') IS DISTINCT FROM ''string''
			OR (requested.value ->> ''productId'')
				!~* ''^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$''
			OR pg_catalog.jsonb_typeof(requested.value -> ''quantity'') IS DISTINCT FROM ''number''
			OR (requested.value ->> ''quantity'') !~ ''^[1-9][0-9]?$''
			OR (requested.value ->> ''quantity'')::numeric NOT BETWEEN 1 AND 20
	) OR (
		SELECT pg_catalog.count(DISTINCT requested.value ->> ''productId'')
		FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
	) <> pg_catalog.jsonb_array_length(v_items) THEN
		RAISE EXCEPTION ''Invalid or duplicate order products''
			USING ERRCODE = ''22023'';
	END IF;

	IF pg_catalog.jsonb_typeof(p_request -> ''shippingQuoteId'') IS DISTINCT FROM ''string''
		OR (p_request ->> ''shippingQuoteId'')
			!~* ''^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'' THEN
		RAISE EXCEPTION ''A valid shipping quote is required''
			USING ERRCODE = ''22023'';
	END IF;

	SELECT profile.is_active, auth_user.email
	INTO v_profile_active, v_email
	FROM public.profiles AS profile
	JOIN auth.users AS auth_user ON auth_user.id = profile.id
	WHERE profile.id = p_user_id
	FOR SHARE OF profile;

	IF NOT FOUND OR v_profile_active IS NOT TRUE
		OR v_email IS NULL OR pg_catalog.length(pg_catalog.btrim(v_email)) = 0 THEN
		RAISE EXCEPTION ''An active account with an email is required''
			USING ERRCODE = ''42501'';
	END IF;

	v_request_hash := pg_catalog.encode(
		extensions.digest(p_request::text, ''sha256''),
		''hex''
	);

	PERFORM pg_catalog.pg_advisory_xact_lock(
		pg_catalog.hashtextextended(p_idempotency_key::text, 120121)
	);

	SELECT order_row.*
	INTO v_order
	FROM public.orders AS order_row
	WHERE order_row.idempotency_key = p_idempotency_key
	FOR UPDATE;
	v_existing := FOUND;

	IF v_existing THEN
		IF v_order.user_id IS DISTINCT FROM p_user_id
			OR v_order.request_hash IS DISTINCT FROM v_request_hash THEN
			RAISE EXCEPTION ''Idempotency-Key was already used for a different request''
				USING ERRCODE = ''23505'',
							CONSTRAINT = ''orders_idempotency_key_key'';
		END IF;

		SELECT min(reservation.expires_at)
		INTO v_reservation_expires_at
		FROM public.inventory_reservations AS reservation
		WHERE reservation.order_id = v_order.id
			AND reservation.status = ''active'';
	ELSE
		SELECT quote.*
		INTO v_quote
		FROM public.shipping_quotes AS quote
		WHERE quote.id = (p_request ->> ''shippingQuoteId'')::uuid
		FOR UPDATE;

		IF NOT FOUND THEN
			RAISE EXCEPTION ''Shipping quote is unavailable''
				USING ERRCODE = ''22023'';
		END IF;

		SELECT rate.*
		INTO v_rate
		FROM public.shipping_rates AS rate
		WHERE rate.id = v_quote.rate_id
		FOR SHARE;

		IF NOT FOUND THEN
			RAISE EXCEPTION ''Shipping rate is unavailable''
				USING ERRCODE = ''22023'';
		END IF;

		PERFORM product.id
		FROM public.products AS product
		JOIN pg_catalog.jsonb_array_elements(v_items) AS requested(value)
			ON product.id = (requested.value ->> ''productId'')::uuid
		WHERE product.is_active IS TRUE
		ORDER BY product.id
		FOR UPDATE OF product;
		GET DIAGNOSTICS v_locked_product_count = ROW_COUNT;

		v_now := pg_catalog.clock_timestamp();

		IF v_locked_product_count <> pg_catalog.jsonb_array_length(v_items)
			OR v_quote.user_id IS DISTINCT FROM p_user_id
			OR v_quote.carrier <> ''coordinadora''
			OR v_quote.currency <> ''COP''
			OR v_quote.covered IS NOT TRUE
			OR v_quote.status <> ''issued''
			OR v_quote.consumed_order_id IS NOT NULL
			OR v_quote.expires_at <= v_now
			OR v_quote.address_snapshot IS DISTINCT FROM v_address
			OR v_quote.items_snapshot IS DISTINCT FROM v_items
			OR pg_catalog.jsonb_array_length(v_quote.products_snapshot)
				<> pg_catalog.jsonb_array_length(v_items) THEN
			RAISE EXCEPTION ''Shipping quote is expired, incompatible, or unavailable''
				USING ERRCODE = ''22023'';
		END IF;

		IF v_rate.is_active IS NOT TRUE
			OR v_rate.carrier <> ''coordinadora''
			OR v_rate.destination_code IS DISTINCT FROM v_quote.destination_code
			OR v_rate.destination_city IS DISTINCT FROM (v_address ->> ''city'')
			OR v_rate.destination_department IS DISTINCT FROM (v_address ->> ''state'')
			OR (v_now AT TIME ZONE ''America/Bogota'')::date
				NOT BETWEEN v_rate.valid_from AND v_rate.valid_until THEN
			RAISE EXCEPTION ''Shipping rate is no longer valid for this quote''
				USING ERRCODE = ''22023'';
		END IF;

		v_rate_snapshot := pg_catalog.jsonb_build_object(
			''originCode'', v_rate.origin_code,
			''originCity'', v_rate.origin_city,
			''originDepartment'', v_rate.origin_department,
			''destinationCode'', v_rate.destination_code,
			''destinationCity'', v_rate.destination_city,
			''destinationDepartment'', v_rate.destination_department,
			''routeCategory'', v_rate.route_category,
			''minBillableWeightGrams'', v_rate.min_billable_weight_grams,
			''maxBillableWeightGrams'', v_rate.max_billable_weight_grams,
			''baseRateCop'', v_rate.base_rate_cop,
			''handlingType'', v_rate.handling_type,
			''handlingValue'', v_rate.handling_value,
			''handlingBasis'', v_rate.handling_basis,
			''handlingRounding'', v_rate.handling_rounding,
			''estimatedDeliveryBusinessDays'', v_rate.estimated_delivery_business_days,
			''validFrom'', v_rate.valid_from,
			''validUntil'', v_rate.valid_until
		);

		IF v_quote.rate_snapshot IS DISTINCT FROM v_rate_snapshot THEN
			RAISE EXCEPTION ''Shipping rate changed after quote creation''
				USING ERRCODE = ''22023'';
		END IF;

		FOR v_item IN
			SELECT requested.value
			FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
			ORDER BY requested.value ->> ''productId''
		LOOP
			v_quantity := (v_item ->> ''quantity'')::integer;

			SELECT product.*
			INTO v_product
			FROM public.products AS product
			WHERE product.id = (v_item ->> ''productId'')::uuid
				AND product.is_active IS TRUE;

			IF NOT FOUND THEN
				RAISE EXCEPTION ''A requested product is unavailable''
					USING ERRCODE = ''22023'';
			END IF;

			SELECT snapshot.value
			INTO v_product_snapshot
			FROM pg_catalog.jsonb_array_elements(v_quote.products_snapshot) AS snapshot(value)
			WHERE snapshot.value ->> ''productId'' = v_product.id::text;
			v_snapshot_found := FOUND;

			IF NOT v_snapshot_found
				OR v_product.sku IS DISTINCT FROM (v_product_snapshot ->> ''sku'')
				OR v_product.shipping_weight_grams IS DISTINCT FROM
					(v_product_snapshot ->> ''realWeightGrams'')::integer
				OR v_product.shipping_length_cm IS DISTINCT FROM
					(v_product_snapshot ->> ''lengthCm'')::numeric
				OR v_product.shipping_width_cm IS DISTINCT FROM
					(v_product_snapshot ->> ''widthCm'')::numeric
				OR v_product.shipping_height_cm IS DISTINCT FROM
					(v_product_snapshot ->> ''heightCm'')::numeric
				OR v_product.shipping_declared_value_cop IS DISTINCT FROM
					(v_product_snapshot ->> ''declaredValueCop'')::numeric
				OR v_product.shipping_units_per_guide IS DISTINCT FROM
					(v_product_snapshot ->> ''unitsPerGuide'')::integer
				OR v_quantity IS DISTINCT FROM (v_product_snapshot ->> ''quantity'')::integer
				OR v_product.shipping_weight_grams IS NULL
				OR v_product.shipping_length_cm IS NULL
				OR v_product.shipping_width_cm IS NULL
				OR v_product.shipping_height_cm IS NULL
				OR v_product.shipping_declared_value_cop IS NULL
				OR v_product.shipping_units_per_guide IS DISTINCT FROM 1 THEN
				RAISE EXCEPTION ''Product or package changed after quote creation''
					USING ERRCODE = ''22023'';
			END IF;

			v_subtotal := v_subtotal + v_product.price * v_quantity;
			v_billable_weight := greatest(
				v_product.shipping_weight_grams,
				v_product.shipping_length_cm * v_product.shipping_width_cm
					* v_product.shipping_height_cm * 1000 / 2500
			);

			IF v_billable_weight < v_rate.min_billable_weight_grams
				OR v_billable_weight > v_rate.max_billable_weight_grams THEN
				RAISE EXCEPTION ''Product package no longer matches the shipping rate band''
					USING ERRCODE = ''22023'';
			END IF;

			v_handling := CASE
				WHEN v_rate.handling_type = ''percentage''
					AND v_rate.handling_basis = ''declared_value''
					THEN v_product.shipping_declared_value_cop * v_rate.handling_value / 100
				WHEN v_rate.handling_type = ''percentage''
					THEN v_rate.base_rate_cop * v_rate.handling_value / 100
				ELSE v_rate.handling_value
			END;
			v_handling := CASE v_rate.handling_rounding
				WHEN ''nearest_peso'' THEN round(v_handling)
				WHEN ''up_peso'' THEN ceil(v_handling)
				WHEN ''down_peso'' THEN floor(v_handling)
				ELSE v_handling
			END;
			v_shipping := v_shipping + (v_rate.base_rate_cop + v_handling) * v_quantity;
			v_total_billable_weight := v_total_billable_weight + v_billable_weight * v_quantity;
			v_package_count := v_package_count + v_quantity;

			SELECT COALESCE(pg_catalog.sum(reservation.quantity), 0)
			INTO v_other_reserved
			FROM public.inventory_reservations AS reservation
			WHERE reservation.product_id = v_product.id
				AND reservation.status = ''active''
				AND reservation.expires_at > v_now;

			IF v_product.stock - v_other_reserved < v_quantity THEN
				RAISE EXCEPTION ''Insufficient available inventory''
					USING ERRCODE = ''23514'';
			END IF;
		END LOOP;

		IF pg_catalog.abs(v_subtotal - v_quote.subtotal_cop) > 0.000001
			OR pg_catalog.abs(v_shipping - v_quote.amount_cop) > 0.000001
			OR v_package_count IS DISTINCT FROM v_quote.package_count
			OR pg_catalog.abs(v_total_billable_weight - v_quote.billable_weight_grams) > 0.000001 THEN
			RAISE EXCEPTION ''Quote totals no longer match current products and rate''
				USING ERRCODE = ''22023'';
		END IF;

		v_order_id := pg_catalog.gen_random_uuid();
		v_order_number := ''ORD-''
			|| pg_catalog.to_char(v_now AT TIME ZONE ''UTC'', ''YYYYMMDD'')
			|| ''-''
			|| pg_catalog.upper(pg_catalog.replace(v_order_id::text, ''-'', ''''));
		v_order_expires_at := v_now + interval ''24 hours'';
		v_reservation_expires_at := LEAST(
			v_now + interval ''20 minutes'',
			v_order_expires_at,
			v_quote.expires_at
		);
		v_total := v_subtotal + v_quote.amount_cop;
		IF v_total > 9999999999.99 THEN
			RAISE EXCEPTION ''Order total exceeds the supported COP precision''
				USING ERRCODE = ''22023'';
		END IF;

		INSERT INTO public.orders (
			id, order_number, user_id, email, customer_name, phone, status,
			payment_status, shipment_status, expires_at, currency, subtotal,
			discount_amount, shipping_amount, total, payment_provider,
			shipping_provider, shipping_method, shipping_quote_id,
			shipping_quote_snapshot, shipping_address, notes, idempotency_key,
			request_hash, created_at, updated_at
		)
		VALUES (
			v_order_id, v_order_number, p_user_id, v_email,
			v_address ->> ''recipientName'', v_address ->> ''phone'',
			''pending_payment'', ''pending'', ''pending'', v_order_expires_at, ''COP'',
			v_subtotal, 0, v_quote.amount_cop, v_total, ''local'',
			''coordinadora'', ''Coordinadora'', v_quote.id,
			v_quote.quote_snapshot, v_address, NULLIF(p_request ->> ''note'', ''''),
			p_idempotency_key, v_request_hash, v_now, v_now
		)
		RETURNING * INTO v_order;

		FOR v_item IN
			SELECT requested.value
			FROM pg_catalog.jsonb_array_elements(v_items) AS requested(value)
			ORDER BY requested.value ->> ''productId''
		LOOP
			SELECT product.*
			INTO v_product
			FROM public.products AS product
			WHERE product.id = (v_item ->> ''productId'')::uuid;

			v_quantity := (v_item ->> ''quantity'')::integer;

			INSERT INTO public.order_items (
				order_id, product_id, product_name, sku, image_path,
				quantity, unit_price, total_price, created_at
			)
			VALUES (
				v_order.id, v_product.id, v_product.name, v_product.sku,
				v_product.main_image, v_quantity, v_product.price,
				v_product.price * v_quantity, v_now
			);

			INSERT INTO public.inventory_reservations (
				order_id, product_id, quantity, status, expires_at, created_at
			)
			VALUES (
				v_order.id, v_product.id, v_quantity, ''active'',
				v_reservation_expires_at, v_now
			);
		END LOOP;

		INSERT INTO public.payments (
			order_id, payment_provider, status, amount, currency, created_at
		)
		VALUES (v_order.id, ''local'', ''pending'', v_total, ''COP'', v_now);

		UPDATE public.shipping_quotes
		SET status = ''consumed'',
				consumed_order_id = v_order.id,
				consumed_at = v_now
		WHERE id = v_quote.id
			AND status = ''issued''
			AND consumed_order_id IS NULL
			AND expires_at > v_now;

		GET DIAGNOSTICS v_item_count = ROW_COUNT;
		IF v_item_count <> 1 THEN
			RAISE EXCEPTION ''Shipping quote was already consumed''
				USING ERRCODE = ''40001'';
		END IF;
	END IF;

	SELECT COALESCE(
		pg_catalog.jsonb_agg(
			pg_catalog.jsonb_build_object(
				''id'', order_item.id,
				''orderId'', order_item.order_id,
				''productId'', order_item.product_id,
				''productName'', order_item.product_name,
				''sku'', order_item.sku,
				''imagePath'', order_item.image_path,
				''quantity'', order_item.quantity,
				''unitPrice'', order_item.unit_price,
				''totalPrice'', order_item.total_price,
				''createdAt'', order_item.created_at
			)
			ORDER BY order_item.created_at, order_item.id
		),
		''[]''::jsonb
	)
	INTO v_items_json
	FROM public.order_items AS order_item
	WHERE order_item.order_id = v_order.id;

	IF v_existing THEN
		SELECT min(reservation.expires_at)
		INTO v_reservation_expires_at
		FROM public.inventory_reservations AS reservation
		WHERE reservation.order_id = v_order.id
			AND reservation.status = ''active'';
	END IF;

	v_result := pg_catalog.jsonb_build_object(
		''id'', v_order.id,
		''orderNumber'', v_order.order_number,
		''userId'', v_order.user_id,
		''email'', v_order.email,
		''customerName'', v_order.customer_name,
		''phone'', v_order.phone,
		''status'', v_order.status,
		''paymentStatus'', v_order.payment_status,
		''shipmentStatus'', v_order.shipment_status,
		''currency'', v_order.currency,
		''subtotal'', v_order.subtotal,
		''discountAmount'', v_order.discount_amount,
		''shippingAmount'', v_order.shipping_amount,
		''total'', v_order.total,
		''paymentProvider'', v_order.payment_provider,
		''shippingProvider'', v_order.shipping_provider,
		''shippingMethod'', v_order.shipping_method,
		''shippingQuoteId'', v_order.shipping_quote_id,
		''shippingQuoteSnapshot'', v_order.shipping_quote_snapshot,
		''shippingAddress'', v_order.shipping_address,
		''notes'', v_order.notes,
		''reservationExpiresAt'', v_reservation_expires_at,
		''items'', v_items_json,
		''createdAt'', v_order.created_at,
		''updatedAt'', v_order.updated_at
	);

	RETURN pg_catalog.jsonb_build_object(''order'', v_result);
END;
$function$;

REVOKE ALL ON FUNCTION public.create_pending_order(uuid, uuid, jsonb)
	FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_pending_order(uuid, uuid, jsonb)
	TO service_role;

COMMIT;
'::text]
WHERE NOT EXISTS (
  SELECT 1 FROM supabase_migrations.schema_migrations
  WHERE version = '20261025233415'
);
COMMIT;
