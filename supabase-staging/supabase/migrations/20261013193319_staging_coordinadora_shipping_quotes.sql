BEGIN;

ALTER TABLE public.products
	ADD COLUMN shipping_weight_grams integer CHECK (shipping_weight_grams IS NULL OR shipping_weight_grams > 0),
	ADD COLUMN shipping_length_cm numeric(8, 2) CHECK (shipping_length_cm IS NULL OR shipping_length_cm > 0),
	ADD COLUMN shipping_width_cm numeric(8, 2) CHECK (shipping_width_cm IS NULL OR shipping_width_cm > 0),
	ADD COLUMN shipping_height_cm numeric(8, 2) CHECK (shipping_height_cm IS NULL OR shipping_height_cm > 0),
	ADD COLUMN shipping_declared_value_cop numeric(12, 2) CHECK (shipping_declared_value_cop IS NULL OR shipping_declared_value_cop > 0),
	ADD COLUMN shipping_units_per_guide integer CHECK (shipping_units_per_guide IS NULL OR shipping_units_per_guide = 1);

CREATE TABLE public.shipping_rates (
	id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
	carrier text NOT NULL CHECK (carrier = 'coordinadora'),
	origin_code text NOT NULL CHECK (origin_code ~ '^[0-9]{8}$'),
	origin_city text NOT NULL,
	origin_department text NOT NULL,
	destination_code text NOT NULL CHECK (destination_code ~ '^[0-9]{8}$'),
	destination_city text NOT NULL,
	destination_department text NOT NULL,
	route_category text NOT NULL CHECK (route_category IN (
		'Local', 'Regional', 'Nacional', 'Zonal', 'Otros', 'Destinos especiales'
	)),
	min_billable_weight_grams integer NOT NULL CHECK (min_billable_weight_grams > 0),
	max_billable_weight_grams integer NOT NULL CHECK (max_billable_weight_grams >= min_billable_weight_grams),
	base_rate_cop numeric(12, 2) NOT NULL CHECK (base_rate_cop > 0),
	handling_type text NOT NULL CHECK (handling_type IN ('percentage', 'fixed')),
	handling_value numeric(8, 4) NOT NULL CHECK (handling_value >= 0),
	handling_basis text NOT NULL CHECK (handling_basis IN ('declared_value', 'per_guide')),
	handling_rounding text NOT NULL CHECK (handling_rounding IN ('exact', 'nearest_peso', 'up_peso', 'down_peso')),
	tax_status text NOT NULL DEFAULT 'unspecified' CHECK (tax_status IN ('included', 'excluded', 'unspecified')),
	estimated_delivery_business_days integer NOT NULL CHECK (estimated_delivery_business_days > 0),
	valid_from date NOT NULL,
	valid_until date NOT NULL CHECK (valid_until >= valid_from),
	is_active boolean NOT NULL DEFAULT false,
	created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
	updated_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
	created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
	updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
	CONSTRAINT shipping_rates_route_weight_vigency_key UNIQUE (
		carrier, origin_code, destination_code, min_billable_weight_grams,
		max_billable_weight_grams, valid_from, valid_until
	)
);

CREATE INDEX shipping_rates_active_destination_idx
	ON public.shipping_rates (carrier, destination_code, valid_from, valid_until)
	WHERE is_active;

CREATE TABLE public.shipping_rate_audit (
	id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
	rate_id uuid NOT NULL REFERENCES public.shipping_rates(id) ON DELETE RESTRICT,
	actor_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
	action text NOT NULL CHECK (action IN ('created', 'updated', 'seeded')),
	before_snapshot jsonb,
	after_snapshot jsonb NOT NULL CHECK (jsonb_typeof(after_snapshot) = 'object'),
	created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
	CHECK (
		(action = 'created' AND actor_id IS NOT NULL AND before_snapshot IS NULL)
		OR (action = 'updated' AND actor_id IS NOT NULL AND before_snapshot IS NOT NULL)
		OR (action = 'seeded' AND actor_id IS NULL AND before_snapshot IS NULL)
	)
);

