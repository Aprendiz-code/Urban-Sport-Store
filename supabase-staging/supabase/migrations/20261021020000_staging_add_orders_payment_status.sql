BEGIN;

-- Prerequisite for parity patch 20261021010000, which references this column but does not create it.
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_status text;

COMMIT;