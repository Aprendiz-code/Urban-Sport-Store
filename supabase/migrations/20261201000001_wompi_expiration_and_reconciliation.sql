BEGIN;

CREATE INDEX IF NOT EXISTS payment_attempts_pending_reconciliation_idx
  ON public.payment_attempts (provider_session_expires_at)
  WHERE status IN ('created', 'pending')
    AND session_state IN ('ready', 'outcome_unknown');

CREATE OR REPLACE FUNCTION public.expire_wompi_payment_session(
  p_attempt_id uuid,
  p_provider_session_id text,
  p_order_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_attempt public.payment_attempts%ROWTYPE;
  v_order public.orders%ROWTYPE;
  v_payment public.payments%ROWTYPE;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may expire payment sessions'
      USING ERRCODE = '42501';
  END IF;

  IF p_provider_session_id IS NULL
    OR p_provider_session_id !~ '^[A-Za-z0-9_-]{1,128}$'
    OR p_order_id IS NULL
    OR p_reason IS NULL
    OR p_reason NOT IN ('session_expired', 'transaction_expired') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'invalid', 'reason', 'invalid_expiration_request');
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_order_id::text, 120120)
  );

  SELECT attempt.* INTO v_attempt
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = p_order_id
    AND attempt.provider_session_id = p_provider_session_id
    AND (p_attempt_id IS NULL OR attempt.id = p_attempt_id)
  ORDER BY attempt.attempt_number DESC, attempt.id DESC
  LIMIT 1
  FOR UPDATE;

  IF NOT FOUND
    OR v_attempt.session_state NOT IN ('ready', 'outcome_unknown') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'unmatched', 'reason', 'session_not_found_or_not_active');
  END IF;

  IF p_reason = 'session_expired'
    AND (v_attempt.provider_session_expires_at IS NULL
      OR v_attempt.provider_session_expires_at > pg_catalog.clock_timestamp()) THEN
    RETURN pg_catalog.jsonb_build_object('status', 'stale', 'reason', 'session_not_expired');
  END IF;

  IF v_attempt.status = 'expired' THEN
    RETURN pg_catalog.jsonb_build_object('status', 'duplicate', 'reason', p_reason);
  END IF;

  IF v_attempt.status IN ('approved', 'rejected', 'error', 'voided') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'stale', 'reason', 'attempt_already_terminal');
  END IF;

  SELECT order_row.* INTO v_order
  FROM public.orders AS order_row
  WHERE order_row.id = p_order_id
  FOR UPDATE;

  IF NOT FOUND OR v_order.status <> 'pending_payment' THEN
    RETURN pg_catalog.jsonb_build_object('status', 'stale', 'reason', 'order_not_pending');
  END IF;

  SELECT payment.* INTO v_payment
  FROM public.payments AS payment
  WHERE payment.id = v_attempt.payment_id
    AND payment.order_id = p_order_id
  FOR UPDATE;

  IF NOT FOUND
    OR v_payment.status NOT IN ('pending', 'rejected', 'error') THEN
    RETURN pg_catalog.jsonb_build_object('status', 'stale', 'reason', 'payment_not_pending');
  END IF;

  UPDATE public.payment_attempts
  SET status = 'expired',
      session_state = 'voided',
      session_claim_token = NULL,
      session_claim_expires_at = NULL,
      checkout_url = NULL,
      checkout_expires_at = NULL,
      session_error_code = p_reason,
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = v_attempt.id;

  UPDATE public.payments
  SET status = 'pending',
      payment_provider = 'wompi',
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = v_payment.id;

  UPDATE public.orders
  SET status = 'pending_payment',
      payment_status = 'pending',
      updated_at = pg_catalog.clock_timestamp()
  WHERE id = v_order.id;

  RETURN pg_catalog.jsonb_build_object(
    'status', 'applied',
    'reason', p_reason,
    'attempt_id', v_attempt.id,
    'order_id', v_order.id
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.expire_wompi_payment_session(uuid, text, uuid, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.expire_wompi_payment_session(uuid, text, uuid, text)
  TO service_role;

COMMIT;
