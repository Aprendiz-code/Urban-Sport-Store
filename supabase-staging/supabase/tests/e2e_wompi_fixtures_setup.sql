BEGIN;

DO $setup$
DECLARE
  v_category_id constant uuid := 'e2e00000-0000-4000-8000-000000000001';
  v_product_id constant uuid := 'e2e00000-0000-4000-8000-000000000002';
  v_rate_id constant uuid := 'e2e00000-0000-4000-8000-000000000003';
  v_home_id constant uuid := 'e2e00000-0000-4000-8000-000000000004';
  v_rate public.shipping_rates%ROWTYPE;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.categories
    WHERE id = v_category_id OR slug = 'e2e-wompi-sandbox'
  ) OR EXISTS (
    SELECT 1 FROM public.products
    WHERE id = v_product_id OR slug = 'e2e-wompi-sandbox-product' OR sku = 'e2e-WOMPI-SANDBOX-001'
  ) OR EXISTS (
    SELECT 1 FROM public.shipping_rates WHERE id = v_rate_id
  ) OR EXISTS (
    SELECT 1 FROM public.home_content WHERE id = v_home_id
       OR (key = 'homepage' AND hero_title = 'e2e_wompi_sandbox_fixture')
  ) THEN
    RAISE EXCEPTION 'e2e_ fixtures already exist; run e2e_wompi_fixtures_cleanup.sql first';
  END IF;

  IF EXISTS (SELECT 1 FROM public.home_content WHERE key = 'homepage') THEN
    RAISE EXCEPTION 'A non-E2E homepage row exists; fixture setup will not overwrite it';
  END IF;

  INSERT INTO public.categories (id, name, slug, description, is_active, sort_order)
  VALUES (
    v_category_id,
    'e2e_wompi_sandbox',
    'e2e-wompi-sandbox',
    'Synthetic category for the approved Wompi Sandbox E2E.',
    true,
    999
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, description, price, compare_at_price,
    sku, stock, images, sizes, specifications, is_active,
    shipping_weight_grams, shipping_length_cm, shipping_width_cm,
    shipping_height_cm, shipping_declared_value_cop, shipping_units_per_guide
  ) VALUES (
    v_product_id,
    v_category_id,
    'e2e-wompi-sandbox-product',
    'e2e_wompi_sandbox_product',
    'E2E',
    'Synthetic item for the approved Wompi Sandbox E2E; not a real sale item.',
    100000,
    NULL,
    'e2e-WOMPI-SANDBOX-001',
    5,
    '[]'::jsonb,
    ARRAY[]::text[],
    '[]'::jsonb,
    true,
    1000,
    10,
    10,
    10,
    100000,
    1
  );

  INSERT INTO public.shipping_rates (
    id, carrier, origin_code, origin_city, origin_department,
    destination_code, destination_city, destination_department, route_category,
    min_billable_weight_grams, max_billable_weight_grams, base_rate_cop,
    handling_type, handling_value, handling_basis, handling_rounding, tax_status,
    estimated_delivery_business_days, valid_from, valid_until, is_active
  ) VALUES (
    v_rate_id,
    'coordinadora',
    '11001000', 'Bogota', 'Cundinamarca',
    '11001000', 'Bogotá, D.C.', 'Bogotá, D.C.',
    'Local',
    1000, 2000, 8474,
    'fixed', 0, 'declared_value', 'exact', 'unspecified',
    1, DATE '2026-12-01', DATE '2026-12-31', true
  ) RETURNING * INTO v_rate;

  INSERT INTO public.shipping_rate_audit (
    rate_id, actor_id, action, before_snapshot, after_snapshot
  ) VALUES (
    v_rate_id, NULL, 'seeded', NULL, pg_catalog.to_jsonb(v_rate)
  );

  INSERT INTO public.home_content (
    id, key, hero_title, hero_subtitle, featured_category_ids,
    featured_product_ids, discounted_product_ids, promo_banner, newsletter_enabled
  ) VALUES (
    v_home_id,
    'homepage',
    'e2e_wompi_sandbox_fixture',
    'Synthetic content for the approved Wompi Sandbox E2E.',
    ARRAY[v_category_id],
    ARRAY[v_product_id],
    ARRAY[]::uuid[],
    'e2e_wompi_sandbox_fixture',
    false
  );
END;
$setup$;

COMMIT;