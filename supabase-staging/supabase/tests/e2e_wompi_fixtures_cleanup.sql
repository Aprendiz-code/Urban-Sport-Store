BEGIN;

DO $cleanup$
DECLARE
  v_category_id constant uuid := 'e2e00000-0000-4000-8000-000000000001';
  v_product_id constant uuid := 'e2e00000-0000-4000-8000-000000000002';
  v_rate_id constant uuid := 'e2e00000-0000-4000-8000-000000000003';
BEGIN
  DELETE FROM public.home_content
  WHERE id = 'e2e00000-0000-4000-8000-000000000004'
    AND key = 'homepage'
    AND hero_title = 'e2e_wompi_sandbox_fixture';

  IF EXISTS (
    SELECT 1 FROM public.shipping_quotes WHERE rate_id = v_rate_id
  ) THEN
    UPDATE public.shipping_rates SET is_active = false WHERE id = v_rate_id;
  ELSE
    DELETE FROM public.shipping_rate_audit WHERE rate_id = v_rate_id;
    DELETE FROM public.shipping_rates WHERE id = v_rate_id;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.order_items WHERE product_id = v_product_id
  ) THEN
    UPDATE public.products SET is_active = false WHERE id = v_product_id;
    UPDATE public.categories SET is_active = false WHERE id = v_category_id;
  ELSE
    DELETE FROM public.products WHERE id = v_product_id;
    DELETE FROM public.categories WHERE id = v_category_id;
  END IF;
END;
$cleanup$;

COMMIT;