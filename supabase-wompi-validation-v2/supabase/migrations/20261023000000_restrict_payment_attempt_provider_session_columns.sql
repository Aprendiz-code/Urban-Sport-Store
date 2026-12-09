REVOKE SELECT ON TABLE public.payment_attempts FROM authenticated;
REVOKE SELECT ON TABLE public.payment_attempts FROM anon;

GRANT SELECT (
  id,
  order_id,
  payment_id,
  reference,
  attempt_number,
  status,
  transaction_id,
  expected_amount,
  currency,
  session_state,
  session_claim_token,
  session_claim_expires_at,
  checkout_url,
  checkout_expires_at,
  session_created_at,
  session_error_code,
  created_at,
  updated_at
) ON TABLE public.payment_attempts TO authenticated;

GRANT SELECT (
  id,
  order_id,
  payment_id,
  reference,
  attempt_number,
  status,
  transaction_id,
  expected_amount,
  currency,
  session_state,
  session_claim_token,
  session_claim_expires_at,
  checkout_url,
  checkout_expires_at,
  session_created_at,
  session_error_code,
  created_at,
  updated_at
) ON TABLE public.payment_attempts TO anon;