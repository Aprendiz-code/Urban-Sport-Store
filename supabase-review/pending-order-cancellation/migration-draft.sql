BEGIN;

CREATE OR REPLACE FUNCTION public.cancel_pending_order(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_status text;
  v_updated_orders integer;
  v_released_reservations integer;
BEGIN
  IF COALESCE(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Only the authorized backend may cancel pending orders'
      USING ERRCODE = '42501';
  END IF;

  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'An order ID is required'
      USING ERRCODE = '22023';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_order_id::text, 120120)
  );

  SELECT order_row.status::text
  INTO v_status
  FROM public.orders AS order_row
  WHERE order_row.id = p_order_id
  FOR UPDATE;

  IF NOT FOUND OR v_status <> 'pending_payment' THEN
    RAISE EXCEPTION 'Only pending_payment orders can be cancelled'
      USING ERRCODE = '55000';
  END IF;

  PERFORM reservation.id
  FROM public.inventory_reservations AS reservation
  WHERE reservation.order_id = p_order_id
    AND reservation.status = 'active'
  ORDER BY reservation.product_id, reservation.id
  FOR UPDATE;

  UPDATE public.orders
  SET status = 'cancelled'
  WHERE id = p_order_id
    AND status = 'pending_payment';
  GET DIAGNOSTICS v_updated_orders = ROW_COUNT;

  IF v_updated_orders <> 1 THEN
    RAISE EXCEPTION 'Order state changed during cancellation'
      USING ERRCODE = '40001';
  END IF;

  UPDATE public.inventory_reservations
  SET status = 'released'
  WHERE order_id = p_order_id
    AND status = 'active';
  GET DIAGNOSTICS v_released_reservations = ROW_COUNT;

  RETURN pg_catalog.jsonb_build_object(
    'id', p_order_id,
    'status', 'cancelled',
    'released_reservations', v_released_reservations
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.cancel_pending_order(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cancel_pending_order(uuid)
  TO service_role;

COMMENT ON FUNCTION public.cancel_pending_order(uuid) IS
  'Service-role-only cancellation for a pending order; end-user ownership must be verified by the API handler.';

COMMIT;
