-- CANDIDATO RUTA A - REQUIERE REVISIÓN Y APROBACIÓN ANTES DE APLICAR
-- A2: expansion nullable solamente. No hace backfill ni activa el flujo.
BEGIN;

ALTER TABLE public.orders
  ADD COLUMN expires_at timestamptz,
  ADD COLUMN idempotency_key uuid,
  ADD COLUMN request_hash text,
  ADD COLUMN shipping_provider text,
  ADD COLUMN shipping_quote_id uuid,
  ADD COLUMN shipping_quote_snapshot jsonb;

ALTER TABLE public.orders
  ADD CONSTRAINT orders_request_hash_format
    CHECK (request_hash IS NULL OR request_hash ~ '^[0-9a-f]{64}$'),
  ADD CONSTRAINT orders_shipping_provider_valid
    CHECK (shipping_provider IS NULL OR shipping_provider = 'coordinadora'),
  ADD CONSTRAINT orders_shipping_quote_snapshot_object
    CHECK (shipping_quote_snapshot IS NULL OR jsonb_typeof(shipping_quote_snapshot) = 'object');

ALTER TABLE public.products
  ADD COLUMN shipping_weight_grams integer,
  ADD COLUMN shipping_length_cm numeric(8, 2),
  ADD COLUMN shipping_width_cm numeric(8, 2),
  ADD COLUMN shipping_height_cm numeric(8, 2),
  ADD COLUMN shipping_declared_value_cop numeric(12, 2),
  ADD COLUMN shipping_units_per_guide integer;

ALTER TABLE public.products
  ADD CONSTRAINT products_shipping_weight_positive
    CHECK (shipping_weight_grams IS NULL OR shipping_weight_grams > 0),
  ADD CONSTRAINT products_shipping_length_positive
    CHECK (shipping_length_cm IS NULL OR shipping_length_cm > 0),
  ADD CONSTRAINT products_shipping_width_positive
    CHECK (shipping_width_cm IS NULL OR shipping_width_cm > 0),
  ADD CONSTRAINT products_shipping_height_positive
    CHECK (shipping_height_cm IS NULL OR shipping_height_cm > 0),
  ADD CONSTRAINT products_shipping_declared_value_positive
    CHECK (shipping_declared_value_cop IS NULL OR shipping_declared_value_cop > 0),
  ADD CONSTRAINT products_shipping_units_valid
    CHECK (shipping_units_per_guide IS NULL OR shipping_units_per_guide = 1);

COMMIT;
