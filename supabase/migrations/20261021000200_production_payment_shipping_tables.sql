-- CANDIDATO RUTA A - REQUIERE REVISIÓN Y APROBACIÓN ANTES DE APLICAR
-- NO APLICAR hasta que el backfill de A2 esté 100% completo, validado y aprobado por el dueño de datos.
-- A3 requiere A1/A2 y el reporte de backfill aprobado. Rates se crean inactivos.
BEGIN;

-- Finalizar columnas solo despues de comprobar backfill, nulabilidad y duplicados.
ALTER TABLE public.orders
  ALTER COLUMN expires_at SET NOT NULL,
  ALTER COLUMN idempotency_key SET NOT NULL,
  ALTER COLUMN request_hash SET NOT NULL,
  ADD CONSTRAINT orders_idempotency_key_key UNIQUE (idempotency_key);

ALTER TABLE public.products
  ALTER COLUMN shipping_weight_grams SET NOT NULL,
  ALTER COLUMN shipping_length_cm SET NOT NULL,
  ALTER COLUMN shipping_width_cm SET NOT NULL,
  ALTER COLUMN shipping_height_cm SET NOT NULL,
  ALTER COLUMN shipping_declared_value_cop SET NOT NULL,
  ALTER COLUMN shipping_units_per_guide SET NOT NULL;

-- Convert only after the approved diagnostics show no NULLs, duplicates, or unresolved variants.
ALTER TABLE public.order_items
  ALTER COLUMN product_id SET NOT NULL,
  DROP CONSTRAINT order_items_order_id_fkey,
  DROP CONSTRAINT order_items_product_id_fkey,
  ADD CONSTRAINT order_items_order_id_fkey
    FOREIGN KEY (order_id) REFERENCES public.orders(id) ON DELETE RESTRICT,
  ADD CONSTRAINT order_items_product_id_fkey
    FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE RESTRICT,
  ADD CONSTRAINT order_items_order_product_key UNIQUE (order_id, product_id);

CREATE TABLE public.shipping_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  carrier text NOT NULL CHECK (carrier = 'coordinadora'),
  origin_code text NOT NULL CHECK (origin_code ~ '^[0-9]{8}$'),
  origin_city text NOT NULL,
  origin_department text NOT NULL,
  destination_code text NOT NULL CHECK (destination_code ~ '^[0-9]{8}$'),
  destination_city text NOT NULL,
  destination_department text NOT NULL,
  route_category text NOT NULL CHECK (route_category IN (
    'Local', 'Regional', 'Nacional', 'Zonal', 'Otros', 'Destinos especiales'
  )),
  min_billable_weight_grams integer NOT NULL CHECK (min_billable_weight_grams > 0),
  max_billable_weight_grams integer NOT NULL
    CHECK (max_billable_weight_grams >= min_billable_weight_grams),
  base_rate_cop numeric(12, 2) NOT NULL CHECK (base_rate_cop > 0),
  handling_type text NOT NULL CHECK (handling_type IN ('percentage', 'fixed')),
  handling_value numeric(8, 4) NOT NULL CHECK (handling_value >= 0),
  handling_basis text NOT NULL CHECK (handling_basis IN ('declared_value', 'per_guide')),
  handling_rounding text NOT NULL CHECK (handling_rounding IN (
    'exact', 'nearest_peso', 'up_peso', 'down_peso'
  )),
  tax_status text NOT NULL DEFAULT 'unspecified'
    CHECK (tax_status IN ('included', 'excluded', 'unspecified')),
  estimated_delivery_business_days integer NOT NULL
    CHECK (estimated_delivery_business_days > 0),
  valid_from date NOT NULL,
  valid_until date NOT NULL CHECK (valid_until >= valid_from),
  is_active boolean NOT NULL DEFAULT false,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  updated_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT shipping_rates_route_weight_vigency_key UNIQUE (
    carrier, origin_code, destination_code, min_billable_weight_grams,
    max_billable_weight_grams, valid_from, valid_until
  )
);
CREATE INDEX shipping_rates_active_destination_idx
  ON public.shipping_rates (carrier, destination_code, valid_from, valid_until)
  WHERE is_active;

CREATE TABLE public.shipping_rate_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  rate_id uuid NOT NULL REFERENCES public.shipping_rates(id) ON DELETE RESTRICT,
  actor_id uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  action text NOT NULL CHECK (action IN ('created', 'updated', 'seeded')),
  before_snapshot jsonb,
  after_snapshot jsonb NOT NULL CHECK (jsonb_typeof(after_snapshot) = 'object'),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (
    (action = 'created' AND actor_id IS NOT NULL AND before_snapshot IS NULL)
    OR (action = 'updated' AND actor_id IS NOT NULL AND before_snapshot IS NOT NULL)
    OR (action = 'seeded' AND actor_id IS NULL AND before_snapshot IS NULL)
  )
);
CREATE INDEX shipping_rate_audit_rate_created_idx
  ON public.shipping_rate_audit (rate_id, created_at DESC);

