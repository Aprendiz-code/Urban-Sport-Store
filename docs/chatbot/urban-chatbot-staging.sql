CREATE TABLE IF NOT EXISTS public.chat_sessions (
  public_id uuid PRIMARY KEY,
  token_hash text NOT NULL,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.chat_messages (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  session_id uuid NOT NULL REFERENCES public.chat_sessions(public_id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('user', 'assistant')),
  content text NOT NULL CHECK (char_length(content) BETWEEN 1 AND 1200),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.chat_rate_counters (
  scope_type text NOT NULL CHECK (scope_type IN ('session', 'ip')),
  scope_key_hash text NOT NULL,
  window_start timestamptz NOT NULL,
  counter integer NOT NULL CHECK (counter >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (scope_type, scope_key_hash, window_start)
);

CREATE TABLE IF NOT EXISTS public.chat_daily_usage (
  usage_date date PRIMARY KEY,
  counter integer NOT NULL CHECK (counter >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.chat_inflight (
  scope_type text NOT NULL CHECK (scope_type IN ('session', 'global')),
  scope_key_hash text NOT NULL,
  counter integer NOT NULL CHECK (counter >= 0),
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (scope_type, scope_key_hash)
);

CREATE INDEX IF NOT EXISTS idx_chat_messages_session_created
  ON public.chat_messages(session_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_chat_sessions_expires_at
  ON public.chat_sessions(expires_at);

ALTER TABLE public.chat_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_rate_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_daily_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_inflight ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.chat_sessions FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.chat_messages FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.chat_rate_counters FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.chat_daily_usage FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.chat_inflight FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON public.chat_sessions TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.chat_messages TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.chat_rate_counters TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.chat_daily_usage TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.chat_inflight TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.chat_messages_id_seq TO service_role;

CREATE OR REPLACE FUNCTION public.chat_create_session(
  p_public_id uuid,
  p_token_hash text,
  p_expires_at timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF coalesce(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized chatbot backend may manage sessions'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.chat_sessions
  WHERE public_id = p_public_id AND expires_at <= now();

  INSERT INTO public.chat_sessions(public_id, token_hash, expires_at)
  VALUES (p_public_id, p_token_hash, p_expires_at)
  ON CONFLICT (public_id) DO NOTHING;

  RETURN EXISTS (
    SELECT 1
    FROM public.chat_sessions
    WHERE public_id = p_public_id
      AND token_hash = p_token_hash
      AND expires_at > now()
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.chat_verify_session(
  p_public_id uuid,
  p_token_hash text,
  p_now timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF coalesce(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized chatbot backend may verify sessions'
      USING ERRCODE = '42501';
  END IF;
  RETURN EXISTS (
    SELECT 1
    FROM public.chat_sessions
    WHERE public_id = p_public_id
      AND token_hash = p_token_hash
      AND expires_at > p_now
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.chat_consume_request_limits(
  p_session_key_hash text,
  p_ip_key_hash text,
  p_now timestamptz,
  p_session_limit integer,
  p_ip_limit integer,
  p_global_limit integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_session_start timestamptz := date_trunc('minute', p_now);
  v_ip_start timestamptz := date_trunc('minute', p_now);
  v_usage_date date := (p_now AT TIME ZONE 'UTC')::date;
  v_session_count integer;
  v_ip_count integer;
  v_global_count integer;
BEGIN
  IF coalesce(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized chatbot backend may consume limits'
      USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.chat_rate_counters(scope_type, scope_key_hash, window_start, counter)
  VALUES ('session', p_session_key_hash, v_session_start, 1)
  ON CONFLICT (scope_type, scope_key_hash, window_start)
  DO UPDATE SET counter = public.chat_rate_counters.counter + 1, updated_at = now()
  RETURNING counter INTO v_session_count;

  INSERT INTO public.chat_rate_counters(scope_type, scope_key_hash, window_start, counter)
  VALUES ('ip', p_ip_key_hash, v_ip_start, 1)
  ON CONFLICT (scope_type, scope_key_hash, window_start)
  DO UPDATE SET counter = public.chat_rate_counters.counter + 1, updated_at = now()
  RETURNING counter INTO v_ip_count;

  INSERT INTO public.chat_daily_usage(usage_date, counter)
  VALUES (v_usage_date, 1)
  ON CONFLICT (usage_date)
  DO UPDATE SET counter = public.chat_daily_usage.counter + 1, updated_at = now()
  RETURNING counter INTO v_global_count;

  DELETE FROM public.chat_rate_counters
  WHERE window_start < p_now - interval '10 minutes';
  DELETE FROM public.chat_daily_usage
  WHERE usage_date < (p_now AT TIME ZONE 'UTC')::date - 7;

  RETURN jsonb_build_object(
    'allowed', v_session_count <= p_session_limit
      AND v_ip_count <= p_ip_limit
      AND v_global_count <= p_global_limit,
    'session_count', v_session_count,
    'ip_count', v_ip_count,
    'global_count', v_global_count
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.chat_begin_request(
  p_scope_type text,
  p_scope_key_hash text,
  p_max_concurrent integer,
  p_now timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_count integer;
BEGIN
  IF coalesce(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized chatbot backend may manage concurrency'
      USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.chat_inflight
  WHERE expires_at <= p_now;

  INSERT INTO public.chat_inflight(scope_type, scope_key_hash, counter, expires_at)
  VALUES (p_scope_type, p_scope_key_hash, 1, p_now + interval '60 seconds')
  ON CONFLICT (scope_type, scope_key_hash)
  DO UPDATE SET counter = public.chat_inflight.counter + 1,
                expires_at = GREATEST(public.chat_inflight.expires_at, p_now + interval '60 seconds')
  RETURNING counter INTO v_count;

  IF v_count > p_max_concurrent THEN
    UPDATE public.chat_inflight
    SET counter = counter - 1
    WHERE scope_type = p_scope_type AND scope_key_hash = p_scope_key_hash;
    RETURN false;
  END IF;
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.chat_end_request(
  p_scope_type text,
  p_scope_key_hash text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF coalesce(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized chatbot backend may manage concurrency'
      USING ERRCODE = '42501';
  END IF;
  UPDATE public.chat_inflight
  SET counter = GREATEST(counter - 1, 0)
  WHERE scope_type = p_scope_type AND scope_key_hash = p_scope_key_hash;
  DELETE FROM public.chat_inflight
  WHERE scope_type = p_scope_type AND scope_key_hash = p_scope_key_hash AND counter = 0;
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.chat_append_message(
  p_public_id uuid,
  p_role text,
  p_content text,
  p_now timestamptz
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_count integer;
BEGIN
  IF coalesce(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized chatbot backend may append messages'
      USING ERRCODE = '42501';
  END IF;
  IF p_role NOT IN ('user', 'assistant') THEN
    RAISE EXCEPTION 'Invalid chat role' USING ERRCODE = '22023';
  END IF;
  IF char_length(p_content) NOT BETWEEN 1 AND 1200 THEN
    RAISE EXCEPTION 'Invalid chat message length' USING ERRCODE = '22023';
  END IF;

  DELETE FROM public.chat_sessions
  WHERE expires_at <= p_now;

  INSERT INTO public.chat_messages(session_id, role, content)
  VALUES (p_public_id, p_role, p_content);

  DELETE FROM public.chat_messages
  WHERE id IN (
    SELECT id
    FROM public.chat_messages
    WHERE session_id = p_public_id
    ORDER BY created_at DESC, id DESC
    OFFSET 10
  );

  SELECT count(*) INTO v_count
  FROM public.chat_messages
  WHERE session_id = p_public_id;
  RETURN v_count;
END;
$$;

REVOKE ALL ON FUNCTION public.chat_create_session(uuid, text, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.chat_verify_session(uuid, text, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.chat_consume_request_limits(text, text, timestamptz, integer, integer, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.chat_begin_request(text, text, integer, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.chat_end_request(text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.chat_append_message(uuid, text, text, timestamptz) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.chat_create_session(uuid, text, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.chat_verify_session(uuid, text, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.chat_consume_request_limits(text, text, timestamptz, integer, integer, integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.chat_begin_request(text, text, integer, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.chat_end_request(text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.chat_append_message(uuid, text, text, timestamptz) TO service_role;