CREATE INDEX shipping_rate_audit_rate_created_idx
	ON public.shipping_rate_audit (rate_id, created_at DESC);

CREATE TABLE public.shipping_quotes (
	id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
	user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
	carrier text NOT NULL CHECK (carrier = 'coordinadora'),
	currency text NOT NULL CHECK (currency = 'COP'),
	amount_cop numeric(12, 2) NOT NULL CHECK (amount_cop > 0),
	covered boolean NOT NULL CHECK (covered IS TRUE),
	estimated_delivery_business_days integer NOT NULL CHECK (estimated_delivery_business_days > 0),
	billable_weight_grams numeric(12, 2) NOT NULL CHECK (billable_weight_grams > 0),
	package_count integer NOT NULL CHECK (package_count > 0),
	origin_code text NOT NULL CHECK (origin_code ~ '^[0-9]{8}$'),
	destination_code text NOT NULL CHECK (destination_code ~ '^[0-9]{8}$'),
	address_snapshot jsonb NOT NULL CHECK (jsonb_typeof(address_snapshot) = 'object'),
	items_snapshot jsonb NOT NULL CHECK (jsonb_typeof(items_snapshot) = 'array'),
	products_snapshot jsonb NOT NULL CHECK (jsonb_typeof(products_snapshot) = 'array'),
	subtotal_cop numeric(12, 2) NOT NULL CHECK (subtotal_cop >= 0),
	rate_id uuid NOT NULL REFERENCES public.shipping_rates(id) ON DELETE RESTRICT,
	rate_snapshot jsonb NOT NULL CHECK (jsonb_typeof(rate_snapshot) = 'object'),
	quote_snapshot jsonb NOT NULL CHECK (jsonb_typeof(quote_snapshot) = 'object'),
	expires_at timestamptz NOT NULL,
	status text NOT NULL DEFAULT 'issued' CHECK (status IN ('issued', 'consumed', 'expired')),
	consumed_order_id uuid UNIQUE,
	consumed_at timestamptz,
	created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
	CHECK (
		(status = 'consumed' AND consumed_order_id IS NOT NULL AND consumed_at IS NOT NULL)
		OR (status <> 'consumed' AND consumed_order_id IS NULL AND consumed_at IS NULL)
	)
);

CREATE INDEX shipping_quotes_user_created_idx ON public.shipping_quotes (user_id, created_at DESC);
CREATE INDEX shipping_quotes_issued_expiry_idx ON public.shipping_quotes (expires_at) WHERE status = 'issued';

ALTER TABLE public.orders
	ADD COLUMN shipping_provider text CHECK (shipping_provider IS NULL OR shipping_provider = 'coordinadora'),
	ADD COLUMN shipping_quote_id uuid UNIQUE REFERENCES public.shipping_quotes(id) ON DELETE RESTRICT,
	ADD COLUMN shipping_quote_snapshot jsonb CHECK (
		shipping_quote_snapshot IS NULL OR jsonb_typeof(shipping_quote_snapshot) = 'object'
	);

ALTER TABLE public.shipping_quotes
	ADD CONSTRAINT shipping_quotes_consumed_order_id_fkey
	FOREIGN KEY (consumed_order_id) REFERENCES public.orders(id) ON DELETE RESTRICT;

DO $drop_legacy_shipping_checks$
DECLARE
	constraint_row record;
BEGIN
	FOR constraint_row IN
		SELECT conname, pg_catalog.pg_get_constraintdef(oid) AS definition
		FROM pg_catalog.pg_constraint
		WHERE conrelid = 'public.orders'::regclass
			AND contype = 'c'
	LOOP
		IF constraint_row.definition ~* 'shipping_amount\s*=\s*0'
			OR constraint_row.definition ~* 'total\s*=\s*subtotal\)' THEN
			EXECUTE pg_catalog.format('ALTER TABLE public.orders DROP CONSTRAINT %I', constraint_row.conname);
		END IF;
	END LOOP;
