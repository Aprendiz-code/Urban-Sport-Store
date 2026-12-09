-- LOCAL ONLY: synthetic PostgreSQL fixture for the permission review.
-- Do not run against Supabase, a remote database, or project migrations.
-- Creates objects only in the explicitly selected disposable database.

BEGIN;

DO $$
BEGIN
  IF current_database() <> 'postgres' THEN
    RAISE EXCEPTION 'Fixture setup requires the disposable postgres database';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_roles
    WHERE rolname IN ('anon', 'authenticated', 'service_role', 'wompi_review_parent')
  ) OR to_regnamespace('auth') IS NOT NULL
    OR to_regclass('public.orders') IS NOT NULL
    OR to_regclass('public.payments') IS NOT NULL
    OR to_regclass('public.payment_attempts') IS NOT NULL THEN
    RAISE EXCEPTION 'Fixture objects already exist; refusing to overwrite or reset them';
  END IF;
END
$$;

CREATE ROLE anon NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE ROLE authenticated NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE ROLE service_role NOLOGIN NOSUPERUSER BYPASSRLS;

CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid
LANGUAGE sql STABLE
AS $$ SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL,
  payment_status text NOT NULL
);

CREATE TABLE public.payments (
  id uuid PRIMARY KEY,
  order_id uuid NOT NULL REFERENCES public.orders(id),
  payment_provider text NOT NULL,
  status text NOT NULL,
  amount numeric NOT NULL,
  currency text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.payment_attempts (
  id uuid PRIMARY KEY,
  order_id uuid NOT NULL REFERENCES public.orders(id),
  payment_id uuid NOT NULL REFERENCES public.payments(id),
  reference text NOT NULL,
  attempt_number integer NOT NULL,
  status text NOT NULL,
  transaction_id text,
  expected_amount numeric NOT NULL,
  currency text NOT NULL,
  session_state text,
  session_claim_token text,
  session_claim_expires_at timestamptz,
  checkout_url text,
  checkout_expires_at timestamptz,
  session_created_at timestamptz,
  session_error_code text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  provider_session_id text,
  provider_session_type text,
  provider_session_expires_at timestamptz
);

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_attempts ENABLE ROW LEVEL SECURITY;

CREATE POLICY orders_owner_select ON public.orders
  FOR SELECT TO authenticated
  USING (user_id = auth.uid());

CREATE POLICY payments_owner_select ON public.payments
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = payments.order_id AND o.user_id = auth.uid()
    )
  );

CREATE POLICY payment_attempts_owner_select ON public.payment_attempts
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = payment_attempts.order_id AND o.user_id = auth.uid()
    )
  );

GRANT SELECT ON public.orders TO authenticated;
GRANT SELECT ON public.payments, public.payment_attempts TO authenticated, service_role;

