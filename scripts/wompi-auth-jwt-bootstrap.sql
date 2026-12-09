-- Source: supabase/auth commit 3b77d62d71ad810697273a518a48bb0b539be4e6
-- File: migrations/20220531120530_add_auth_jwt_function.up.sql
-- Rendered with Namespace=auth. This preserves the upstream function body.
-- The coordinator checks for an existing compatible definition before running this file.

SELECT json_build_object(
  'current_user', current_user,
  'session_user', session_user,
  'current_user_superuser', COALESCE((SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user), false),
  'roles', json_build_object(
    'postgres', json_build_object(
      'exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'postgres'),
      'rolsuper', COALESCE((SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = 'postgres'), false),
      'rolbypassrls', COALESCE((SELECT rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = 'postgres'), false),
      'rolcanlogin', COALESCE((SELECT rolcanlogin FROM pg_catalog.pg_roles WHERE rolname = 'postgres'), false)
    ),
    'supabase_admin', json_build_object(
      'exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin'),
      'rolsuper', COALESCE((SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin'), false),
      'rolbypassrls', COALESCE((SELECT rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin'), false),
      'rolcanlogin', COALESCE((SELECT rolcanlogin FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin'), false)
    ),
    'supabase_auth_admin', json_build_object(
      'exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin'),
      'rolsuper', COALESCE((SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin'), false),
      'rolbypassrls', COALESCE((SELECT rolbypassrls FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin'), false),
      'rolcanlogin', COALESCE((SELECT rolcanlogin FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin'), false)
    )
  ),
  'postgres_membership', json_build_object(
    'postgres', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'postgres') THEN pg_catalog.pg_has_role('postgres', 'postgres', 'MEMBER') ELSE false END,
    'supabase_admin', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin') THEN pg_catalog.pg_has_role('postgres', 'supabase_admin', 'MEMBER') ELSE false END,
    'supabase_auth_admin', CASE WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin') THEN pg_catalog.pg_has_role('postgres', 'supabase_auth_admin', 'MEMBER') ELSE false END
  ),
  'supabase_admin_member_of_supabase_auth_admin', CASE
    WHEN EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_admin')
      AND EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin')
    THEN pg_catalog.pg_has_role('supabase_admin', 'supabase_auth_admin', 'MEMBER')
    ELSE false
  END,
  'supabase_auth_admin_exists', EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'supabase_auth_admin'),
  'current_user_auth_usage', COALESCE(pg_catalog.has_schema_privilege(current_user, pg_catalog.to_regnamespace('auth'), 'USAGE'), false),
  'current_user_auth_create', COALESCE(pg_catalog.has_schema_privilege(current_user, pg_catalog.to_regnamespace('auth'), 'CREATE'), false),
  'auth_users_owner', (
    SELECT pg_catalog.pg_get_userbyid(class.relowner)
    FROM pg_catalog.pg_class AS class
    JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = class.relnamespace
    WHERE namespace.nspname = 'auth' AND class.relname = 'users' AND class.relkind IN ('r', 'p')
  ),
  'current_user_can_alter_auth_users', CASE
    WHEN COALESCE((SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user), false) THEN true
    WHEN NOT EXISTS (
      SELECT 1
      FROM pg_catalog.pg_class AS class
      JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = class.relnamespace
      WHERE namespace.nspname = 'auth' AND class.relname = 'users' AND class.relkind IN ('r', 'p')
    ) THEN false
    WHEN current_user = (
      SELECT pg_catalog.pg_get_userbyid(class.relowner)
      FROM pg_catalog.pg_class AS class
      JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = class.relnamespace
      WHERE namespace.nspname = 'auth' AND class.relname = 'users' AND class.relkind IN ('r', 'p')
    ) THEN true
    ELSE pg_catalog.pg_has_role(
      current_user,
      (SELECT pg_catalog.pg_get_userbyid(class.relowner)
       FROM pg_catalog.pg_class AS class
       JOIN pg_catalog.pg_namespace AS namespace ON namespace.oid = class.relnamespace
       WHERE namespace.nspname = 'auth' AND class.relname = 'users' AND class.relkind IN ('r', 'p')),
      'USAGE'
    )
    END
)::text;

SET ROLE supabase_auth_admin;

ALTER TABLE auth.users
  ADD COLUMN IF NOT EXISTS email_confirmed_at timestamptz;

CREATE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $function$
  SELECT COALESCE(
    NULLIF(current_setting('request.jwt.claim', true), ''),
    NULLIF(current_setting('request.jwt.claims', true), '')
  )::jsonb
$function$;

RESET ROLE;