BEGIN;

ALTER TABLE public.payment_attempts
	ADD COLUMN provider_session_id text,
	ADD COLUMN provider_session_type text,
	ADD COLUMN provider_session_expires_at timestamptz,
	ADD CONSTRAINT payment_attempts_provider_session_id_key
		UNIQUE (provider_session_id),
	ADD CONSTRAINT payment_attempts_provider_session_fields_check
		CHECK (
			(
				provider_session_id IS NULL
				AND provider_session_type IS NULL
				AND provider_session_expires_at IS NULL
			)
			OR (
				provider_session_id IS NOT NULL
				AND provider_session_id ~ '^[A-Za-z0-9_-]{1,128}$'
				AND provider_session_type IS NOT NULL
				AND provider_session_type = 'payment_link'
				AND provider_session_expires_at IS NOT NULL
			)
		),
	ADD CONSTRAINT payment_attempts_provider_session_ready_check
		CHECK (
			session_state IS DISTINCT FROM 'ready'
			OR provider_session_id IS NULL
			OR (
				provider_session_type IS NOT NULL
				AND provider_session_type = 'payment_link'
				AND provider_session_expires_at IS NOT NULL
				AND checkout_expires_at IS NOT NULL
				AND provider_session_expires_at = checkout_expires_at
			)
		);

