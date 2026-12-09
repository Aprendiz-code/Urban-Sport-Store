BEGIN;

CREATE TABLE public.inventory_reconciliation_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE RESTRICT,
  reconciliation_type text NOT NULL
    CHECK (reconciliation_type = 'paid_order_inventory'),
  actor_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text NOT NULL
    CHECK (length(btrim(reason)) BETWEEN 10 AND 500),
  stock_evidence text NOT NULL
    CHECK (length(btrim(stock_evidence)) BETWEEN 20 AND 1000),
  transaction_id text NOT NULL
    CHECK (transaction_id ~ '^[A-Za-z0-9_-]{1,128}$'),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  quantity integer NOT NULL CHECK (quantity > 0),
  stock_before integer NOT NULL CHECK (stock_before >= 0),
  stock_after integer NOT NULL CHECK (stock_after = stock_before - quantity),
  created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
  UNIQUE (order_id, reconciliation_type)
);

CREATE INDEX inventory_reconciliation_audit_product_created_idx
  ON public.inventory_reconciliation_audit (product_id, created_at DESC);

ALTER TABLE public.inventory_reconciliation_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.inventory_reconciliation_audit
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.inventory_reconciliation_audit TO service_role;

CREATE OR REPLACE FUNCTION public.reconcile_paid_order_inventory(
  p_order_id uuid,
  p_expected_transaction_id text,
  p_actor_id uuid,
  p_reason text,
  p_expected_sku text,
  p_expected_stock_before integer,
  p_stock_evidence text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor_role text;
  v_order public.orders%ROWTYPE;
  v_attempt public.payment_attempts%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_item public.order_items%ROWTYPE;
  v_reservation public.inventory_reservations%ROWTYPE;
  v_product public.products%ROWTYPE;
  v_prior public.inventory_reconciliation_audit%ROWTYPE;
  v_event_count integer;
  v_attempt_count integer;
  v_payment_count integer;
  v_item_count integer;
  v_reservation_count integer;
  v_other_active_quantity integer;
  v_updated_count integer;
  v_audit_id uuid;
  v_now timestamptz;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may reconcile paid-order inventory'
      USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL
    OR p_expected_transaction_id IS NULL
    OR p_expected_transaction_id !~ '^[A-Za-z0-9_-]{1,128}$'
    OR p_actor_id IS NULL
    OR p_expected_sku IS NULL
    OR p_expected_sku !~ '^[A-Za-z0-9_-]{1,64}$'
    OR p_expected_stock_before IS NULL
    OR p_expected_stock_before < 1
    OR p_reason IS NULL
    OR length(btrim(p_reason)) NOT BETWEEN 10 AND 500
    OR p_stock_evidence IS NULL
    OR length(btrim(p_stock_evidence)) NOT BETWEEN 20 AND 1000 THEN
    RAISE EXCEPTION 'Invalid paid-order inventory reconciliation request'
      USING ERRCODE = '22023';
  END IF;

  SELECT profile.role
  INTO v_actor_role
  FROM public.profiles AS profile
  WHERE profile.id = p_actor_id
    AND profile.is_active IS TRUE;

  IF NOT FOUND OR v_actor_role NOT IN ('ADMIN', 'OWNER') THEN
    RAISE EXCEPTION 'An active ADMIN or OWNER actor is required'
      USING ERRCODE = '42501';
  END IF;

  SELECT order_row.*
  INTO v_order
  FROM public.orders AS order_row
  WHERE order_row.id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Reconciliation order was not found'
      USING ERRCODE = '55000';
  END IF;

  PERFORM attempt.id
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = v_order.id
  ORDER BY attempt.attempt_number, attempt.id
  FOR UPDATE;

  SELECT pg_catalog.count(*)::integer
  INTO v_attempt_count
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = v_order.id
    AND attempt.status = 'approved'
    AND attempt.transaction_id = p_expected_transaction_id;

  IF v_attempt_count <> 1 THEN
    RAISE EXCEPTION 'Exactly one approved attempt with the expected transaction is required'
      USING ERRCODE = '55000';
  END IF;

  SELECT attempt.*
  INTO v_attempt
  FROM public.payment_attempts AS attempt
  WHERE attempt.order_id = v_order.id
    AND attempt.status = 'approved'
    AND attempt.transaction_id = p_expected_transaction_id
  FOR UPDATE;

  SELECT pg_catalog.count(*)::integer
  INTO v_payment_count
  FROM public.payments AS payment
  WHERE payment.order_id = v_order.id;

  IF v_payment_count <> 1 THEN
    RAISE EXCEPTION 'Exactly one payment is required for reconciliation'
      USING ERRCODE = '55000';
  END IF;

  SELECT payment.*
  INTO v_payment
  FROM public.payments AS payment
  WHERE payment.order_id = v_order.id
  FOR UPDATE;

  PERFORM reservation.id
  FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = v_order.id
  ORDER BY reservation.product_id, reservation.id
  FOR UPDATE;

  PERFORM product.id
  FROM public.products AS product
  JOIN public.order_items AS item ON item.product_id = product.id
  WHERE item.order_id = v_order.id
  ORDER BY product.id
  FOR UPDATE OF product;

  SELECT reconciliation.*
  INTO v_prior
  FROM public.inventory_reconciliation_audit AS reconciliation
  WHERE reconciliation.order_id = v_order.id
    AND reconciliation.reconciliation_type = 'paid_order_inventory'
  FOR UPDATE;

  IF FOUND THEN
    RETURN pg_catalog.jsonb_build_object(
      'status', 'already_reconciled',
      'reconciliation_id', v_prior.id,
      'order_id', v_prior.order_id,
      'product_id', v_prior.product_id,
      'transaction_id', v_prior.transaction_id,
      'quantity', v_prior.quantity,
      'stock_before', v_prior.stock_before,
      'stock_after', v_prior.stock_after
    );
  END IF;

  IF v_order.status <> 'paid'
    OR v_order.total <> 10010
    OR v_order.currency <> 'COP' THEN
    RAISE EXCEPTION 'Order must be paid for exactly 10010 COP'
      USING ERRCODE = '55000';
  END IF;

  IF v_payment.status <> 'approved'
    OR v_payment.payment_provider <> 'wompi'
    OR v_payment.amount <> 10010
    OR v_payment.currency <> 'COP'
    OR v_payment.order_id <> v_order.id THEN
    RAISE EXCEPTION 'Payment must be approved for exactly 10010 COP'
      USING ERRCODE = '55000';
  END IF;

  IF v_attempt.payment_id <> v_payment.id
    OR v_attempt.expected_amount <> 10010
    OR v_attempt.currency <> 'COP'
    OR v_attempt.transaction_id <> p_expected_transaction_id THEN
    RAISE EXCEPTION 'Approved attempt does not match the expected payment transaction'
      USING ERRCODE = '55000';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_event_count
  FROM public.payment_events AS event
  WHERE event.attempt_id = v_attempt.id
    AND event.order_id = v_order.id
    AND event.event_type = 'transaction.updated'
    AND event.provider_status = 'approved'
    AND event.processing_result = 'applied';

  IF v_event_count = 0 THEN
    RAISE EXCEPTION 'An applied approved Wompi event is required as reconciliation evidence'
      USING ERRCODE = '55000';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_item_count
  FROM public.order_items AS item
  WHERE item.order_id = v_order.id;

  IF v_item_count <> 1 THEN
    RAISE EXCEPTION 'Exactly one order item is required for this reconciliation'
      USING ERRCODE = '55000';
  END IF;

  SELECT item.*
  INTO v_item
  FROM public.order_items AS item
  WHERE item.order_id = v_order.id;

  IF v_item.quantity <> 1 OR v_item.sku <> p_expected_sku THEN
    RAISE EXCEPTION 'Order item must match the expected one-unit SKU'
      USING ERRCODE = '55000';
  END IF;

  SELECT pg_catalog.count(*)::integer
  INTO v_reservation_count
  FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = v_order.id;

  IF v_reservation_count <> 1 THEN
    RAISE EXCEPTION 'Exactly one matching inventory reservation is required'
      USING ERRCODE = '55000';
  END IF;

  SELECT reservation.*
  INTO v_reservation
  FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = v_order.id
    AND reservation.product_id = v_item.product_id;

  v_now := pg_catalog.clock_timestamp();
  IF NOT FOUND
    OR v_reservation.status <> 'active'
    OR v_reservation.expires_at > v_now
    OR v_reservation.quantity <> 1 THEN
    RAISE EXCEPTION 'Reservation must match the item, remain active, and be expired'
      USING ERRCODE = '55000';
  END IF;

  SELECT product.*
  INTO v_product
  FROM public.products AS product
  WHERE product.id = v_item.product_id
  FOR UPDATE;

  IF NOT FOUND
    OR v_product.sku <> p_expected_sku
    OR v_product.id <> v_reservation.product_id
    OR v_product.stock <> p_expected_stock_before THEN
    RAISE EXCEPTION 'Product identity or expected stock snapshot does not match'
      USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.audit_logs AS audit
    WHERE audit.entity = 'product'
      AND audit.entity_id_uuid = v_product.id
      AND audit.created_at >= v_order.created_at
      AND audit.before_data ? 'stock'
      AND audit.after_data ? 'stock'
      AND (audit.before_data ->> 'stock') IS DISTINCT FROM (audit.after_data ->> 'stock')
  ) THEN
    RAISE EXCEPTION 'A prior audited product stock change prevents safe reconciliation'
      USING ERRCODE = '55000';
  END IF;

  SELECT COALESCE(pg_catalog.sum(reservation.quantity), 0)::integer
  INTO v_other_active_quantity
  FROM public.inventory_reservations AS reservation
  WHERE reservation.product_id = v_product.id
    AND reservation.order_id <> v_order.id
    AND reservation.status = 'active'
    AND reservation.expires_at > v_now;

  IF v_product.stock - 1 < v_other_active_quantity THEN
    RAISE EXCEPTION 'Reconciliation would leave another active reservation uncovered'
      USING ERRCODE = '55000';
  END IF;

  UPDATE public.products AS product
  SET stock = product.stock - 1
  WHERE product.id = v_product.id
    AND product.stock = p_expected_stock_before
    AND product.stock - 1 >= v_other_active_quantity;
  GET DIAGNOSTICS v_updated_count = ROW_COUNT;
  IF v_updated_count <> 1 THEN
    RAISE EXCEPTION 'Product stock changed during reconciliation'
      USING ERRCODE = '40001';
  END IF;

  UPDATE public.inventory_reservations AS reservation
  SET status = 'consumed'
  WHERE reservation.id = v_reservation.id
    AND reservation.order_id = v_order.id
    AND reservation.product_id = v_product.id
    AND reservation.quantity = 1
    AND reservation.status = 'active'
    AND reservation.expires_at <= v_now;
  GET DIAGNOSTICS v_updated_count = ROW_COUNT;
  IF v_updated_count <> 1 THEN
    RAISE EXCEPTION 'Reservation changed during reconciliation'
      USING ERRCODE = '40001';
  END IF;

  INSERT INTO public.inventory_reconciliation_audit (
    order_id, reconciliation_type, actor_id, reason, stock_evidence,
    transaction_id, product_id, quantity, stock_before, stock_after
  )
  VALUES (
    v_order.id, 'paid_order_inventory', p_actor_id, btrim(p_reason),
    btrim(p_stock_evidence), v_attempt.transaction_id, v_product.id, 1,
    v_product.stock, v_product.stock - 1
  )
  RETURNING id INTO v_audit_id;

  RETURN pg_catalog.jsonb_build_object(
    'status', 'reconciled',
    'reconciliation_id', v_audit_id,
    'order_id', v_order.id,
    'product_id', v_product.id,
    'transaction_id', v_attempt.transaction_id,
    'quantity', 1,
    'stock_before', v_product.stock,
    'stock_after', v_product.stock - 1
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.reconcile_paid_order_inventory(
  uuid, text, uuid, text, text, integer, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reconcile_paid_order_inventory(
  uuid, text, uuid, text, text, integer, text
) TO service_role;

COMMIT;
