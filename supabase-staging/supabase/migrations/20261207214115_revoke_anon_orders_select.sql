BEGIN;

REVOKE SELECT ON TABLE public.orders FROM PUBLIC, anon;

DO $revoke_order_column_select$
DECLARE
	v_columns text;
BEGIN
	SELECT pg_catalog.string_agg(pg_catalog.format('%I', attribute.attname), ', ' ORDER BY attribute.attnum)
	INTO v_columns
	FROM pg_catalog.pg_attribute AS attribute
	WHERE attribute.attrelid = 'public.orders'::regclass
		AND attribute.attnum > 0
		AND NOT attribute.attisdropped;

	IF v_columns IS NOT NULL THEN
		EXECUTE pg_catalog.format(
			'REVOKE SELECT (%s) ON TABLE public.orders FROM PUBLIC, anon',
			v_columns
		);
	END IF;
END;
$revoke_order_column_select$;

ALTER POLICY "User can read own orders"
	ON public.orders TO authenticated;
ALTER POLICY "Admins can manage orders"
	ON public.orders TO authenticated;

DO $verify_order_select_privileges$
BEGIN
	IF pg_catalog.has_table_privilege('anon', 'public.orders', 'SELECT')
		 OR pg_catalog.has_any_column_privilege('anon', 'public.orders', 'SELECT') THEN
		RAISE EXCEPTION 'anon retains effective SELECT on public.orders';
	END IF;

	IF NOT pg_catalog.has_table_privilege('authenticated', 'public.orders', 'SELECT')
		 OR NOT pg_catalog.has_table_privilege('service_role', 'public.orders', 'SELECT') THEN
		RAISE EXCEPTION 'Authorized order readers lost their SELECT privilege';
	END IF;
END;
$verify_order_select_privileges$;

COMMIT;
