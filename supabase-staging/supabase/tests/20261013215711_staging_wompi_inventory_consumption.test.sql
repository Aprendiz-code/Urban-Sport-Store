BEGIN;

DO $assertions$
DECLARE
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_coverage_order_id uuid := pg_catalog.gen_random_uuid();
  v_order_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_product_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_payment_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_attempt_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_references text[] := ARRAY[
    'inventory-test-approved',
    'inventory-test-expired',
    'inventory-test-short-stock',
    'inventory-test-declined',
    'inventory-test-cancelled'
  ];
  v_fingerprint text;
  v_result text;
  v_order_status text;
  v_payment_status text;
  v_attempt_status text;
  v_reservation_status text;
  v_stock integer;
  v_second_stock integer;
  v_function_definition text;
  i integer;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.inventory_reservations'::regclass
      AND conname = 'inventory_reservations_status_check'
      AND pg_catalog.strpos(pg_catalog.pg_get_constraintdef(oid), 'consumed') > 0
  ) THEN
    RAISE EXCEPTION 'Inventory reservation status must allow consumed';
  END IF;

  SELECT pg_catalog.pg_get_functiondef(
    'public.process_verified_wompi_event(text,text,text,text,text,text,numeric,text,timestamp with time zone)'::regprocedure
  ) INTO v_function_definition;
  IF pg_catalog.strpos(v_function_definition, 'ON CONFLICT DO NOTHING') = 0
    OR pg_catalog.strpos(v_function_definition, 'ORDER BY reservation.product_id, reservation.id') = 0
    OR pg_catalog.strpos(v_function_definition, 'ORDER BY product.id') = 0
    OR pg_catalog.strpos(v_function_definition, 'FOR UPDATE OF product') = 0
    OR pg_catalog.strpos(v_function_definition, 'SET stock = product.stock - item.quantity') = 0
    OR pg_catalog.strpos(v_function_definition, 'SET status = ''consumed''') = 0
    OR pg_catalog.strpos(v_function_definition, 'SET status = ''released''') = 0
    OR pg_catalog.strpos(v_function_definition, 'SET status = ''payment_review''') = 0 THEN
    RAISE EXCEPTION 'Final migration chain did not leave inventory-consuming event function installed';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'inventory-consumption-' || v_user_id::text || '@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id,
    'Inventory consumption test category',
    'inventory-consumption-' || v_category_id::text,
    true
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active
  )
  VALUES
    (v_product_ids[1], v_category_id, 'inv-approved-' || v_product_ids[1]::text, 'Approved item', 'Test', 1000, 'INV-APPROVED-' || v_product_ids[1]::text, 10, true),
    (v_product_ids[2], v_category_id, 'inv-expired-' || v_product_ids[2]::text, 'Expired item', 'Test', 1000, 'INV-EXPIRED-' || v_product_ids[2]::text, 10, true),
    (v_product_ids[3], v_category_id, 'inv-short-a-' || v_product_ids[3]::text, 'Short stock A', 'Test', 1000, 'INV-SHORT-A-' || v_product_ids[3]::text, 10, true),
    (v_product_ids[4], v_category_id, 'inv-short-b-' || v_product_ids[4]::text, 'Short stock B', 'Test', 1000, 'INV-SHORT-B-' || v_product_ids[4]::text, 10, true),
    (v_product_ids[5], v_category_id, 'inv-declined-' || v_product_ids[5]::text, 'Declined item', 'Test', 1000, 'INV-DECLINED-' || v_product_ids[5]::text, 10, true),
    (v_product_ids[6], v_category_id, 'inv-cancelled-' || v_product_ids[6]::text, 'Cancelled item', 'Test', 1000, 'INV-CANCELLED-' || v_product_ids[6]::text, 10, true),
    (v_product_ids[7], v_category_id, 'inv-approved-second-' || v_product_ids[7]::text, 'Approved second item', 'Test', 1000, 'INV-APPROVED-SECOND-' || v_product_ids[7]::text, 10, true);

  FOR i IN 1..5 LOOP
    INSERT INTO public.orders (
      id, order_number, user_id, email, customer_name, phone, status, expires_at,
      currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
      shipping_address, idempotency_key, request_hash
    )
    VALUES (
      v_order_ids[i], 'INV-CONSUMPTION-' || i || '-' || v_order_ids[i]::text,
      v_user_id, 'inventory-consumption@example.invalid', 'Test Customer', '3000000000',
      'pending_payment', pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', CASE WHEN i = 1 THEN 5000 ELSE 1000 END, 0, 0,
      CASE WHEN i = 1 THEN 5000 ELSE 1000 END, 'local',
      '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
      pg_catalog.gen_random_uuid(), pg_catalog.repeat('a', 64)
    );
  END LOOP;

  INSERT INTO public.orders (
    id, order_number, user_id, email, customer_name, phone, status, expires_at,
    currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
    shipping_address, idempotency_key, request_hash
  )
  VALUES (
    v_coverage_order_id, 'INV-COVERAGE-' || v_coverage_order_id::text,
    v_user_id, 'inventory-coverage@example.invalid', 'Test Customer', '3000000000',
    'pending_payment', pg_catalog.clock_timestamp() + interval '24 hours',
    'COP', 2000, 0, 0, 2000, 'local',
    '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
    pg_catalog.gen_random_uuid(), pg_catalog.repeat('b', 64)
  );

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity, unit_price, total_price
  )
  VALUES
    (v_order_ids[1], v_product_ids[1], 'Approved item', 'INV-APPROVED', 2, 1000, 2000),
    (v_order_ids[1], v_product_ids[7], 'Approved second item', 'INV-APPROVED-SECOND', 3, 1000, 3000),
    (v_order_ids[2], v_product_ids[2], 'Expired item', 'INV-EXPIRED', 1, 1000, 1000),
    (v_order_ids[3], v_product_ids[3], 'Short stock A', 'INV-SHORT-A', 1, 1000, 1000),
    (v_order_ids[3], v_product_ids[4], 'Short stock B', 'INV-SHORT-B', 1, 1000, 1000),
    (v_order_ids[4], v_product_ids[5], 'Declined item', 'INV-DECLINED', 1, 1000, 1000),
    (v_order_ids[5], v_product_ids[6], 'Cancelled item', 'INV-CANCELLED', 1, 1000, 1000),
    (v_coverage_order_id, v_product_ids[1], 'Coverage item', 'INV-COVERAGE', 2, 1000, 2000);

  INSERT INTO public.inventory_reservations (
    order_id, product_id, quantity, status, expires_at
  )
  VALUES
    (v_order_ids[1], v_product_ids[1], 2, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_ids[1], v_product_ids[7], 3, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_ids[2], v_product_ids[2], 1, 'active', pg_catalog.clock_timestamp() - interval '1 minute'),
    (v_order_ids[3], v_product_ids[3], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_ids[3], v_product_ids[4], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_ids[4], v_product_ids[5], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_ids[5], v_product_ids[6], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_coverage_order_id, v_product_ids[1], 2, 'active', pg_catalog.clock_timestamp() + interval '20 minutes');

  INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
  SELECT v_payment_ids[generated_index], v_order_ids[generated_index], 'local', 'pending', 1000, 'COP'
  FROM generate_series(1, 5) AS series(generated_index);
  UPDATE public.payments SET amount = 5000 WHERE id = v_payment_ids[1];

  INSERT INTO public.payment_attempts (
    id, order_id, payment_id, reference, attempt_number, status, expected_amount, currency
  )
  SELECT v_attempt_ids[generated_index], v_order_ids[generated_index], v_payment_ids[generated_index], v_references[generated_index], 1, 'pending', 1000, 'COP'
  FROM generate_series(1, 5) AS series(generated_index);
  UPDATE public.payment_attempts SET expected_amount = 5000 WHERE id = v_attempt_ids[1];

  UPDATE public.products
  SET stock = 0
  WHERE id = v_product_ids[4];

  PERFORM pg_catalog.set_config(
    'request.jwt.claims',
    '{"role":"service_role"}',
    true
  );

  v_fingerprint := pg_catalog.encode(extensions.digest('inventory-approved-once', 'sha256'), 'hex');
  v_result := public.process_verified_wompi_event(
    v_fingerprint, 'inventory-event-approved', v_references[1], 'inventory-tx-approved',
    'transaction.updated', 'approved', 5000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_ids[1];
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_ids[1];
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_ids[1];
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[1] AND product_id = v_product_ids[1];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[1];
  SELECT stock INTO v_second_stock FROM public.products WHERE id = v_product_ids[7];
  IF v_result <> 'applied' OR v_order_status <> 'paid' OR v_payment_status <> 'approved'
    OR v_attempt_status <> 'approved' OR v_reservation_status <> 'consumed'
    OR v_stock <> 8 OR v_second_stock <> 7
    OR (SELECT count(*) FROM public.inventory_reservations WHERE order_id = v_order_ids[1] AND status = 'consumed') <> 2
    OR (SELECT count(*) FROM public.inventory_reservations WHERE product_id = v_product_ids[1] AND status = 'active' AND expires_at > pg_catalog.clock_timestamp()) <> 1
    OR v_stock < (SELECT pg_catalog.sum(quantity) FROM public.inventory_reservations WHERE product_id = v_product_ids[1] AND status = 'active' AND expires_at > pg_catalog.clock_timestamp()) THEN
    RAISE EXCEPTION 'A valid approval must decrement each line quantity, consume its reservations, and preserve coverage for other active reservations';
  END IF;

  v_result := public.process_verified_wompi_event(
    v_fingerprint, 'inventory-event-approved', v_references[1], 'inventory-tx-approved',
    'transaction.updated', 'approved', 5000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[1];
  SELECT stock INTO v_second_stock FROM public.products WHERE id = v_product_ids[7];
  IF v_result <> 'duplicate' OR v_stock <> 8 OR v_second_stock <> 7
    OR (SELECT status FROM public.orders WHERE id = v_order_ids[1]) <> 'paid'
    OR (SELECT status FROM public.payments WHERE id = v_payment_ids[1]) <> 'approved'
    OR (SELECT status FROM public.payment_attempts WHERE id = v_attempt_ids[1]) <> 'approved'
    OR (SELECT count(*) FROM public.inventory_reservations WHERE order_id = v_order_ids[1] AND status = 'consumed') <> 2 THEN
    RAISE EXCEPTION 'A duplicate approval must not decrement stock twice';
  END IF;

  v_result := public.process_verified_wompi_event(
    pg_catalog.encode(extensions.digest('inventory-approved-second-event', 'sha256'), 'hex'),
    'inventory-event-approved-second', v_references[1], 'inventory-tx-approved',
    'transaction.updated', 'approved', 5000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[1];
  SELECT stock INTO v_second_stock FROM public.products WHERE id = v_product_ids[7];
  IF v_result <> 'stale' OR v_stock <> 8 OR v_second_stock <> 7 THEN
    RAISE EXCEPTION 'A second distinct approval event must not decrement stock again';
  END IF;

  v_result := public.process_verified_wompi_event(
    pg_catalog.encode(extensions.digest('inventory-expired', 'sha256'), 'hex'),
    'inventory-event-expired', v_references[2], 'inventory-tx-expired',
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_ids[2];
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_ids[2];
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_ids[2];
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[2];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[2];
  IF v_result <> 'review_required' OR v_order_status <> 'payment_review'
    OR v_payment_status <> 'approved' OR v_attempt_status <> 'approved'
    OR v_reservation_status <> 'released' OR v_stock <> 10 THEN
    RAISE EXCEPTION 'An expired reservation must require review, release unconsumed reservations, and not decrement stock';
  END IF;

  v_result := public.process_verified_wompi_event(
    pg_catalog.encode(extensions.digest('inventory-insufficient-stock', 'sha256'), 'hex'),
    'inventory-event-insufficient-stock', v_references[3], 'inventory-tx-insufficient-stock',
    'transaction.updated', 'approved', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_ids[3];
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_ids[3];
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_ids[3];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[3];
  IF v_result <> 'review_required' OR v_order_status <> 'payment_review'
    OR v_payment_status <> 'approved' OR v_attempt_status <> 'approved' OR v_stock <> 10
    OR (SELECT stock FROM public.products WHERE id = v_product_ids[4]) <> 0
    OR (SELECT count(*) FROM public.inventory_reservations WHERE order_id = v_order_ids[3] AND status = 'active') <> 0
    OR (SELECT count(*) FROM public.inventory_reservations WHERE order_id = v_order_ids[3] AND status = 'released') <> 2 THEN
    RAISE EXCEPTION 'Insufficient stock must require review, release unconsumed reservations, and avoid a partial decrement';
  END IF;

  v_result := public.process_verified_wompi_event(
    pg_catalog.encode(extensions.digest('inventory-declined', 'sha256'), 'hex'),
    'inventory-event-declined', v_references[4], 'inventory-tx-declined',
    'transaction.updated', 'rejected', 1000, 'COP', pg_catalog.clock_timestamp()
  );
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_ids[4];
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_ids[4];
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_ids[4];
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[4];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[5];
  IF v_result <> 'applied' OR v_order_status <> 'pending_payment' OR v_payment_status <> 'rejected'
    OR v_attempt_status <> 'rejected' OR v_reservation_status <> 'active' OR v_stock <> 10 THEN
    RAISE EXCEPTION 'A declined payment must not consume the reservation or stock';
  END IF;

  PERFORM public.cancel_pending_order(v_order_ids[5]);
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_ids[5];
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_ids[5];
  SELECT status INTO v_attempt_status FROM public.payment_attempts WHERE id = v_attempt_ids[5];
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[5];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[6];
  IF v_order_status <> 'cancelled' OR v_payment_status <> 'pending' OR v_attempt_status <> 'pending'
    OR v_reservation_status <> 'released' OR v_stock <> 10 THEN
    RAISE EXCEPTION 'Cancelling a pending order must release its reservation without decrementing stock';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.inventory_reservations AS reservation
    JOIN public.products AS product ON product.id = reservation.product_id
    WHERE reservation.status = 'active'
      AND reservation.expires_at > pg_catalog.clock_timestamp()
    GROUP BY product.id, product.stock
    HAVING pg_catalog.sum(reservation.quantity) > product.stock
  ) THEN
    RAISE EXCEPTION 'No unexpired active reservation may exceed available product stock';
  END IF;
END;
$assertions$;

ROLLBACK;