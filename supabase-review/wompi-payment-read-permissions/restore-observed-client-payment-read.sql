-- BORRADOR — NO APROBADO PARA PRODUCCIÓN
-- Recuperación limitada a los grants previos confirmados en el snapshot
-- read-only: SELECT de tabla para authenticated en payments y payment_attempts.
-- No es una migración. No ejecutar contra producción.
--
-- La restauración vuelve a exponer todas las columnas de cada fila propia
-- permitida por RLS, incluyendo session_claim_token y provider_session_*.
-- Requiere una decisión explícita, pues restaura la exposición anterior.
--
-- No concede acceso a anon ni PUBLIC; no modifica service_role, RLS,
-- propietarios, funciones, permisos de escritura ni otras tablas.

BEGIN;

GRANT SELECT ON TABLE public.payments TO authenticated;
GRANT SELECT ON TABLE public.payment_attempts TO authenticated;

DO $$
BEGIN
  IF NOT has_table_privilege('authenticated', 'public.payments', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.payment_attempts', 'SELECT') THEN
    RAISE EXCEPTION
      'Restoration did not establish the previously observed authenticated table grants';
  END IF;

  IF has_table_privilege('anon', 'public.payments', 'SELECT')
     OR has_any_column_privilege('anon', 'public.payments', 'SELECT')
     OR has_table_privilege('anon', 'public.payment_attempts', 'SELECT')
     OR has_any_column_privilege('anon', 'public.payment_attempts', 'SELECT') THEN
    RAISE EXCEPTION
      'Unexpected anon access detected; transaction must roll back';
  END IF;
END
$$;

COMMIT;
