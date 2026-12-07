BEGIN;

CREATE OR REPLACE FUNCTION public.cancel_pending_order(
	p_order_id uuid,
	p_user_id uuid,
	p_provider_verifications jsonb DEFAULT '[]'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
	v_order public.orders%ROWTYPE;
	v_attempt public.payment_attempts%ROWTYPE;
	v_evidence jsonb;
	v_now timestamptz := pg_catalog.clock_timestamp();
	v_expected_links integer;
	v_evidence_count integer;
	v_distinct_evidence_count integer;
	v_verified_at timestamptz;
	v_released_reservations integer;
BEGIN
	IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
		RAISE EXCEPTION 'Only the authorized backend may cancel pending orders'
			USING ERRCODE = '42501';
	END IF;

	IF p_order_id IS NULL OR p_user_id IS NULL
		 OR p_provider_verifications IS NULL
		 OR pg_catalog.jsonb_typeof(p_provider_verifications) IS DISTINCT FROM 'array' THEN
		RETURN pg_catalog.jsonb_build_object('status', 'invalid_request');
	END IF;

	PERFORM pg_catalog.pg_advisory_xact_lock(
		pg_catalog.hashtextextended(p_order_id::text, 120120)
	);

	SELECT order_row.*
	INTO v_order
	FROM public.orders AS order_row
	WHERE order_row.id = p_order_id
		AND order_row.user_id = p_user_id
	FOR UPDATE;

	IF NOT FOUND THEN
		RETURN pg_catalog.jsonb_build_object('status', 'not_found_or_not_owned');
	END IF;

	IF v_order.status = 'cancelled' THEN
		RETURN pg_catalog.jsonb_build_object(
			'status', 'cancelled',
			'id', v_order.id,
			'released_reservations', 0
		);
	END IF;

	IF v_order.status <> 'pending_payment' THEN
		RETURN pg_catalog.jsonb_build_object('status', 'state_conflict');
	END IF;

	PERFORM attempt.id
	FROM public.payment_attempts AS attempt
	WHERE attempt.order_id = p_order_id
	ORDER BY attempt.attempt_number, attempt.id
	FOR UPDATE;

	PERFORM payment.id
	FROM public.payments AS payment
	WHERE payment.order_id = p_order_id
	ORDER BY payment.id
	FOR UPDATE;

	PERFORM reservation.id
	FROM public.inventory_reservations AS reservation
	WHERE reservation.order_id = p_order_id
	ORDER BY reservation.product_id, reservation.id
	FOR UPDATE;

	IF EXISTS (
		SELECT 1
		FROM public.payments AS payment
		WHERE payment.order_id = p_order_id
			AND payment.status = 'approved'
	) OR EXISTS (
		SELECT 1
		FROM public.payment_attempts AS attempt
		WHERE attempt.order_id = p_order_id
			AND attempt.status = 'approved'
	) THEN
		RETURN pg_catalog.jsonb_build_object('status', 'payment_approved');
	END IF;

	SELECT pg_catalog.count(*)::integer
	INTO v_expected_links
	FROM public.payment_attempts AS attempt
	WHERE attempt.order_id = p_order_id
		AND attempt.provider_session_id IS NOT NULL;

	SELECT pg_catalog.count(*)::integer,
				 pg_catalog.count(DISTINCT evidence.value ->> 'provider_session_id')::integer
	INTO v_evidence_count, v_distinct_evidence_count
	FROM pg_catalog.jsonb_array_elements(p_provider_verifications) AS evidence(value);

	IF v_evidence_count <> v_distinct_evidence_count
		 OR v_evidence_count <> v_expected_links THEN
		RETURN pg_catalog.jsonb_build_object('status', 'payment_link_unknown');
	END IF;

	FOR v_attempt IN
		SELECT attempt.*
		FROM public.payment_attempts AS attempt
		WHERE attempt.order_id = p_order_id
		ORDER BY attempt.attempt_number, attempt.id
	LOOP
		IF v_attempt.transaction_id IS NOT NULL
			 AND v_attempt.provider_session_id IS NULL THEN
			RETURN pg_catalog.jsonb_build_object('status', 'payment_link_unknown');
		END IF;

		IF v_attempt.provider_session_id IS NOT NULL THEN
			SELECT evidence.value
			INTO v_evidence
			FROM pg_catalog.jsonb_array_elements(p_provider_verifications) AS evidence(value)
			WHERE evidence.value ->> 'provider_session_id' = v_attempt.provider_session_id;

			IF NOT FOUND
				 OR pg_catalog.jsonb_typeof(v_evidence) IS DISTINCT FROM 'object'
				 OR pg_catalog.jsonb_typeof(v_evidence -> 'link_active') IS DISTINCT FROM 'boolean'
				 OR pg_catalog.jsonb_typeof(v_evidence -> 'transactions_terminal') IS DISTINCT FROM 'boolean'
				 OR v_evidence ->> 'provider_session_id' IS DISTINCT FROM v_attempt.provider_session_id
				 OR v_evidence ->> 'reference' IS DISTINCT FROM v_attempt.reference THEN
				RETURN pg_catalog.jsonb_build_object('status', 'payment_link_unknown');
			END IF;

			IF v_evidence -> 'link_active' = 'true'::jsonb THEN
				RETURN pg_catalog.jsonb_build_object('status', 'payment_link_active');
			END IF;

			IF v_evidence -> 'link_active' IS DISTINCT FROM 'false'::jsonb
				 OR v_evidence -> 'transactions_terminal' IS DISTINCT FROM 'true'::jsonb THEN
				RETURN pg_catalog.jsonb_build_object('status', 'payment_link_unknown');
			END IF;

			BEGIN
				v_verified_at := (v_evidence ->> 'verified_at')::timestamptz;
			EXCEPTION WHEN OTHERS THEN
				RETURN pg_catalog.jsonb_build_object('status', 'payment_link_unknown');
			END;

			IF v_verified_at IS NULL
				 OR v_verified_at > v_now
				 OR v_verified_at < v_now - interval '2 minutes' THEN
				RETURN pg_catalog.jsonb_build_object('status', 'payment_link_unknown');
			END IF;
		ELSIF v_attempt.session_state IN ('creating', 'ready', 'outcome_unknown')
			 OR v_attempt.status IN ('pending', 'approved')
			 AND v_attempt.session_state NOT IN ('failed', 'voided') THEN
			RETURN pg_catalog.jsonb_build_object('status', 'payment_link_unknown');
		END IF;
	END LOOP;

	UPDATE public.payment_attempts AS attempt
	SET status = CASE
				WHEN attempt.provider_session_id IS NULL THEN 'expired'
				ELSE 'voided'
			END,
			session_state = CASE
				WHEN attempt.provider_session_id IS NOT NULL THEN 'voided'
				ELSE attempt.session_state
			END,
			session_claim_token = NULL,
			session_claim_expires_at = NULL,
			checkout_url = NULL,
			checkout_expires_at = NULL,
			session_error_code = CASE
				WHEN attempt.provider_session_id IS NOT NULL THEN 'provider_voided'
				ELSE attempt.session_error_code
			END,
			updated_at = v_now
	WHERE attempt.order_id = p_order_id
		AND attempt.status IN ('created', 'pending');

	UPDATE public.payments AS payment
	SET status = 'voided'
	WHERE payment.order_id = p_order_id
		AND payment.status = 'pending';

	UPDATE public.inventory_reservations AS reservation
	SET status = 'released'
	WHERE reservation.order_id = p_order_id
		AND reservation.status = 'active';
	GET DIAGNOSTICS v_released_reservations = ROW_COUNT;

	UPDATE public.orders AS order_row
	SET status = 'cancelled',
			updated_at = v_now
	WHERE order_row.id = p_order_id
		AND order_row.user_id = p_user_id
		AND order_row.status = 'pending_payment';

	IF NOT FOUND THEN
		RAISE EXCEPTION 'Order state changed during cancellation'
			USING ERRCODE = '40001';
	END IF;

	RETURN pg_catalog.jsonb_build_object(
		'status', 'cancelled',
		'id', p_order_id,
		'released_reservations', v_released_reservations
	);
END;
$function$;

REVOKE ALL ON FUNCTION public.cancel_pending_order(uuid, uuid, jsonb)
	FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_pending_order(uuid, uuid, jsonb)
	TO service_role;

COMMENT ON FUNCTION public.cancel_pending_order(uuid, uuid, jsonb) IS
	'Cancels an owned pending order only after server-side Wompi link deactivation and exhaustive transaction verification; preserves payment and reservation history.';

COMMIT;