CREATE TABLE public.shipping_quotes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  carrier text NOT NULL CHECK (carrier = 'coordinadora'),
  currency text NOT NULL CHECK (currency = 'COP'),
  amount_cop numeric(12, 2) NOT NULL CHECK (amount_cop > 0),
  covered boolean NOT NULL CHECK (covered IS TRUE),
  estimated_delivery_business_days integer NOT NULL CHECK (estimated_delivery_business_days > 0),
  billable_weight_grams numeric(12, 2) NOT NULL CHECK (billable_weight_grams > 0),
  package_count integer NOT NULL CHECK (package_count > 0),
  origin_code text NOT NULL CHECK (origin_code ~ '^[0-9]{8}$'),
  destination_code text NOT NULL CHECK (destination_code ~ '^[0-9]{8}$'),
  address_snapshot jsonb NOT NULL CHECK (jsonb_typeof(address_snapshot) = 'object'),
  items_snapshot jsonb NOT NULL CHECK (jsonb_typeof(items_snapshot) = 'array'),
  products_snapshot jsonb NOT NULL CHECK (jsonb_typeof(products_snapshot) = 'array'),
  subtotal_cop numeric(12, 2) NOT NULL CHECK (subtotal_cop >= 0),
  rate_id uuid NOT NULL REFERENCES public.shipping_rates(id) ON DELETE RESTRICT,
  rate_snapshot jsonb NOT NULL CHECK (jsonb_typeof(rate_snapshot) = 'object'),
  quote_snapshot jsonb NOT NULL CHECK (jsonb_typeof(quote_snapshot) = 'object'),
  expires_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'issued'
    CHECK (status IN ('issued', 'consumed', 'expired')),
  consumed_order_id uuid UNIQUE,
  consumed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CHECK (
    (status = 'consumed' AND consumed_order_id IS NOT NULL AND consumed_at IS NOT NULL)
    OR (status <> 'consumed' AND consumed_order_id IS NULL AND consumed_at IS NULL)
  ),
  CONSTRAINT shipping_quotes_consumed_order_id_fkey
    FOREIGN KEY (consumed_order_id) REFERENCES public.orders(id) ON DELETE RESTRICT
);
CREATE INDEX shipping_quotes_user_created_idx
  ON public.shipping_quotes (user_id, created_at DESC);
CREATE INDEX shipping_quotes_issued_expiry_idx
  ON public.shipping_quotes (expires_at) WHERE status = 'issued';

ALTER TABLE public.orders
  ADD CONSTRAINT orders_shipping_quote_id_key UNIQUE (shipping_quote_id),
  ADD CONSTRAINT orders_shipping_quote_id_fkey
    FOREIGN KEY (shipping_quote_id) REFERENCES public.shipping_quotes(id) ON DELETE RESTRICT;

CREATE TABLE public.inventory_reservations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  quantity integer NOT NULL CHECK (quantity BETWEEN 1 AND 20),
  status text NOT NULL DEFAULT 'active'
    CHECK (status IN ('active', 'released', 'consumed')),
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT inventory_reservations_order_product_key UNIQUE (order_id, product_id)
);
CREATE INDEX inventory_reservations_product_expiry_idx
  ON public.inventory_reservations (product_id, expires_at)
  WHERE status = 'active';

CREATE TABLE public.payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL UNIQUE REFERENCES public.orders(id) ON DELETE RESTRICT,
  payment_provider text NOT NULL DEFAULT 'local'
    CHECK (payment_provider IN ('local', 'wompi')),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'rejected', 'error', 'voided')),
  amount numeric(12, 2) NOT NULL CHECK (amount >= 0),
  currency text NOT NULL DEFAULT 'COP' CHECK (currency = 'COP'),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT payments_id_order_id_key UNIQUE (id, order_id)
);