END;
$drop_legacy_shipping_checks$;

ALTER TABLE public.orders
	ADD CONSTRAINT orders_shipping_amount_nonnegative_check CHECK (shipping_amount >= 0),
	ADD CONSTRAINT orders_total_matches_components_check
		CHECK (total = subtotal - discount_amount + shipping_amount);

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shipping_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shipping_rate_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shipping_quotes ENABLE ROW LEVEL SECURITY;

CREATE POLICY shipping_quotes_select_own
ON public.shipping_quotes FOR SELECT TO authenticated
USING ((SELECT auth.uid()) = user_id);

REVOKE ALL PRIVILEGES ON TABLE public.shipping_rates, public.shipping_rate_audit, public.shipping_quotes
	FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.shipping_rates TO service_role;
GRANT SELECT, INSERT ON TABLE public.shipping_quotes TO service_role;
GRANT SELECT ON TABLE public.shipping_quotes TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_upsert_coordinadora_shipping_rate(
	p_actor_id uuid,
	p_rate_id uuid,
	p_rate jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
	v_rate public.shipping_rates%ROWTYPE;
	v_before jsonb;
	v_action text;
	v_actor_role text;
BEGIN
	IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
		RAISE EXCEPTION 'Only the authorized backend may manage shipping rates'
			USING ERRCODE = '42501';
	END IF;

	SELECT profile.role
	INTO v_actor_role
	FROM public.profiles AS profile
	WHERE profile.id = p_actor_id
		AND profile.is_active IS TRUE;
	IF NOT FOUND OR v_actor_role <> 'OWNER' THEN
		RAISE EXCEPTION 'Only an active store owner may manage shipping rates'
			USING ERRCODE = '42501';
	END IF;

	IF p_rate IS NULL
		OR jsonb_typeof(p_rate) IS DISTINCT FROM 'object'
		OR p_rate ->> 'carrier' IS DISTINCT FROM 'coordinadora'
		OR (p_rate ->> 'origin_code') !~ '^[0-9]{8}$'
		OR (p_rate ->> 'destination_code') !~ '^[0-9]{8}$'
		OR (p_rate ->> 'route_category') NOT IN ('Local', 'Regional', 'Nacional', 'Zonal', 'Otros', 'Destinos especiales')
		OR (p_rate ->> 'handling_type') NOT IN ('percentage', 'fixed')
		OR (p_rate ->> 'handling_basis') NOT IN ('declared_value', 'per_guide')
		OR (p_rate ->> 'handling_rounding') NOT IN ('exact', 'nearest_peso', 'up_peso', 'down_peso')
		OR (p_rate ->> 'tax_status') NOT IN ('included', 'excluded', 'unspecified') THEN
		RAISE EXCEPTION 'Invalid Coordinadora shipping rate'
			USING ERRCODE = '22023';
	END IF;

	IF p_rate_id IS NULL THEN
		v_action := 'created';
		INSERT INTO public.shipping_rates (
			carrier, origin_code, origin_city, origin_department,
			destination_code, destination_city, destination_department, route_category,
			min_billable_weight_grams, max_billable_weight_grams, base_rate_cop,
			handling_type, handling_value, handling_basis, handling_rounding, tax_status,
			estimated_delivery_business_days, valid_from, valid_until, is_active,
			created_by, updated_by
		)
		VALUES (
			p_rate ->> 'carrier', p_rate ->> 'origin_code', p_rate ->> 'origin_city', p_rate ->> 'origin_department',
			p_rate ->> 'destination_code', p_rate ->> 'destination_city', p_rate ->> 'destination_department', p_rate ->> 'route_category',
			(p_rate ->> 'min_billable_weight_grams')::integer, (p_rate ->> 'max_billable_weight_grams')::integer,
			(p_rate ->> 'base_rate_cop')::numeric, p_rate ->> 'handling_type', (p_rate ->> 'handling_value')::numeric,
			p_rate ->> 'handling_basis', p_rate ->> 'handling_rounding', p_rate ->> 'tax_status',
			(p_rate ->> 'estimated_delivery_business_days')::integer, (p_rate ->> 'valid_from')::date,
			(p_rate ->> 'valid_until')::date, (p_rate ->> 'is_active')::boolean, p_actor_id, p_actor_id
		) RETURNING * INTO v_rate;
	ELSE
		SELECT rate.* INTO v_rate
		FROM public.shipping_rates AS rate
		WHERE rate.id = p_rate_id
			AND rate.carrier = 'coordinadora'
		FOR UPDATE;
		IF NOT FOUND THEN
			RETURN jsonb_build_object('rate', NULL);
		END IF;
		v_before := to_jsonb(v_rate);
		v_action := 'updated';
		UPDATE public.shipping_rates
		SET origin_code = p_rate ->> 'origin_code',
				origin_city = p_rate ->> 'origin_city',
				origin_department = p_rate ->> 'origin_department',
				destination_code = p_rate ->> 'destination_code',
				destination_city = p_rate ->> 'destination_city',
				destination_department = p_rate ->> 'destination_department',
				route_category = p_rate ->> 'route_category',
				min_billable_weight_grams = (p_rate ->> 'min_billable_weight_grams')::integer,
				max_billable_weight_grams = (p_rate ->> 'max_billable_weight_grams')::integer,
				base_rate_cop = (p_rate ->> 'base_rate_cop')::numeric,
				handling_type = p_rate ->> 'handling_type',
				handling_value = (p_rate ->> 'handling_value')::numeric,
				handling_basis = p_rate ->> 'handling_basis',
				handling_rounding = p_rate ->> 'handling_rounding',
				tax_status = p_rate ->> 'tax_status',
				estimated_delivery_business_days = (p_rate ->> 'estimated_delivery_business_days')::integer,
				valid_from = (p_rate ->> 'valid_from')::date,
				valid_until = (p_rate ->> 'valid_until')::date,
				is_active = (p_rate ->> 'is_active')::boolean,
				updated_by = p_actor_id,
				updated_at = pg_catalog.clock_timestamp()
		WHERE id = p_rate_id
		RETURNING * INTO v_rate;
	END IF;

	INSERT INTO public.shipping_rate_audit (rate_id, actor_id, action, before_snapshot, after_snapshot)
	VALUES (v_rate.id, p_actor_id, v_action, v_before, to_jsonb(v_rate));

	RETURN jsonb_build_object('rate', to_jsonb(v_rate));
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)
	FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)
	TO service_role;