CREATE OR REPLACE FUNCTION public.complete_payment_session_with_provider_session(
	p_attempt_id uuid,
	p_claim_token uuid,
	p_outcome text,
	p_transaction_id text,
	p_checkout_url text,
	p_expires_at timestamptz,
	p_provider_session_id text,
	p_provider_session_type text,
	p_provider_session_expires_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
	v_result jsonb;
	v_constraint_name text;
	v_order_id uuid;
	v_existing_provider_session_id text;
	v_existing_provider_session_type text;
	v_existing_provider_session_expires_at timestamptz;
	v_updated_count integer;
BEGIN
	IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
		RAISE EXCEPTION 'Only the authorized backend may complete provider sessions'
			USING ERRCODE = '42501';
	END IF;

	IF p_attempt_id IS NULL
		OR p_claim_token IS NULL
		OR p_outcome IS NULL
		OR p_outcome NOT IN ('ready', 'retryable', 'outcome_unknown', 'failed')
		OR (
			p_provider_session_id IS NULL
			AND (
				p_provider_session_type IS NOT NULL
				OR p_provider_session_expires_at IS NOT NULL
			)
		)
		OR (
			p_provider_session_id IS NOT NULL
			AND (
				p_provider_session_id !~ '^[A-Za-z0-9_-]{1,128}$'
				OR p_provider_session_type IS DISTINCT FROM 'payment_link'
				OR p_provider_session_expires_at IS NULL
			)
		)
		OR (
			p_outcome = 'ready'
			AND (
				p_provider_session_id IS NULL
				OR p_provider_session_expires_at IS DISTINCT FROM p_expires_at
			)
		)
		OR (
			p_outcome NOT IN ('ready', 'outcome_unknown')
			AND p_provider_session_id IS NOT NULL
		) THEN
		RETURN pg_catalog.jsonb_build_object(
			'status', 'conflict',
			'reason', 'invalid_provider_session'
		);
	END IF;

	SELECT attempt.order_id
	INTO v_order_id
	FROM public.payment_attempts AS attempt
	WHERE attempt.id = p_attempt_id;

	IF NOT FOUND THEN
		RETURN pg_catalog.jsonb_build_object(
			'status', 'conflict',
			'reason', 'claim_obsolete'
		);
	END IF;

	PERFORM pg_catalog.pg_advisory_xact_lock(
		pg_catalog.hashtextextended(v_order_id::text, 120120)
	);

	PERFORM order_row.id
	FROM public.orders AS order_row
	WHERE order_row.id = v_order_id
	FOR UPDATE;

	IF NOT FOUND THEN
		RETURN pg_catalog.jsonb_build_object(
			'status', 'conflict',
			'reason', 'order_unavailable'
		);
	END IF;

	PERFORM attempt.id
	FROM public.payment_attempts AS attempt
	WHERE attempt.order_id = v_order_id
	ORDER BY attempt.attempt_number, attempt.id
	FOR UPDATE;

	SELECT
		attempt.provider_session_id,
		attempt.provider_session_type,
		attempt.provider_session_expires_at
	INTO
		v_existing_provider_session_id,
		v_existing_provider_session_type,
		v_existing_provider_session_expires_at
	FROM public.payment_attempts AS attempt
	WHERE attempt.id = p_attempt_id
		AND attempt.order_id = v_order_id;

	IF NOT FOUND THEN
		RETURN pg_catalog.jsonb_build_object(
			'status', 'conflict',
			'reason', 'claim_obsolete'
		);
	END IF;

	IF v_existing_provider_session_id IS NOT NULL
		AND p_provider_session_id IS NOT NULL
		AND (
			v_existing_provider_session_id IS DISTINCT FROM p_provider_session_id
			OR v_existing_provider_session_type IS DISTINCT FROM p_provider_session_type
			OR v_existing_provider_session_expires_at
				IS DISTINCT FROM p_provider_session_expires_at
		) THEN
		RETURN pg_catalog.jsonb_build_object(
			'status', 'conflict',
			'reason', 'provider_session_mismatch'
		);
	END IF;

	BEGIN
		v_result := public.complete_payment_session(
			p_attempt_id,
			p_claim_token,
			p_outcome,
			p_transaction_id,
			p_checkout_url,
			p_expires_at
		);

		IF (v_result ->> 'status') IN ('ready', 'outcome_unknown')
			AND p_provider_session_id IS NOT NULL THEN
			UPDATE public.payment_attempts
			SET provider_session_id = p_provider_session_id,
					provider_session_type = p_provider_session_type,
					provider_session_expires_at = p_provider_session_expires_at,
					updated_at = pg_catalog.clock_timestamp()
			WHERE id = p_attempt_id
				AND session_state = (v_result ->> 'status');

			GET DIAGNOSTICS v_updated_count = ROW_COUNT;
			IF v_updated_count <> 1 THEN
				RAISE EXCEPTION 'Provider session was not persisted for the payment attempt'
					USING ERRCODE = '40001';
			END IF;
		END IF;

		RETURN v_result;
	EXCEPTION
		WHEN unique_violation THEN
			GET STACKED DIAGNOSTICS v_constraint_name = CONSTRAINT_NAME;
			IF v_constraint_name <> 'payment_attempts_provider_session_id_key' THEN
				RAISE;
			END IF;

			RETURN pg_catalog.jsonb_build_object(
				'status', 'conflict',
				'reason', 'provider_session_already_recorded'
			);
	END;
END;
$function$;

REVOKE ALL ON FUNCTION public.complete_payment_session_with_provider_session(
	uuid, uuid, text, text, text, timestamptz, text, text, timestamptz
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.complete_payment_session_with_provider_session(
	uuid, uuid, text, text, text, timestamptz, text, text, timestamptz
) TO service_role;

CREATE OR REPLACE FUNCTION public.lookup_payment_link_session(
	p_provider_session_id text,
	p_expected_user_id uuid DEFAULT NULL,
	p_expected_order_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
	v_attempt public.payment_attempts%ROWTYPE;
	v_order public.orders%ROWTYPE;
	v_payment public.payments%ROWTYPE;
BEGIN
	IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
		RAISE EXCEPTION 'Only the authorized backend may look up payment-link sessions'
			USING ERRCODE = '42501';
	END IF;

	IF p_provider_session_id IS NULL
		OR p_provider_session_id !~ '^[A-Za-z0-9_-]{1,128}$' THEN
		RETURN pg_catalog.jsonb_build_object('status', 'unmatched');
	END IF;

	SELECT attempt.*
	INTO v_attempt
	FROM public.payment_attempts AS attempt
	WHERE attempt.provider_session_id = p_provider_session_id
		AND attempt.provider_session_type = 'payment_link'
		AND attempt.session_state IN ('ready', 'outcome_unknown', 'voided')
		AND attempt.status IN (
			'created', 'pending', 'approved', 'rejected', 'error', 'expired', 'voided'
		);

	IF NOT FOUND THEN
		RETURN pg_catalog.jsonb_build_object('status', 'unmatched');
	END IF;

	SELECT order_row.*
	INTO v_order
	FROM public.orders AS order_row
	WHERE order_row.id = v_attempt.order_id
		AND order_row.status IN ('pending_payment', 'cancelled', 'paid', 'payment_review')
		AND (p_expected_user_id IS NULL OR order_row.user_id = p_expected_user_id)
		AND (p_expected_order_id IS NULL OR order_row.id = p_expected_order_id);

	IF NOT FOUND THEN
		RETURN pg_catalog.jsonb_build_object('status', 'unmatched');
	END IF;

	SELECT payment.*
	INTO v_payment
	FROM public.payments AS payment
	WHERE payment.id = v_attempt.payment_id
		AND payment.order_id = v_attempt.order_id
		AND payment.status IN ('pending', 'approved', 'rejected', 'error', 'voided')
		AND v_attempt.expected_amount = payment.amount
		AND v_attempt.currency = payment.currency
		AND payment.amount = v_order.total
		AND payment.currency = v_order.currency;

	IF NOT FOUND THEN
		RETURN pg_catalog.jsonb_build_object('status', 'unmatched');
	END IF;

	RETURN pg_catalog.jsonb_build_object(
		'status', 'matched',
		'attempt_id', v_attempt.id,
		'order_id', v_order.id,
		'user_id', v_order.user_id,
		'payment_id', v_payment.id,
		'reference', v_attempt.reference,
		'expected_amount', v_attempt.expected_amount,
		'currency', v_attempt.currency,
		'transaction_id', v_attempt.transaction_id,
		'attempt_status', v_attempt.status,
		'session_state', v_attempt.session_state,
		'order_status', v_order.status,
		'payment_status', v_payment.status,
		'provider_session_type', v_attempt.provider_session_type,
		'provider_session_expires_at', v_attempt.provider_session_expires_at
	);
END;
$function$;

REVOKE ALL ON FUNCTION public.lookup_payment_link_session(text, uuid, uuid)
	FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.lookup_payment_link_session(text, uuid, uuid)
	TO service_role;

COMMIT;
