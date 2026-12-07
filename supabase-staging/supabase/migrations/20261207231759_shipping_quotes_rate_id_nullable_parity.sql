BEGIN;

ALTER TABLE public.shipping_quotes
	ALTER COLUMN rate_id DROP NOT NULL;

COMMIT;
