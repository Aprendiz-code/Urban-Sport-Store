BEGIN;

-- Allow the same commercial SKU and model name to exist for multiple colors.
DROP INDEX IF EXISTS public.products_sku_key;
DROP INDEX IF EXISTS public.products_slug_key;
CREATE INDEX IF NOT EXISTS products_sku_idx ON public.products (sku);
CREATE INDEX IF NOT EXISTS idx_products_slug ON public.products (slug);

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS color_name text,
  ADD COLUMN IF NOT EXISTS color_hex text,
  ADD COLUMN IF NOT EXISTS color_hex2 text,
  ADD COLUMN IF NOT EXISTS model_id uuid,
  ADD COLUMN IF NOT EXISTS model_sort_order integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS is_default_color boolean NOT NULL DEFAULT false;

ALTER TABLE public.products
  DROP CONSTRAINT IF EXISTS products_color_hex_check,
  DROP CONSTRAINT IF EXISTS products_color_hex2_check;

ALTER TABLE public.products
  ADD CONSTRAINT products_color_hex_check
    CHECK (color_hex IS NULL OR color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  ADD CONSTRAINT products_color_hex2_check
    CHECK (color_hex2 IS NULL OR color_hex2 ~ '^#[0-9A-Fa-f]{6}$');

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conname = 'products_model_id_fkey'
      AND conrelid = 'public.products'::regclass
  ) THEN
    ALTER TABLE public.products
      ADD CONSTRAINT products_model_id_fkey
      FOREIGN KEY (model_id) REFERENCES public.products(id) ON DELETE SET NULL;
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_products_model_sort_active
  ON public.products (model_id, model_sort_order, id)
  WHERE is_active IS TRUE;

COMMIT;
