-- BORRADOR — NO APROBADO PARA PRODUCCIÓN
-- Pruebas read-only para el borrador de permisos de payments/payment_attempts.
-- No es una migración. Ejecutar solo en un PostgreSQL local desechable ya
-- autorizado, con un usuario capaz de SET ROLE anon/authenticated/service_role.
--
-- Ninguna prueba inserta, actualiza o borra filas, ni invoca RPC de negocio.
-- Las transacciones de acceso real son READ ONLY y terminan en ROLLBACK.
-- Los tests de catálogo verifican ACL/privilegios efectivos; no sustituyen
-- las pruebas bajo rol ni demuestran por sí solos el comportamiento funcional.

-- 1. Catálogo: ausencia de SELECT efectivo para roles cliente, incluido
--    acceso por columna o por membresía heredada/PUBLIC.
BEGIN READ ONLY;

DO $$
DECLARE
  client_role text;
  target_table regclass;
BEGIN
  FOREACH client_role IN ARRAY ARRAY['anon', 'authenticated'] LOOP
    FOREACH target_table IN ARRAY ARRAY[
      'public.payments'::regclass,
      'public.payment_attempts'::regclass
    ] LOOP
      IF has_table_privilege(client_role, target_table, 'SELECT')
         OR has_any_column_privilege(client_role, target_table, 'SELECT') THEN
        RAISE EXCEPTION 'FAIL: effective SELECT remains for % on %',
          client_role, target_table;
      END IF;
    END LOOP;
  END LOOP;

  RAISE NOTICE 'PASS: anon/authenticated have no effective SELECT on payment tables';
END
$$;

-- 2. Catálogo: no ACL explícita SELECT para PUBLIC, anon o authenticated,
--    ni a nivel de tabla ni en ACLs de columnas.
DO $$
DECLARE
  unexpected text;
BEGIN
  WITH targets AS (
    SELECT c.oid AS relid, n.nspname, c.relname, c.relowner, c.relacl
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname IN ('payments', 'payment_attempts')
  ),
  client_roles AS (
    SELECT oid FROM pg_roles WHERE rolname IN ('anon', 'authenticated')
  ),
  table_select_grants AS (
    SELECT t.relid, t.relname, grant_acl.grantee
    FROM targets t
    CROSS JOIN LATERAL aclexplode(
      COALESCE(t.relacl, acldefault('r', t.relowner))
    ) AS grant_acl
    WHERE grant_acl.privilege_type = 'SELECT'
      AND (grant_acl.grantee = 0 OR grant_acl.grantee IN (SELECT oid FROM client_roles))
  ),
  column_select_grants AS (
    SELECT t.relid, t.relname, a.attname, grant_acl.grantee
    FROM targets t
    JOIN pg_attribute a
      ON a.attrelid = t.relid
     AND a.attnum > 0
     AND NOT a.attisdropped
     AND a.attacl IS NOT NULL
    CROSS JOIN LATERAL aclexplode(a.attacl) AS grant_acl
    WHERE grant_acl.privilege_type = 'SELECT'
      AND (grant_acl.grantee = 0 OR grant_acl.grantee IN (SELECT oid FROM client_roles))
  ),
  all_select_grants AS (
    SELECT relname, NULL::text AS attname, grantee FROM table_select_grants
    UNION ALL
    SELECT relname, attname, grantee FROM column_select_grants
  )
  SELECT string_agg(
    format('%s.%s grantee_oid=%s', relname, COALESCE(attname, '*'), grantee),
    ', '
  )
  INTO unexpected
  FROM all_select_grants;

  IF unexpected IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: explicit client/PUBLIC SELECT ACL remains: %', unexpected;
  END IF;

  RAISE NOTICE 'PASS: no explicit table/column SELECT ACL for PUBLIC or client roles';
END
$$;

ROLLBACK;

-- 3. Catálogo: informar membresías heredables de anon/authenticated.
--    El resultado no implica por sí mismo acceso; los chequeos efectivos
--    anteriores deben seguir pasando incluso si existen membresías.
BEGIN READ ONLY;
WITH RECURSIVE role_inheritance(client_name, inherited_role_oid) AS (
  SELECT client.rolname, membership.roleid
  FROM pg_roles client
  JOIN pg_auth_members membership ON membership.member = client.oid
  WHERE client.rolname IN ('anon', 'authenticated')
  UNION
  SELECT inheritance.client_name, membership.roleid
  FROM role_inheritance inheritance
  JOIN pg_auth_members membership
    ON membership.member = inheritance.inherited_role_oid
)
SELECT client_name, inherited_role_oid, inherited_role.rolname AS inherited_role
FROM role_inheritance
JOIN pg_roles inherited_role ON inherited_role.oid = inherited_role_oid
ORDER BY client_name, inherited_role;
ROLLBACK;

