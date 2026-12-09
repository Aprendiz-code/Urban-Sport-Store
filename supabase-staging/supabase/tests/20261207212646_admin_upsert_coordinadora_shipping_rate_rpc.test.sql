BEGIN;

DO $tests$
DECLARE
  v_admin_id uuid := pg_catalog.gen_random_uuid();
  v_customer_id uuid := pg_catalog.gen_random_uuid();
  v_origin_code text := pg_catalog.lpad((10000000 + (pg_catalog.random() * 89999999)::integer)::text, 8, '0');
  v_destination_code text := pg_catalog.lpad((10000000 + (pg_catalog.random() * 89999999)::integer)::text, 8, '0');
  v_rate jsonb;
  v_result jsonb;
  v_rate_id uuid;
  v_repeat_id uuid;
  v_audit_count integer;
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) VALUES
    (v_admin_id, 'authenticated', 'authenticated', 'rate-admin-' || v_admin_id::text || '@example.invalid', '',
     pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb, pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()),
    (v_customer_id, 'authenticated', 'authenticated', 'rate-customer-' || v_customer_id::text || '@example.invalid', '',
     pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb, pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp());

  INSERT INTO public.profiles (id, role, is_active)
  VALUES
    (v_admin_id, 'ADMIN', true),
    (v_customer_id, 'CUSTOMER', true)
  ON CONFLICT (id) DO UPDATE SET role = EXCLUDED.role, is_active = true;

  IF NOT has_function_privilege(
      'service_role', 'public.admin_upsert_coordinadora_shipping_rate(uuid,uuid,jsonb)', 'EXECUTE'
    ) OR has_function_privilege(
      'anon', 'public.admin_upsert_coordinadora_shipping_rate(uuid,uuid,jsonb)', 'EXECUTE'
    ) OR has_function_privilege(
      'authenticated', 'public.admin_upsert_coordinadora_shipping_rate(uuid,uuid,jsonb)', 'EXECUTE'
    ) THEN
    RAISE EXCEPTION 'Shipping-rate RPC must be executable only by service_role';
  END IF;

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v_rate := pg_catalog.jsonb_build_object(
    'carrier', 'coordinadora',
    'origin_code', v_origin_code,
    'origin_city', 'Test Origin',
    'origin_department', 'Test Department',
    'destination_code', v_destination_code,
    'destination_city', 'Test Destination',
    'destination_department', 'Test Department',
    'route_category', 'Local',
    'min_billable_weight_grams', 1000,
    'max_billable_weight_grams', 2000,
    'base_rate_cop', 9000,
    'handling_type', 'percentage',
    'handling_value', 1,
    'handling_basis', 'declared_value',
    'handling_rounding', 'exact',
    'tax_status', 'unspecified',
    'estimated_delivery_business_days', 1,
    'valid_from', '2026-12-01',
    'valid_until', '2026-12-31',
    'is_active', true
  );

  v_result := public.admin_upsert_coordinadora_shipping_rate(v_admin_id, NULL, v_rate);
  v_rate_id := (v_result #>> '{rate,id}')::uuid;
  IF v_rate_id IS NULL OR v_result #>> '{rate,created_by}' <> v_admin_id::text THEN
    RAISE EXCEPTION 'Active administrator could not create an audited tariff';
  END IF;

  v_result := public.admin_upsert_coordinadora_shipping_rate(v_admin_id, NULL, v_rate);
  v_repeat_id := (v_result #>> '{rate,id}')::uuid;
  SELECT pg_catalog.count(*)::integer INTO v_audit_count
  FROM public.shipping_rate_audit WHERE rate_id = v_rate_id;
  IF v_repeat_id <> v_rate_id OR v_audit_count <> 1 THEN
    RAISE EXCEPTION 'Repeated create was not idempotent';
  END IF;

  v_rate := pg_catalog.jsonb_set(v_rate, '{base_rate_cop}', '9500'::jsonb);
  v_result := public.admin_upsert_coordinadora_shipping_rate(v_admin_id, v_rate_id, v_rate);
  IF (v_result #>> '{rate,base_rate_cop}')::numeric <> 9500 THEN
    RAISE EXCEPTION 'Active administrator could not update a tariff';
  END IF;
  SELECT pg_catalog.count(*)::integer INTO v_audit_count
  FROM public.shipping_rate_audit WHERE rate_id = v_rate_id;
  IF v_audit_count <> 2
     OR NOT EXISTS (
       SELECT 1 FROM public.shipping_rate_audit
       WHERE rate_id = v_rate_id AND action = 'updated'
         AND before_snapshot ->> 'base_rate_cop' = '9000.00'
         AND after_snapshot ->> 'base_rate_cop' = '9500.00'
     ) THEN
    RAISE EXCEPTION 'Tariff update audit snapshots are incomplete';
  END IF;

  BEGIN
    PERFORM public.admin_upsert_coordinadora_shipping_rate(v_customer_id, NULL, v_rate);
    RAISE EXCEPTION 'Customer role unexpectedly managed shipping rates';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  UPDATE public.profiles SET is_active = false WHERE id = v_admin_id;
  BEGIN
    PERFORM public.admin_upsert_coordinadora_shipping_rate(v_admin_id, v_rate_id, v_rate);
    RAISE EXCEPTION 'Inactive administrator unexpectedly managed shipping rates';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$tests$;

ROLLBACK;