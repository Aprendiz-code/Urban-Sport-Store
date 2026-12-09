BEGIN;

ALTER TABLE public.payment_events
  ADD COLUMN provider_transaction_reference text,
  ADD CONSTRAINT payment_events_provider_transaction_reference_check
    CHECK (
      provider_transaction_reference IS NULL
      OR (
        pg_catalog.length(provider_transaction_reference) BETWEEN 1 AND 120
        AND provider_transaction_reference ~ '^[A-Za-z0-9_-]{1,120}$'
      )
    );

CREATE OR REPLACE FUNCTION public.process_verified_wompi_event(
  p_event_fingerprint text,
  p_provider_event_id text,
  p_reference text,
  p_transaction_id text,
  p_event_type text,
  p_provider_status text,
  p_amount numeric,
  p_currency text,
  p_received_at timestamptz,
  p_provider_transaction_reference text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_result text;
  v_updated_count integer;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may process verified payment events'
      USING ERRCODE = '42501';
  END IF;

  IF p_provider_transaction_reference IS NOT NULL
    AND (
      pg_catalog.length(p_provider_transaction_reference) NOT BETWEEN 1 AND 120
      OR p_provider_transaction_reference !~ '^[A-Za-z0-9_-]{1,120}$'
    ) THEN
    RAISE EXCEPTION 'Invalid external Wompi transaction reference'
      USING ERRCODE = '22023';
  END IF;

  v_result := public.process_verified_wompi_event(
    p_event_fingerprint,
    p_provider_event_id,
    p_reference,
    p_transaction_id,
    p_event_type,
    p_provider_status,
    p_amount,
    p_currency,
    p_received_at
  );

  IF v_result <> 'duplicate' AND p_provider_transaction_reference IS NOT NULL THEN
    UPDATE public.payment_events AS payment_event
    SET provider_transaction_reference = p_provider_transaction_reference
    WHERE payment_event.event_fingerprint = p_event_fingerprint
      AND payment_event.provider_reference = p_reference
      AND payment_event.provider_transaction_reference IS NULL;
    GET DIAGNOSTICS v_updated_count = ROW_COUNT;
    IF v_updated_count <> 1 THEN
      RAISE EXCEPTION 'External Wompi reference could not be attached to the payment event'
        USING ERRCODE = '40001';
    END IF;
  END IF;

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.process_verified_wompi_event(
  text, text, text, text, text, text, numeric, text, timestamptz, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_verified_wompi_event(
  text, text, text, text, text, text, numeric, text, timestamptz, text
) TO service_role;

COMMIT;
