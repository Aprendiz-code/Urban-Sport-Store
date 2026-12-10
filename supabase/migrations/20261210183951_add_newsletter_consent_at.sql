ALTER TABLE public.newsletter_subscribers
	ADD COLUMN IF NOT EXISTS consent_at timestamptz;