INSERT INTO public.orders (id, user_id, payment_status) VALUES
  ('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'pending'),
  ('00000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', 'pending');

INSERT INTO public.payments (
  id, order_id, payment_provider, status, amount, currency, created_at
) VALUES
  ('20000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'wompi', 'pending', 12345, 'COP', '2026-01-01 00:00:00+00'),
  ('20000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', 'wompi', 'pending', 54321, 'COP', '2026-01-02 00:00:00+00');

INSERT INTO public.payment_attempts (
  id, order_id, payment_id, reference, attempt_number, status, transaction_id,
  expected_amount, currency, session_state, session_claim_token,
  session_claim_expires_at, checkout_url, checkout_expires_at, session_created_at,
  session_error_code, created_at, updated_at, provider_session_id,
  provider_session_type, provider_session_expires_at
) VALUES
  ('30000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'synthetic-order-a', 1, 'pending', NULL, 12345, 'COP', 'ready', 'synthetic-only-token-a', '2026-01-01 00:15:00+00', 'https://example.invalid/a', '2026-01-01 00:15:00+00', '2026-01-01 00:00:00+00', NULL, '2026-01-01 00:00:00+00', '2026-01-01 00:00:00+00', 'synthetic-provider-session-a', 'payment_link', '2026-01-01 00:15:00+00'),
  ('30000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002', 'synthetic-order-b', 1, 'pending', NULL, 54321, 'COP', 'ready', 'synthetic-only-token-b', '2026-01-02 00:15:00+00', 'https://example.invalid/b', '2026-01-02 00:15:00+00', '2026-01-02 00:00:00+00', NULL, '2026-01-02 00:00:00+00', '2026-01-02 00:00:00+00', 'synthetic-provider-session-b', 'payment_link', '2026-01-02 00:15:00+00');

DO $$
DECLARE
  item record;
BEGIN
  FOR item IN SELECT * FROM (VALUES
    ('claim_payment_session(uuid,uuid,uuid)', 'jsonb', 'SELECT ''{}''::jsonb'),
    ('complete_payment_session(uuid,uuid,text,text,text,timestamptz)', 'jsonb', 'SELECT ''{}''::jsonb'),
    ('complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamptz,text,text,timestamptz)', 'jsonb', 'SELECT ''{}''::jsonb'),
    ('lookup_payment_link_session(text,uuid,uuid)', 'jsonb', 'SELECT ''{}''::jsonb'),
    ('process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamptz,text)', 'text', 'SELECT ''fixture''::text'),
    ('process_verified_wompi_event_after_requote(text,text,text,text,text,text,numeric,text,timestamptz,text)', 'text', 'SELECT ''fixture''::text'),
    ('process_verified_wompi_event_by_provider_session(text,text,text,text,text,text,numeric,text,timestamptz,text,uuid,uuid)', 'jsonb', 'SELECT ''{}''::jsonb'),
    ('confirm_pending_order_requote(uuid,uuid,uuid,text,jsonb,jsonb,numeric,timestamptz)', 'jsonb', 'SELECT ''{}''::jsonb'),
    ('create_pending_order(uuid,uuid,jsonb)', 'jsonb', 'SELECT ''{}''::jsonb')
  ) AS functions(signature, return_type, body)
  LOOP
    EXECUTE format(
      'CREATE FUNCTION public.%s RETURNS %s LANGUAGE sql AS %L',
      item.signature, item.return_type, item.body
    );
    EXECUTE format(
      'REVOKE ALL ON FUNCTION public.%s FROM PUBLIC, anon, authenticated',
      item.signature
    );
    EXECUTE format(
      'GRANT EXECUTE ON FUNCTION public.%s TO service_role',
      item.signature
    );
  END LOOP;
END
$$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_roles
    WHERE rolname IN ('anon', 'authenticated')
      AND (rolsuper OR rolbypassrls OR rolcanlogin)
  ) THEN
    RAISE EXCEPTION 'Client fixture role attributes are unsafe';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_roles
    WHERE rolname = 'service_role'
      AND NOT rolsuper AND rolbypassrls AND NOT rolcanlogin
  ) THEN
    RAISE EXCEPTION 'service_role fixture attributes are incorrect';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_auth_members m
    JOIN pg_roles r ON r.oid = m.member
    WHERE r.rolname IN ('anon', 'authenticated')
  ) THEN
    RAISE EXCEPTION 'Unexpected client role membership in fixture';
  END IF;

  IF NOT has_table_privilege('authenticated', 'public.payments', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.payment_attempts', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.payments', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.payment_attempts', 'SELECT')
     OR has_table_privilege('anon', 'public.payments', 'SELECT')
     OR has_table_privilege('anon', 'public.payment_attempts', 'SELECT') THEN
    RAISE EXCEPTION 'Initial table grants do not match the observed fixture state';
  END IF;

  IF (SELECT count(*) FROM pg_attribute
      WHERE attrelid = 'public.payments'::regclass
        AND attnum > 0 AND NOT attisdropped) <> 7
     OR (SELECT count(*) FROM pg_attribute
         WHERE attrelid = 'public.payment_attempts'::regclass
           AND attnum > 0 AND NOT attisdropped) <> 21 THEN
    RAISE EXCEPTION 'Fixture table columns do not match the expected shapes';
  END IF;
END
$$;

COMMIT;
