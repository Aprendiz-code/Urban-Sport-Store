-- Retención de consentimientos: [COMPLETAR]

CREATE TABLE IF NOT EXISTS public.cookie_consent_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  anonymous_id uuid NOT NULL,
  analytics_consent boolean NOT NULL,
  marketing_consent boolean NOT NULL,
  notice_version text NOT NULL,
  action text NOT NULL CHECK (action IN ('accept_all', 'reject_all', 'configure', 'withdraw')),
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.cookie_consent_records ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.cookie_consent_records FROM anon;
REVOKE ALL ON TABLE public.cookie_consent_records FROM authenticated;
