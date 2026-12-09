-- CANDIDATO RUTA A - REQUIERE REVISIÓN Y APROBACIÓN ANTES DE APLICAR
-- A1: agrega todos los estados usados por las RPC candidatas.
-- Los valores enum agregados no tienen rollback directo seguro; dejarlos sin uso si se aborta.
BEGIN;

ALTER TYPE public.order_status ADD VALUE IF NOT EXISTS 'pending_payment';
ALTER TYPE public.order_status ADD VALUE IF NOT EXISTS 'paid';
ALTER TYPE public.order_status ADD VALUE IF NOT EXISTS 'payment_review';

COMMIT;
