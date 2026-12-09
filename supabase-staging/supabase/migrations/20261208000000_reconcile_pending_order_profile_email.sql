ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS email text;

UPDATE public.profiles AS profile
SET email = "user".email,
    updated_at = pg_catalog.clock_timestamp()
FROM auth.users AS "user"
WHERE profile.id = "user".id
  AND (profile.email IS DISTINCT FROM "user".email);

CREATE OR REPLACE FUNCTION public.sync_profile_email()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  INSERT INTO public.profiles (id, email, role, is_active, created_at, updated_at)
  VALUES (NEW.id, NEW.email, 'CUSTOMER', true, pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp())
  ON CONFLICT (id) DO UPDATE
  SET email = EXCLUDED.email,
      updated_at = pg_catalog.clock_timestamp();
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.sync_profile_email() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sync_profile_email() TO service_role;

DROP TRIGGER IF EXISTS sync_profile_email_after_auth_user ON auth.users;
CREATE TRIGGER sync_profile_email_after_auth_user
AFTER INSERT OR UPDATE OF email ON auth.users
FOR EACH ROW
EXECUTE FUNCTION public.sync_profile_email();
