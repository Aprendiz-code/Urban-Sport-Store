-- Source: supabase/auth commit 3b77d62d71ad810697273a518a48bb0b539be4e6
-- File: migrations/20220531120530_add_auth_jwt_function.up.sql
-- Rendered with Namespace=auth. This preserves the upstream function body.
-- The coordinator checks for an existing compatible definition before running this file.

SET ROLE supabase_auth_admin;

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