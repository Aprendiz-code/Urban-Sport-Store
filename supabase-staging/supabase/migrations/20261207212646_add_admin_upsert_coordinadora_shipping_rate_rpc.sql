BEGIN;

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
	v_actor_role text;
	v_rate public.shipping_rates%ROWTYPE;
	v_before jsonb;
	v_action text;
	v_valid_from date;
	v_valid_until date;
	v_min_weight integer;
	v_max_weight integer;
	v_handling_value numeric;
	v_base_rate numeric;
	v_delivery_days integer;
	v_same_key public.shipping_rates%ROWTYPE;
BEGIN
	IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
		RAISE EXCEPTION 'Only the authorized backend may manage shipping rates'
			USING ERRCODE = '42501';
	END IF;

	IF p_actor_id IS NULL OR p_rate IS NULL
		 OR pg_catalog.jsonb_typeof(p_rate) IS DISTINCT FROM 'object'
		 OR pg_catalog.pg_column_size(p_rate) > 8192
		 OR NOT (p_rate ?& ARRAY[
			 'carrier', 'origin_code', 'origin_city', 'origin_department',
			 'destination_code', 'destination_city', 'destination_department',
			 'route_category', 'min_billable_weight_grams', 'max_billable_weight_grams',
			 'base_rate_cop', 'handling_type', 'handling_value', 'handling_basis',
			 'handling_rounding', 'tax_status', 'estimated_delivery_business_days',
			 'valid_from', 'valid_until', 'is_active'
		 ])
		 OR p_rate - ARRAY[
			 'carrier', 'origin_code', 'origin_city', 'origin_department',
			 'destination_code', 'destination_city', 'destination_department',
			 'route_category', 'min_billable_weight_grams', 'max_billable_weight_grams',
			 'base_rate_cop', 'handling_type', 'handling_value', 'handling_basis',
			 'handling_rounding', 'tax_status', 'estimated_delivery_business_days',
			 'valid_from', 'valid_until', 'is_active'
		 ] <> '{}'::jsonb THEN
		RAISE EXCEPTION 'Invalid Coordinadora shipping rate object'
			USING ERRCODE = '22023';
	END IF;

	IF pg_catalog.jsonb_typeof(p_rate -> 'carrier') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'carrier' IS DISTINCT FROM 'coordinadora'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'origin_code') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'origin_code' !~ '^[0-9]{8}$'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'destination_code') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'destination_code' !~ '^[0-9]{8}$'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'origin_city') IS DISTINCT FROM 'string'
		 OR pg_catalog.length(pg_catalog.btrim(p_rate ->> 'origin_city')) NOT BETWEEN 1 AND 100
		 OR pg_catalog.jsonb_typeof(p_rate -> 'origin_department') IS DISTINCT FROM 'string'
		 OR pg_catalog.length(pg_catalog.btrim(p_rate ->> 'origin_department')) NOT BETWEEN 1 AND 100
		 OR pg_catalog.jsonb_typeof(p_rate -> 'destination_city') IS DISTINCT FROM 'string'
		 OR pg_catalog.length(pg_catalog.btrim(p_rate ->> 'destination_city')) NOT BETWEEN 1 AND 100
		 OR pg_catalog.jsonb_typeof(p_rate -> 'destination_department') IS DISTINCT FROM 'string'
		 OR pg_catalog.length(pg_catalog.btrim(p_rate ->> 'destination_department')) NOT BETWEEN 1 AND 100
		 OR pg_catalog.jsonb_typeof(p_rate -> 'route_category') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'route_category' NOT IN ('Local', 'Regional', 'Nacional', 'Zonal', 'Otros', 'Destinos especiales')
		 OR pg_catalog.jsonb_typeof(p_rate -> 'handling_type') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'handling_type' NOT IN ('percentage', 'fixed')
		 OR pg_catalog.jsonb_typeof(p_rate -> 'handling_basis') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'handling_basis' NOT IN ('declared_value', 'per_guide')
		 OR pg_catalog.jsonb_typeof(p_rate -> 'handling_rounding') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'handling_rounding' NOT IN ('exact', 'nearest_peso', 'up_peso', 'down_peso')
		 OR pg_catalog.jsonb_typeof(p_rate -> 'tax_status') IS DISTINCT FROM 'string'
		 OR p_rate ->> 'tax_status' NOT IN ('included', 'excluded', 'unspecified')
		 OR pg_catalog.jsonb_typeof(p_rate -> 'min_billable_weight_grams') IS DISTINCT FROM 'number'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'max_billable_weight_grams') IS DISTINCT FROM 'number'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'base_rate_cop') IS DISTINCT FROM 'number'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'handling_value') IS DISTINCT FROM 'number'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'estimated_delivery_business_days') IS DISTINCT FROM 'number'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'valid_from') IS DISTINCT FROM 'string'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'valid_until') IS DISTINCT FROM 'string'
		 OR pg_catalog.jsonb_typeof(p_rate -> 'is_active') IS DISTINCT FROM 'boolean' THEN
		RAISE EXCEPTION 'Invalid Coordinadora shipping rate fields'
			USING ERRCODE = '22023';
	END IF;

	BEGIN
		v_valid_from := (p_rate ->> 'valid_from')::date;
		v_valid_until := (p_rate ->> 'valid_until')::date;
		v_min_weight := (p_rate ->> 'min_billable_weight_grams')::integer;
		v_max_weight := (p_rate ->> 'max_billable_weight_grams')::integer;
		v_base_rate := (p_rate ->> 'base_rate_cop')::numeric;
		v_handling_value := (p_rate ->> 'handling_value')::numeric;
		v_delivery_days := (p_rate ->> 'estimated_delivery_business_days')::integer;
	EXCEPTION WHEN OTHERS THEN
		RAISE EXCEPTION 'Invalid Coordinadora shipping rate numeric/date value'
			USING ERRCODE = '22023';
	END;

	IF v_min_weight <= 0 OR v_max_weight < v_min_weight
		 OR v_base_rate <= 0 OR v_handling_value < 0 OR v_delivery_days <= 0
		 OR v_valid_until < v_valid_from
		 OR v_base_rate > 9999999999.99
		 OR v_handling_value > 9999.9999 THEN
		RAISE EXCEPTION 'Coordinadora shipping rate values are outside allowed bounds'
			USING ERRCODE = '22023';
	END IF;

	SELECT profile.role
	INTO v_actor_role
	FROM public.profiles AS profile
	WHERE profile.id = p_actor_id
		AND profile.is_active IS TRUE;

	IF NOT FOUND OR v_actor_role NOT IN ('ADMIN', 'OWNER') THEN
		RAISE EXCEPTION 'Only an active administrator may manage shipping rates'
			USING ERRCODE = '42501';
	END IF;

	PERFORM pg_catalog.pg_advisory_xact_lock(
		pg_catalog.hashtextextended(
			pg_catalog.jsonb_build_array(
				p_rate ->> 'carrier', p_rate ->> 'origin_code', p_rate ->> 'destination_code',
				v_min_weight, v_max_weight, v_valid_from, v_valid_until
			)::text,
			120121
		)
	);

	IF p_rate_id IS NULL THEN
		SELECT rate.*
		INTO v_same_key
		FROM public.shipping_rates AS rate
		WHERE rate.carrier = p_rate ->> 'carrier'
			AND rate.origin_code = p_rate ->> 'origin_code'
			AND rate.destination_code = p_rate ->> 'destination_code'
			AND rate.min_billable_weight_grams = v_min_weight
			AND rate.max_billable_weight_grams = v_max_weight
			AND rate.valid_from = v_valid_from
			AND rate.valid_until = v_valid_until
		FOR UPDATE;

		IF FOUND THEN
			IF v_same_key.origin_city = p_rate ->> 'origin_city'
				 AND v_same_key.origin_department = p_rate ->> 'origin_department'
				 AND v_same_key.destination_city = p_rate ->> 'destination_city'
				 AND v_same_key.destination_department = p_rate ->> 'destination_department'
				 AND v_same_key.route_category = p_rate ->> 'route_category'
				 AND v_same_key.base_rate_cop = v_base_rate
				 AND v_same_key.handling_type = p_rate ->> 'handling_type'
				 AND v_same_key.handling_value = v_handling_value
				 AND v_same_key.handling_basis = p_rate ->> 'handling_basis'
				 AND v_same_key.handling_rounding = p_rate ->> 'handling_rounding'
				 AND v_same_key.tax_status = p_rate ->> 'tax_status'
				 AND v_same_key.estimated_delivery_business_days = v_delivery_days
				 AND v_same_key.is_active = (p_rate ->> 'is_active')::boolean THEN
				RETURN pg_catalog.jsonb_build_object('rate', pg_catalog.to_jsonb(v_same_key));
			END IF;

			RAISE EXCEPTION 'A rate already exists for this route, weight band and validity period'
				USING ERRCODE = '23505';
		END IF;

		v_action := 'created';
		INSERT INTO public.shipping_rates (
			carrier, origin_code, origin_city, origin_department,
			destination_code, destination_city, destination_department, route_category,
			min_billable_weight_grams, max_billable_weight_grams, base_rate_cop,
			handling_type, handling_value, handling_basis, handling_rounding, tax_status,
			estimated_delivery_business_days, valid_from, valid_until, is_active,
			created_by, updated_by
		) VALUES (
			p_rate ->> 'carrier', p_rate ->> 'origin_code', pg_catalog.btrim(p_rate ->> 'origin_city'),
			pg_catalog.btrim(p_rate ->> 'origin_department'), p_rate ->> 'destination_code',
			pg_catalog.btrim(p_rate ->> 'destination_city'), pg_catalog.btrim(p_rate ->> 'destination_department'),
			p_rate ->> 'route_category', v_min_weight, v_max_weight, v_base_rate,
			p_rate ->> 'handling_type', v_handling_value, p_rate ->> 'handling_basis',
			p_rate ->> 'handling_rounding', p_rate ->> 'tax_status', v_delivery_days,
			v_valid_from, v_valid_until, (p_rate ->> 'is_active')::boolean, p_actor_id, p_actor_id
		) RETURNING * INTO v_rate;
	ELSE
		SELECT rate.*
		INTO v_rate
		FROM public.shipping_rates AS rate
		WHERE rate.id = p_rate_id
			AND rate.carrier = 'coordinadora'
		FOR UPDATE;

		IF NOT FOUND THEN
			RETURN pg_catalog.jsonb_build_object('rate', NULL);
		END IF;

		v_before := pg_catalog.to_jsonb(v_rate);
		v_action := 'updated';
		UPDATE public.shipping_rates AS rate
		SET origin_code = p_rate ->> 'origin_code',
				origin_city = pg_catalog.btrim(p_rate ->> 'origin_city'),
				origin_department = pg_catalog.btrim(p_rate ->> 'origin_department'),
				destination_code = p_rate ->> 'destination_code',
				destination_city = pg_catalog.btrim(p_rate ->> 'destination_city'),
				destination_department = pg_catalog.btrim(p_rate ->> 'destination_department'),
				route_category = p_rate ->> 'route_category',
				min_billable_weight_grams = v_min_weight,
				max_billable_weight_grams = v_max_weight,
				base_rate_cop = v_base_rate,
				handling_type = p_rate ->> 'handling_type',
				handling_value = v_handling_value,
				handling_basis = p_rate ->> 'handling_basis',
				handling_rounding = p_rate ->> 'handling_rounding',
				tax_status = p_rate ->> 'tax_status',
				estimated_delivery_business_days = v_delivery_days,
				valid_from = v_valid_from,
				valid_until = v_valid_until,
				is_active = (p_rate ->> 'is_active')::boolean,
				updated_by = p_actor_id,
				updated_at = pg_catalog.clock_timestamp()
		WHERE rate.id = p_rate_id
		RETURNING rate.* INTO v_rate;
	END IF;

	INSERT INTO public.shipping_rate_audit (
		rate_id, actor_id, action, before_snapshot, after_snapshot
	) VALUES (
		v_rate.id, p_actor_id, v_action, v_before, pg_catalog.to_jsonb(v_rate)
	);

	RETURN pg_catalog.jsonb_build_object('rate', pg_catalog.to_jsonb(v_rate));
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)
	FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb)
	TO service_role;

COMMENT ON FUNCTION public.admin_upsert_coordinadora_shipping_rate(uuid, uuid, jsonb) IS
	'Allows an active ADMIN profile to manage Coordinadora rates only through the trusted backend; writes an audit snapshot in the same transaction.';

COMMIT;
