DO $test$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'profiles' AND column_name = 'email'
  ) THEN
    RAISE EXCEPTION 'public.profiles.email is missing';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.profiles AS profile
    JOIN auth.users AS "user" ON "user".id = profile.id
    WHERE profile.is_active IS TRUE
      AND (profile.email IS NULL OR profile.email IS DISTINCT FROM "user".email)
  ) THEN
    RAISE EXCEPTION 'active profile email is not reconciled with auth.users';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgname = 'sync_profile_email_after_auth_user'
      AND tgrelid = 'auth.users'::regclass
      AND NOT tgisinternal
  ) THEN
    RAISE EXCEPTION 'auth profile email sync trigger is missing';
  END IF;
END
$test$;

ROLLBACK;
