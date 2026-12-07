BEGIN;

LOCK TABLE public.orders IN ACCESS EXCLUSIVE MODE;

DO $drop_obsolete_shipping_zero_constraint$
DECLARE
	v_shipping_definition text;
	v_shipping_normalized text;
	v_total_definition text;
	v_total_normalized text;
BEGIN
	SELECT pg_catalog.pg_get_constraintdef(oid)
	INTO v_shipping_definition
	FROM pg_catalog.pg_constraint
	WHERE conrelid = 'public.orders'::regclass
		AND conname = 'orders_shipping_amount_check'
		AND contype = 'c';

	IF v_shipping_definition IS NULL THEN
		RAISE EXCEPTION 'Expected orders_shipping_amount_check to exist';
	END IF;

	v_shipping_normalized := pg_catalog.lower(v_shipping_definition);
	v_shipping_normalized := pg_catalog.replace(v_shipping_normalized, '::numeric', '');
	v_shipping_normalized := pg_catalog.regexp_replace(v_shipping_normalized, '[[:space:]()]', '', 'g');
	v_shipping_normalized := pg_catalog.regexp_replace(v_shipping_normalized, '^check', '');
	IF v_shipping_normalized <> 'shipping_amount=0' THEN
		RAISE EXCEPTION 'orders_shipping_amount_check definition did not match the approved obsolete condition: %',
			v_shipping_definition;
	END IF;

	SELECT pg_catalog.pg_get_constraintdef(oid)
	INTO v_total_definition
	FROM pg_catalog.pg_constraint
	WHERE conrelid = 'public.orders'::regclass
		AND conname = 'orders_total_matches_components_check'
		AND contype = 'c';

	IF v_total_definition IS NULL THEN
		RAISE EXCEPTION 'orders_total_matches_components_check is missing before repair';
	END IF;

	v_total_normalized := pg_catalog.lower(v_total_definition);
	v_total_normalized := pg_catalog.regexp_replace(v_total_normalized, '[[:space:]()]', '', 'g');
	v_total_normalized := pg_catalog.regexp_replace(v_total_normalized, '^check', '');
	IF v_total_normalized <> 'total=subtotal-discount_amount+shipping_amount' THEN
		RAISE EXCEPTION 'orders_total_matches_components_check has an unexpected definition: %',
			v_total_definition;
	END IF;

	ALTER TABLE public.orders DROP CONSTRAINT orders_shipping_amount_check;

	IF EXISTS (
		SELECT 1
		FROM pg_catalog.pg_constraint
		WHERE conrelid = 'public.orders'::regclass
			AND conname = 'orders_shipping_amount_check'
	) THEN
		RAISE EXCEPTION 'orders_shipping_amount_check still exists after repair';
	END IF;

	SELECT pg_catalog.pg_get_constraintdef(oid)
	INTO v_total_definition
	FROM pg_catalog.pg_constraint
	WHERE conrelid = 'public.orders'::regclass
		AND conname = 'orders_total_matches_components_check'
		AND contype = 'c';

	IF v_total_definition IS NULL THEN
		RAISE EXCEPTION 'orders_total_matches_components_check is missing after repair';
	END IF;

	v_total_normalized := pg_catalog.lower(v_total_definition);
	v_total_normalized := pg_catalog.regexp_replace(v_total_normalized, '[[:space:]()]', '', 'g');
	v_total_normalized := pg_catalog.regexp_replace(v_total_normalized, '^check', '');
	IF v_total_normalized <> 'total=subtotal-discount_amount+shipping_amount' THEN
		RAISE EXCEPTION 'orders_total_matches_components_check changed unexpectedly: %',
			v_total_definition;
	END IF;
END;
$drop_obsolete_shipping_zero_constraint$;

COMMIT;
