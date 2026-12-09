UPDATE public.products
SET shipping_weight_grams = 1000,
    shipping_length_cm = 10,
    shipping_width_cm = 10,
    shipping_height_cm = 10,
    shipping_declared_value_cop = 100000,
    shipping_units_per_guide = 1,
    updated_at = pg_catalog.clock_timestamp()
WHERE id = 'e2e00000-0000-4000-8000-000000000002'
  AND sku = 'e2e-WOMPI-SANDBOX-001';