ALTER FUNCTION public.create_pending_order(uuid, uuid, jsonb)
	RENAME TO create_pending_order_without_shipping;
REVOKE ALL ON FUNCTION public.create_pending_order_without_shipping(uuid, uuid, jsonb)
	FROM PUBLIC, anon, authenticated, service_role;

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
	v_quote public.shipping_quotes%ROWTYPE;
	v_result jsonb;
	v_order_id uuid;
	v_subtotal numeric(12, 2);
	v_total numeric(12, 2);
	v_updated_count integer;
BEGIN
	IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
		RAISE EXCEPTION 'Only the authorized backend may create pending orders'
			USING ERRCODE = '42501';
	END IF;

	IF p_request IS NULL
		OR jsonb_typeof(p_request) IS DISTINCT FROM 'object'
		OR NOT (p_request ? 'shippingQuoteId')
		OR (p_request - 'shippingQuoteId' - 'address' - 'items' - 'note') <> '{}'::jsonb
		OR jsonb_typeof(p_request -> 'shippingQuoteId') IS DISTINCT FROM 'string'
		OR (p_request ->> 'shippingQuoteId') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN
		RAISE EXCEPTION 'A valid shipping quote is required'
			USING ERRCODE = '22023';
	END IF;

	SELECT quote.*
	INTO v_quote
	FROM public.shipping_quotes AS quote
	WHERE quote.id = (p_request ->> 'shippingQuoteId')::uuid
	FOR UPDATE;

	IF NOT FOUND
		OR v_quote.user_id <> p_user_id
		OR v_quote.carrier <> 'coordinadora'
		OR v_quote.currency <> 'COP'
		OR v_quote.covered IS NOT TRUE
		OR v_quote.status <> 'issued'
		OR v_quote.expires_at <= pg_catalog.clock_timestamp()
		OR v_quote.address_snapshot IS DISTINCT FROM (p_request -> 'address')
		OR v_quote.items_snapshot IS DISTINCT FROM (p_request -> 'items') THEN
		RAISE EXCEPTION 'Shipping quote is expired, incompatible, or unavailable'
			USING ERRCODE = '22023';
	END IF;

	PERFORM product.id
	FROM public.products AS product
	JOIN jsonb_array_elements(p_request -> 'items') AS requested_item(value)
		ON product.id = (requested_item.value ->> 'productId')::uuid
	ORDER BY product.id
	FOR UPDATE OF product;

	IF EXISTS (
		SELECT 1
		FROM jsonb_array_elements(v_quote.products_snapshot) AS quoted_product(value)
		LEFT JOIN public.products AS product
			ON product.id = (quoted_product.value ->> 'productId')::uuid
		WHERE product.id IS NULL
			OR product.is_active IS NOT TRUE
			OR product.sku IS DISTINCT FROM (quoted_product.value ->> 'sku')
			OR product.shipping_weight_grams IS DISTINCT FROM (quoted_product.value ->> 'realWeightGrams')::integer
			OR product.shipping_length_cm IS DISTINCT FROM (quoted_product.value ->> 'lengthCm')::numeric
			OR product.shipping_width_cm IS DISTINCT FROM (quoted_product.value ->> 'widthCm')::numeric
			OR product.shipping_height_cm IS DISTINCT FROM (quoted_product.value ->> 'heightCm')::numeric
			OR product.shipping_declared_value_cop IS DISTINCT FROM (quoted_product.value ->> 'declaredValueCop')::numeric
			OR product.shipping_units_per_guide IS DISTINCT FROM (quoted_product.value ->> 'unitsPerGuide')::integer
			OR (quoted_product.value ->> 'quantity')::integer IS DISTINCT FROM (
				SELECT (requested_item.value ->> 'quantity')::integer
				FROM jsonb_array_elements(p_request -> 'items') AS requested_item(value)
				WHERE (requested_item.value ->> 'productId') = (quoted_product.value ->> 'productId')
			)
	) OR (
		SELECT count(*)
		FROM jsonb_array_elements(v_quote.products_snapshot)
	) <> jsonb_array_length(p_request -> 'items') THEN
		RAISE EXCEPTION 'Product shipping data changed after quote; request a new quote'
			USING ERRCODE = '22023';
	END IF;

	v_result := public.create_pending_order_without_shipping(
		p_user_id,
		p_idempotency_key,
		p_request - 'shippingQuoteId'
	);
	v_order_id := (v_result #>> '{order,id}')::uuid;
	v_subtotal := (v_result #>> '{order,subtotal}')::numeric(12, 2);
	IF v_order_id IS NULL OR v_subtotal IS DISTINCT FROM v_quote.subtotal_cop THEN
		RAISE EXCEPTION 'Product prices changed after shipping quote; request a new quote'
			USING ERRCODE = '22023';
	END IF;

	v_total := v_subtotal + v_quote.amount_cop;
	UPDATE public.orders
	SET shipping_amount = v_quote.amount_cop,
			total = v_total,
			shipping_provider = 'coordinadora',
			shipping_quote_id = v_quote.id,
			shipping_quote_snapshot = v_quote.quote_snapshot,
			updated_at = pg_catalog.clock_timestamp()
	WHERE id = v_order_id
		AND status = 'pending_payment';
	GET DIAGNOSTICS v_updated_count = ROW_COUNT;
	IF v_updated_count <> 1 THEN
		RAISE EXCEPTION 'Pending order could not be finalized with shipping'
			USING ERRCODE = '55000';
	END IF;

	UPDATE public.payments
	SET amount = v_total
	WHERE order_id = v_order_id
		AND currency = 'COP'
		AND status = 'pending';
	GET DIAGNOSTICS v_updated_count = ROW_COUNT;
	IF v_updated_count <> 1 THEN
		RAISE EXCEPTION 'Pending payment could not be synchronized with the final order total'
			USING ERRCODE = '55000';
	END IF;

	UPDATE public.shipping_quotes
	SET status = 'consumed',
			consumed_order_id = v_order_id,
			consumed_at = pg_catalog.clock_timestamp()
	WHERE id = v_quote.id
		AND status = 'issued';
	GET DIAGNOSTICS v_updated_count = ROW_COUNT;
	IF v_updated_count <> 1 THEN
		RAISE EXCEPTION 'Shipping quote was already consumed'
			USING ERRCODE = '55000';
	END IF;

	v_result := pg_catalog.jsonb_set(v_result, '{order,shippingAmount}', pg_catalog.to_jsonb(v_quote.amount_cop), true);
	v_result := pg_catalog.jsonb_set(v_result, '{order,total}', pg_catalog.to_jsonb(v_total), true);
	v_result := pg_catalog.jsonb_set(v_result, '{order,shippingProvider}', '"coordinadora"'::jsonb, true);
	v_result := pg_catalog.jsonb_set(v_result, '{order,shippingMethod}', '"Coordinadora"'::jsonb, true);
	v_result := pg_catalog.jsonb_set(v_result, '{order,shippingQuoteId}', pg_catalog.to_jsonb(v_quote.id), true);
	v_result := pg_catalog.jsonb_set(v_result, '{order,shippingQuoteSnapshot}', v_quote.quote_snapshot, true);
	RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_pending_order(uuid, uuid, jsonb)
	FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_pending_order(uuid, uuid, jsonb)
	TO service_role;

UPDATE public.products
SET shipping_weight_grams = 1000,
	shipping_length_cm = 20,
	shipping_width_cm = 20,
	shipping_height_cm = 10,
	shipping_declared_value_cop = 1000,
	shipping_units_per_guide = 1
WHERE sku = 'STAGING-SYNTH-001';

WITH initial_rate AS (
	INSERT INTO public.shipping_rates (
	carrier, origin_code, origin_city, origin_department,
	destination_code, destination_city, destination_department, route_category,
	min_billable_weight_grams, max_billable_weight_grams, base_rate_cop,
	handling_type, handling_value, handling_basis, handling_rounding, tax_status,
	estimated_delivery_business_days, valid_from, valid_until, is_active
	)
	VALUES (
	'coordinadora', '11001000', 'Bogotá', 'Cundinamarca',
	'11001000', 'Bogotá', 'Cundinamarca', 'Local',
	1000, 2000, 9000,
	'percentage', 1, 'declared_value', 'exact', 'unspecified',
	1, DATE '2026-10-13', DATE '2026-12-31', true
	)
		RETURNING *
)
INSERT INTO public.shipping_rate_audit (rate_id, actor_id, action, before_snapshot, after_snapshot)
SELECT initial_rate.id, NULL, 'seeded', NULL, pg_catalog.to_jsonb(initial_rate)
FROM initial_rate;

COMMIT;