CREATE TABLE public.payment_attempts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT,
  payment_id uuid NOT NULL,
  reference text NOT NULL UNIQUE CHECK (reference ~ '^[A-Za-z0-9_-]{1,120}$'),
  attempt_number integer NOT NULL CHECK (attempt_number > 0),
  status text NOT NULL DEFAULT 'created'
    CHECK (status IN ('created', 'pending', 'approved', 'rejected', 'error', 'expired', 'voided')),
  transaction_id text UNIQUE
    CHECK (transaction_id IS NULL OR length(transaction_id) BETWEEN 1 AND 128),
  expected_amount numeric(12, 2) NOT NULL CHECK (expected_amount >= 0),
  currency text NOT NULL CHECK (currency = 'COP'),
  session_state text NOT NULL DEFAULT 'not_started'
    CHECK (session_state IN (
      'not_started', 'creating', 'ready', 'retryable', 'outcome_unknown', 'failed', 'voided'
    )),
  session_claim_token uuid,
  session_claim_expires_at timestamptz,
  checkout_url text,
  checkout_expires_at timestamptz,
  session_created_at timestamptz,
  session_error_code text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT payment_attempts_order_attempt_number_key UNIQUE (order_id, attempt_number),
  CONSTRAINT payment_attempts_id_order_id_key UNIQUE (id, order_id),
  CONSTRAINT payment_attempts_payment_order_fkey
    FOREIGN KEY (payment_id, order_id) REFERENCES public.payments(id, order_id)
    ON DELETE RESTRICT,
  CHECK ((session_claim_token IS NULL) = (session_claim_expires_at IS NULL)),
  CHECK ((session_state = 'creating') = (session_claim_token IS NOT NULL)),
  CHECK (
    (session_state IN ('retryable', 'outcome_unknown', 'failed')
      AND session_error_code IS NOT NULL
      AND session_error_code IN (
        'provider_retryable', 'provider_outcome_unknown', 'provider_rejected',
        'claim_expired', 'reservation_invalid'
      ))
    OR (session_state = 'voided' AND session_error_code = 'provider_voided')
    OR (session_state IN ('not_started', 'creating', 'ready') AND session_error_code IS NULL)
  ),
  CHECK (checkout_url IS NULL OR
    (length(checkout_url) BETWEEN 9 AND 2048 AND checkout_url ~ '^https://[^[:space:]]+$')),
  CHECK (
    (session_state = 'ready' AND checkout_url IS NOT NULL
      AND checkout_expires_at IS NOT NULL AND session_created_at IS NOT NULL
      AND session_error_code IS NULL)
    OR (session_state <> 'ready' AND checkout_url IS NULL
      AND checkout_expires_at IS NULL)
  ),
  CHECK (checkout_expires_at IS NULL OR checkout_expires_at > session_created_at)
);
CREATE UNIQUE INDEX payment_attempts_one_active_per_order_idx
  ON public.payment_attempts (order_id)
  WHERE status IN ('created', 'pending');
CREATE INDEX payment_attempts_payment_id_idx ON public.payment_attempts (payment_id);

CREATE TABLE public.payment_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  event_fingerprint text NOT NULL UNIQUE CHECK (event_fingerprint ~ '^[0-9a-f]{64}$'),
  provider_event_id text UNIQUE
    CHECK (provider_event_id IS NULL OR length(provider_event_id) BETWEEN 1 AND 128),
  attempt_id uuid,
  order_id uuid REFERENCES public.orders(id) ON DELETE RESTRICT,
  provider_reference text NOT NULL CHECK (length(provider_reference) BETWEEN 1 AND 120),
  event_type text NOT NULL CHECK (event_type = 'transaction.updated'),
  provider_status text NOT NULL
    CHECK (provider_status IN ('pending', 'approved', 'rejected', 'error', 'voided')),
  received_at timestamptz NOT NULL,
  processed_at timestamptz,
  processing_result text NOT NULL DEFAULT 'received'
    CHECK (processing_result IN ('received', 'applied', 'stale', 'unmatched', 'review_required')),
  provider_transaction_reference text
    CHECK (provider_transaction_reference IS NULL OR
      (length(provider_transaction_reference) BETWEEN 1 AND 120
       AND provider_transaction_reference ~ '^[A-Za-z0-9_-]{1,120}$')),
  CONSTRAINT payment_events_attempt_order_fkey
    FOREIGN KEY (attempt_id, order_id) REFERENCES public.payment_attempts(id, order_id)
    ON DELETE RESTRICT,
  CHECK ((attempt_id IS NULL) = (order_id IS NULL))
);
CREATE INDEX payment_events_order_received_at_idx
  ON public.payment_events (order_id, received_at DESC)
  WHERE order_id IS NOT NULL;

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_reservations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shipping_quotes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shipping_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shipping_rate_audit ENABLE ROW LEVEL SECURITY;

CREATE POLICY requote_order_items_select_own ON public.order_items
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.orders o
      WHERE o.id = order_items.order_id AND o.user_id = auth.uid())
  );
CREATE POLICY requote_payments_select_own ON public.payments
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.orders o
      WHERE o.id = payments.order_id AND o.user_id = auth.uid())
  );
CREATE POLICY requote_attempts_select_own ON public.payment_attempts
  FOR SELECT TO authenticated USING (
    EXISTS (SELECT 1 FROM public.orders o
      WHERE o.id = payment_attempts.order_id AND o.user_id = auth.uid())
  );
CREATE POLICY requote_quotes_select_own ON public.shipping_quotes
  FOR SELECT TO authenticated USING (user_id = auth.uid());

REVOKE ALL PRIVILEGES ON TABLE
  public.payments, public.payment_attempts, public.payment_events,
  public.inventory_reservations, public.shipping_quotes, public.shipping_rates,
  public.shipping_rate_audit
FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE
  public.payments, public.payment_attempts, public.payment_events,
  public.inventory_reservations, public.shipping_quotes, public.shipping_rates,
  public.shipping_rate_audit
TO service_role;
GRANT SELECT ON public.shipping_quotes TO authenticated;
GRANT SELECT ON public.order_items, public.payments, public.payment_attempts
TO authenticated;

COMMIT;
