BEGIN;

DO $tests$
DECLARE
  v_category uuid := 'e2e00000-0000-4000-8000-000000000001';
  v_product uuid := 'e2e00000-0000-4000-8000-000000000002';
  v_rate uuid := 'e2e00000-0000-4000-8000-000000000003';
BEGIN
  IF (SELECT count(*) FROM public.categories WHERE id = v_category AND slug = 'e2e-wompi-sandbox' AND is_active) <> 1 THEN
    RAISE EXCEPTION 'Expected one active e2e_ category';
  END IF;

  IF (SELECT count(*) FROM public.products
      WHERE id = v_product AND category_id = v_category
        AND sku = 'e2e-WOMPI-SANDBOX-001' AND is_active
        AND shipping_weight_grams = 1000
        AND shipping_length_cm = 10
        AND shipping_width_cm = 10
        AND shipping_height_cm = 10
        AND shipping_declared_value_cop = 100000
        AND shipping_units_per_guide = 1) <> 1 THEN
    RAISE EXCEPTION 'Expected one active e2e_ product with complete shipping metadata';
  END IF;

  IF (SELECT count(*) FROM public.shipping_rates
      WHERE id = v_rate AND carrier = 'coordinadora'
        AND origin_code = '11001000' AND destination_code = '11001000'
        AND destination_city = 'Bogotá, D.C.' AND destination_department = 'Bogotá, D.C.'
        AND min_billable_weight_grams = 1000 AND max_billable_weight_grams = 2000
        AND base_rate_cop = 8474 AND handling_type = 'fixed' AND handling_value = 0
        AND valid_from <= CURRENT_DATE AND valid_until >= CURRENT_DATE AND is_active) <> 1 THEN
    RAISE EXCEPTION 'Expected one active, currently valid e2e_ shipping rate';
  END IF;

  IF (SELECT count(*) FROM public.home_content
      WHERE key = 'homepage'
        AND hero_title = 'e2e_wompi_sandbox_fixture'
        AND featured_category_ids @> ARRAY[v_category]
        AND featured_product_ids @> ARRAY[v_product]) <> 1 THEN
    RAISE EXCEPTION 'Expected homepage fixture to reference e2e_ category and product';
  END IF;
END;
$tests$;

ROLLBACK;