-- 4. Catálogo: conservar SELECT server-side y EXECUTE de RPC existentes.
--    Solo se comprueban ACLs; no se invoca ninguna función.
BEGIN READ ONLY;
DO $$
DECLARE
  rpc_signature text;
  rpc_oid regprocedure;
  required_rpcs text[] := ARRAY[
    'public.claim_payment_session(uuid,uuid,uuid)',
    'public.complete_payment_session(uuid,uuid,text,text,text,timestamp with time zone)',
    'public.complete_payment_session_with_provider_session(uuid,uuid,text,text,text,timestamp with time zone,text,text,timestamp with time zone)',
    'public.lookup_payment_link_session(text,uuid,uuid)',
    'public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamp with time zone,text)',
    'public.process_verified_wompi_event_after_requote(text,text,text,text,text,text,numeric,text,timestamp with time zone,text)',
    'public.process_verified_wompi_event_by_provider_session(text,text,text,text,text,text,numeric,text,timestamp with time zone,text,uuid,uuid)',
    'public.confirm_pending_order_requote(uuid,uuid,uuid,text,jsonb,jsonb,numeric,timestamp with time zone)',
    'public.create_pending_order(uuid,uuid,jsonb)'
  ];
BEGIN
  IF NOT has_table_privilege('service_role', 'public.payments', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.payment_attempts', 'SELECT') THEN
    RAISE EXCEPTION 'FAIL: service_role table SELECT is missing';
  END IF;

  FOREACH rpc_signature IN ARRAY required_rpcs LOOP
    rpc_oid := to_regprocedure(rpc_signature);
    IF rpc_oid IS NULL
       OR NOT has_function_privilege('service_role', rpc_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: missing RPC or service_role EXECUTE: %', rpc_signature;
    END IF;

    IF has_function_privilege('anon', rpc_oid, 'EXECUTE')
       OR has_function_privilege('authenticated', rpc_oid, 'EXECUTE') THEN
      RAISE EXCEPTION 'FAIL: client role can execute server RPC: %', rpc_signature;
    END IF;
  END LOOP;

  IF has_table_privilege('service_role', 'public.payments', 'INSERT')
     OR has_table_privilege('service_role', 'public.payments', 'UPDATE')
     OR has_table_privilege('service_role', 'public.payments', 'DELETE')
     OR has_table_privilege('service_role', 'public.payment_attempts', 'INSERT')
     OR has_table_privilege('service_role', 'public.payment_attempts', 'UPDATE')
     OR has_table_privilege('service_role', 'public.payment_attempts', 'DELETE') THEN
    RAISE EXCEPTION 'FAIL: unexpected service_role DML grant on payment tables';
  END IF;

  RAISE NOTICE 'PASS: service_role retains observed table SELECT and RPC EXECUTE';
END
$$;

ROLLBACK;

-- 5. Acceso real bajo anon: SELECT de tabla y columnas internas debe fallar.
BEGIN READ ONLY;
SET LOCAL ROLE anon;

DO $$
BEGIN
  IF current_user <> 'anon' THEN
    RAISE EXCEPTION 'FAIL: expected current_user anon, got %', current_user;
  END IF;

  BEGIN
    EXECUTE 'SELECT id FROM public.payments LIMIT 0';
    RAISE EXCEPTION 'FAIL: anon can SELECT public.payments';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon SELECT on payments is denied';
  END;

  BEGIN
    EXECUTE 'SELECT id FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: anon can SELECT public.payment_attempts';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon SELECT on payment_attempts is denied';
  END;

  BEGIN
    EXECUTE 'SELECT session_claim_token FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: anon can SELECT session_claim_token';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon cannot SELECT session_claim_token';
  END;

  BEGIN
    EXECUTE 'SELECT provider_session_id FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: anon can SELECT provider_session_id';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon cannot SELECT provider_session_id';
  END;

  BEGIN
    EXECUTE 'SELECT provider_session_type FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: anon can SELECT provider_session_type';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon cannot SELECT provider_session_type';
  END;

  BEGIN
    EXECUTE 'SELECT provider_session_expires_at FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: anon can SELECT provider_session_expires_at';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anon cannot SELECT provider_session_expires_at';
  END;
END
$$;

ROLLBACK;

-- 6. Acceso real bajo authenticated: mismas denegaciones para tablas y
--    campos sensibles. Sin JWT no se intenta leer filas de orders aquí.
BEGIN READ ONLY;
SET LOCAL ROLE authenticated;

DO $$
BEGIN
  IF current_user <> 'authenticated' THEN
    RAISE EXCEPTION 'FAIL: expected current_user authenticated, got %', current_user;
  END IF;

  BEGIN
    EXECUTE 'SELECT id FROM public.payments LIMIT 0';
    RAISE EXCEPTION 'FAIL: authenticated can SELECT public.payments';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated SELECT on payments is denied';
  END;

  BEGIN
    EXECUTE 'SELECT id FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: authenticated can SELECT public.payment_attempts';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated SELECT on payment_attempts is denied';
  END;

  BEGIN
    EXECUTE 'SELECT session_claim_token FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: authenticated can SELECT session_claim_token';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated cannot SELECT session_claim_token';
  END;

  BEGIN
    EXECUTE 'SELECT provider_session_id FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: authenticated can SELECT provider_session_id';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated cannot SELECT provider_session_id';
  END;

  BEGIN
    EXECUTE 'SELECT provider_session_type FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: authenticated can SELECT provider_session_type';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated cannot SELECT provider_session_type';
  END;

  BEGIN
    EXECUTE 'SELECT provider_session_expires_at FROM public.payment_attempts LIMIT 0';
    RAISE EXCEPTION 'FAIL: authenticated can SELECT provider_session_expires_at';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated cannot SELECT provider_session_expires_at';
  END;

  -- LIMIT 0 prueba el acceso a columnas sin leer filas de negocio.
  PERFORM id, payment_status FROM public.orders LIMIT 0;
  RAISE NOTICE 'PASS: authenticated retains SELECT on orders.id/payment_status';
END
$$;

ROLLBACK;

-- 7. Acceso real bajo service_role a las tablas, sin devolver filas.
BEGIN READ ONLY;
SET LOCAL ROLE service_role;

DO $$
BEGIN
  IF current_user <> 'service_role' THEN
    RAISE EXCEPTION 'FAIL: expected current_user service_role, got %', current_user;
  END IF;

  PERFORM id FROM public.payments LIMIT 0;
  PERFORM id FROM public.payment_attempts LIMIT 0;
  RAISE NOTICE 'PASS: service_role retains direct SELECT on payment tables';
END
$$;

ROLLBACK;

-- 8. Comprobación funcional opcional de RLS para orders, solo con fixtures
--    sintéticos ya existentes en este entorno desechable:
--      SET LOCAL wompi.review.owner_uid = '<uuid de usuario fixture dueño>';
--      SET LOCAL wompi.review.owner_order_id = '<uuid de pedido fixture dueño>';
--      SET LOCAL wompi.review.other_uid = '<uuid de otro usuario fixture>';
--      SET LOCAL wompi.review.other_order_id = '<uuid de pedido del otro usuario>';
--    Ejecutar este bloque dentro de BEGIN READ ONLY; SET LOCAL ROLE authenticated,
--    y aplicar esos cuatro SET LOCAL antes del DO.
--    Si faltan valores, no se puede afirmar lectura autorizada ni aislamiento RLS.
BEGIN READ ONLY;
SET LOCAL ROLE authenticated;

DO $$
DECLARE
  owner_uid text := current_setting('wompi.review.owner_uid', true);
  owner_order_id text := current_setting('wompi.review.owner_order_id', true);
  other_uid text := current_setting('wompi.review.other_uid', true);
  other_order_id text := current_setting('wompi.review.other_order_id', true);
  visible_order uuid;
BEGIN
  IF owner_uid IS NULL OR owner_order_id IS NULL
     OR other_uid IS NULL OR other_order_id IS NULL THEN
    RAISE NOTICE 'SKIP: synthetic order/user fixture settings are not configured';
    RETURN;
  END IF;

  IF current_user <> 'authenticated' THEN
    RAISE EXCEPTION 'FAIL: expected current_user authenticated, got %', current_user;
  END IF;

  PERFORM set_config('request.jwt.claim.sub', owner_uid, true);
  EXECUTE 'SELECT id FROM public.orders WHERE id = $1::uuid'
    INTO visible_order USING owner_order_id;
  IF visible_order IS NULL THEN
    RAISE EXCEPTION 'FAIL: authenticated owner cannot read the synthetic order';
  END IF;

  PERFORM set_config('request.jwt.claim.sub', other_uid, true);
  EXECUTE 'SELECT id FROM public.orders WHERE id = $1::uuid'
    INTO visible_order USING other_order_id;
  IF visible_order IS NULL THEN
    RAISE EXCEPTION 'FAIL: second authenticated user cannot read their synthetic order';
  END IF;

  EXECUTE 'SELECT id FROM public.orders WHERE id = $1::uuid'
    INTO visible_order USING owner_order_id;
  IF visible_order IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: authenticated user can read another user''s order';
  END IF;

  RAISE NOTICE 'PASS: both users read their own order; cross-user order is denied';
END
$$;

ROLLBACK;
