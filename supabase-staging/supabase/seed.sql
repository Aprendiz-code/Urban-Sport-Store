BEGIN;

INSERT INTO public.categories (name, slug, description, image, image_url, is_active, sort_order)
VALUES (
  'Categoría sintética de staging',
  'staging-categoria-sintetica',
  'Fixture ficticio para validación local de catálogo.',
  NULL,
  NULL,
  true,
  10
)
ON CONFLICT (slug) DO UPDATE SET
  name = EXCLUDED.name,
  description = EXCLUDED.description,
  image = EXCLUDED.image,
  image_url = EXCLUDED.image_url,
  is_active = EXCLUDED.is_active,
  sort_order = EXCLUDED.sort_order;

WITH staging_category AS (
  SELECT id
  FROM public.categories
  WHERE slug = 'staging-categoria-sintetica'
)
INSERT INTO public.products (
  category_id,
  slug,
  name,
  brand,
  description,
  price,
  sku,
  stock,
  main_image,
  images,
  sizes,
  specifications,
  is_active,
  shipping_weight_grams,
  shipping_length_cm,
  shipping_width_cm,
  shipping_height_cm,
  shipping_declared_value_cop,
  shipping_units_per_guide
)
SELECT
  staging_category.id,
  'staging-producto-sintetico',
  'Producto sintético de staging',
  'Marca de prueba',
  'Fixture ficticio; no representa un producto comercial.',
  1000.00,
  'STAGING-SYNTH-001',
  5,
  NULL,
  '[]'::jsonb,
  ARRAY['Única']::text[],
  '[]'::jsonb,
  true,
  1000,
  20,
  20,
  10,
  1000,
  1
FROM staging_category
ON CONFLICT (sku) DO UPDATE SET
  category_id = EXCLUDED.category_id,
  slug = EXCLUDED.slug,
  name = EXCLUDED.name,
  brand = EXCLUDED.brand,
  description = EXCLUDED.description,
  price = EXCLUDED.price,
  stock = EXCLUDED.stock,
  main_image = EXCLUDED.main_image,
  images = EXCLUDED.images,
  sizes = EXCLUDED.sizes,
  specifications = EXCLUDED.specifications,
  is_active = EXCLUDED.is_active,
  shipping_weight_grams = EXCLUDED.shipping_weight_grams,
  shipping_length_cm = EXCLUDED.shipping_length_cm,
  shipping_width_cm = EXCLUDED.shipping_width_cm,
  shipping_height_cm = EXCLUDED.shipping_height_cm,
  shipping_declared_value_cop = EXCLUDED.shipping_declared_value_cop,
  shipping_units_per_guide = EXCLUDED.shipping_units_per_guide;

WITH staging_category AS (
  SELECT id FROM public.categories WHERE slug = 'staging-categoria-sintetica'
),
staging_product AS (
  SELECT id FROM public.products WHERE sku = 'STAGING-SYNTH-001'
)
INSERT INTO public.home_content (
  key,
  hero_title,
  hero_subtitle,
  featured_category_ids,
  featured_product_ids,
  discounted_product_ids,
  promo_banner,
  newsletter_enabled
)
SELECT
  'homepage',
  'Staging de prueba',
  'Contenido sintético para validación local.',
  ARRAY[staging_category.id],
  ARRAY[staging_product.id],
  ARRAY[]::uuid[],
  NULL,
  true
FROM staging_category, staging_product
ON CONFLICT (key) DO UPDATE SET
  hero_title = EXCLUDED.hero_title,
  hero_subtitle = EXCLUDED.hero_subtitle,
  featured_category_ids = EXCLUDED.featured_category_ids,
  featured_product_ids = EXCLUDED.featured_product_ids,
  discounted_product_ids = EXCLUDED.discounted_product_ids,
  promo_banner = EXCLUDED.promo_banner,
  newsletter_enabled = EXCLUDED.newsletter_enabled;

INSERT INTO public.newsletter_subscribers (email, source, status)
VALUES ('staging-newsletter-001@example.invalid', 'synthetic-seed', 'ACTIVE')
ON CONFLICT (email) DO UPDATE SET
  source = EXCLUDED.source,
  status = EXCLUDED.status;

COMMIT;