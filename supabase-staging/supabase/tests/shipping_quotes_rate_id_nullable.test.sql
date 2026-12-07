BEGIN;

DO $assertions$
DECLARE
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_quote_id uuid := pg_catalog.gen_random_uuid();
BEGIN
  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  ) VALUES (
    v_user_id,
    'authenticated',
    'authenticated',
    'e2e-rate-null-' || v_user_id::text || '@example.invalid',
    '',
    pg_catalog.clock_timestamp(),
    '{}'::jsonb,
    '{}'::jsonb,
    pg_catalog.clock_timestamp(),
    pg_catalog.clock_timestamp()
  );

  INSERT INTO public.profiles (id, role, is_active)
  VALUES (v_user_id, 'CUSTOMER', true)
  ON CONFLICT (id) DO UPDATE SET role = 'CUSTOMER', is_active = true;

  INSERT INTO public.shipping_quotes (
    id, user_id, carrier, currency, amount_cop, covered,
    estimated_delivery_business_days, billable_weight_grams, package_count,
    origin_code, destination_code, address_snapshot, items_snapshot,
    products_snapshot, subtotal_cop, rate_id, rate_snapshot, quote_snapshot,
    expires_at, status
  ) VALUES (
    v_quote_id,
    v_user_id,
    'coordinadora',
    'COP',
    10000,
    true,
    2,
    1000,
    1,
    '11001000',
    '11001000',
    '{"city":"Bogota","country":"CO"}'::jsonb,
    '[]'::jsonb,
    '[]'::jsonb,
    100000,
    NULL,
    '{"pricingModel":"fixture"}'::jsonb,
    '{"coverage":{"covered":true}}'::jsonb,
    pg_catalog.clock_timestamp() + interval '30 minutes',
    'issued'
  );

  IF NOT EXISTS (
    SELECT 1
    FROM public.shipping_quotes
    WHERE id = v_quote_id
      AND user_id = v_user_id
      AND rate_id IS NULL
      AND status = 'issued'
  ) THEN
    RAISE EXCEPTION 'shipping_quotes did not retain an issued row with NULL rate_id';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.shipping_quotes'::regclass
      AND conname = 'shipping_quotes_rate_id_fkey'
      AND contype = 'f'
  ) THEN
    RAISE EXCEPTION 'The rate_id foreign key must remain present';
  END IF;
END;
$assertions$;

ROLLBACK;