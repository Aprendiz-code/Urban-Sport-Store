BEGIN;

DO $assertions$
DECLARE
  v_user_id uuid := pg_catalog.gen_random_uuid();
  v_category_id uuid := pg_catalog.gen_random_uuid();
  v_coverage_order_id uuid := pg_catalog.gen_random_uuid();
  v_session_created_at timestamptz := pg_catalog.clock_timestamp();
  v_session_expires_at timestamptz := pg_catalog.clock_timestamp() + interval '15 minutes';
  v_order_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_product_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_payment_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_attempt_ids uuid[] := ARRAY[
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid(), pg_catalog.gen_random_uuid(),
    pg_catalog.gen_random_uuid()
  ];
  v_references text[] := ARRAY[
    'reconcile-test-reference-1', 'reconcile-test-reference-2',
    'reconcile-test-reference-3', 'reconcile-test-reference-4',
    'reconcile-test-reference-5', 'reconcile-test-reference-6',
    'reconcile-test-reference-7'
  ];
  v_transactions text[] := ARRAY[
    'reconcile-test-transaction-1', 'reconcile-test-transaction-2',
    'reconcile-test-transaction-3', 'reconcile-test-transaction-4',
    'reconcile-test-transaction-5', 'reconcile-test-transaction-6',
    'reconcile-test-transaction-7'
  ];
  v_result jsonb;
  v_failure_reason text;
  v_order_status text;
  v_order_total numeric;
  v_payment_status text;
  v_payment_amount numeric;
  v_attempt_status text;
  v_attempt_transaction_id text;
  v_reservation_status text;
  v_stock integer;
  v_audit_count integer;
  i integer;
BEGIN
  IF to_regclass('public.inventory_reconciliation_audit') IS NULL
    OR to_regprocedure('public.reconcile_paid_order_inventory(uuid,text,uuid,text,text,integer,text)') IS NULL THEN
    RAISE EXCEPTION 'Reconciliation migration objects are missing after reset';
  END IF;

  INSERT INTO auth.users (
    id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at
  )
  VALUES (
    v_user_id, 'authenticated', 'authenticated',
    'inventory-reconciliation-' || v_user_id::text || '@example.invalid', '',
    pg_catalog.clock_timestamp(), '{}'::jsonb, '{}'::jsonb,
    pg_catalog.clock_timestamp(), pg_catalog.clock_timestamp()
  );

  UPDATE public.profiles
  SET role = 'ADMIN', is_active = true
  WHERE id = v_user_id;

  INSERT INTO public.categories (id, name, slug, is_active)
  VALUES (
    v_category_id,
    'Inventory reconciliation test category',
    'inventory-reconciliation-' || v_category_id::text,
    true
  );

  INSERT INTO public.products (
    id, category_id, slug, name, brand, price, sku, stock, is_active
  )
  VALUES
    (v_product_ids[1], v_category_id, 'reconcile-success-' || v_product_ids[1]::text, 'Historical target', 'Test', 10010, 'STAGING-SYNTH-001', 4, true),
    (v_product_ids[2], v_category_id, 'reconcile-released-' || v_product_ids[2]::text, 'Released reservation', 'Test', 10010, 'RECON-RELEASED-' || v_product_ids[2]::text, 5, true),
    (v_product_ids[3], v_category_id, 'reconcile-unexpired-' || v_product_ids[3]::text, 'Unexpired reservation', 'Test', 10010, 'RECON-UNEXPIRED-' || v_product_ids[3]::text, 5, true),
    (v_product_ids[4], v_category_id, 'reconcile-unpaid-order-' || v_product_ids[4]::text, 'Unpaid order', 'Test', 10010, 'RECON-UNPAID-ORDER-' || v_product_ids[4]::text, 5, true),
    (v_product_ids[5], v_category_id, 'reconcile-unapproved-payment-' || v_product_ids[5]::text, 'Unapproved payment', 'Test', 10010, 'RECON-UNAPPROVED-PAYMENT-' || v_product_ids[5]::text, 5, true),
    (v_product_ids[6], v_category_id, 'reconcile-coverage-' || v_product_ids[6]::text, 'Insufficient coverage', 'Test', 10010, 'RECON-COVERAGE-' || v_product_ids[6]::text, 3, true),
    (v_product_ids[7], v_category_id, 'reconcile-stock-audit-' || v_product_ids[7]::text, 'Prior stock change', 'Test', 10010, 'RECON-STOCK-AUDIT-' || v_product_ids[7]::text, 3, true);

  FOR i IN 1..7 LOOP
    INSERT INTO public.orders (
      id, order_number, user_id, email, customer_name, phone, status, expires_at,
      currency, subtotal, discount_amount, shipping_amount, total, payment_provider,
      shipping_address, idempotency_key, request_hash
    )
    VALUES (
      v_order_ids[i], 'RECONCILE-' || i || '-' || v_order_ids[i]::text,
      v_user_id, 'inventory-reconciliation@example.invalid', 'Test Customer', '3000000000',
      CASE WHEN i = 4 THEN 'pending_payment' ELSE 'paid' END,
      pg_catalog.clock_timestamp() + interval '24 hours',
      'COP', 10010, 0, 0, 10010, 'local',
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
    v_coverage_order_id, 'RECONCILE-COVERAGE-' || v_coverage_order_id::text,
    v_user_id, 'inventory-coverage@example.invalid', 'Test Customer', '3000000000',
    'pending_payment', pg_catalog.clock_timestamp() + interval '24 hours',
    'COP', 3000, 0, 0, 3000, 'local',
    '{"recipientName":"Test Customer","addressLine1":"Test Street 1","city":"Bogota","state":"Cundinamarca","postalCode":"110111","country":"CO","phone":"3000000000"}'::jsonb,
    pg_catalog.gen_random_uuid(), pg_catalog.repeat('b', 64)
  );

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity, unit_price, total_price
  )
  SELECT v_order_ids[generated_index], v_product_ids[generated_index], 'Reconciliation product',
    CASE generated_index
      WHEN 1 THEN 'STAGING-SYNTH-001'
      WHEN 2 THEN 'RECON-RELEASED-' || v_product_ids[generated_index]::text
      WHEN 3 THEN 'RECON-UNEXPIRED-' || v_product_ids[generated_index]::text
      WHEN 4 THEN 'RECON-UNPAID-ORDER-' || v_product_ids[generated_index]::text
      WHEN 5 THEN 'RECON-UNAPPROVED-PAYMENT-' || v_product_ids[generated_index]::text
      WHEN 6 THEN 'RECON-COVERAGE-' || v_product_ids[generated_index]::text
      ELSE 'RECON-STOCK-AUDIT-' || v_product_ids[generated_index]::text
    END,
    1, 10010, 10010
  FROM generate_series(1, 7) AS series(generated_index);

  INSERT INTO public.order_items (
    order_id, product_id, product_name, sku, quantity, unit_price, total_price
  )
  VALUES (
    v_coverage_order_id, v_product_ids[6], 'Coverage reservation',
    'RECON-COVERAGE-ITEM', 3, 1000, 3000
  );

  INSERT INTO public.inventory_reservations (
    order_id, product_id, quantity, status, expires_at
  )
  VALUES
    (v_order_ids[1], v_product_ids[1], 1, 'active', pg_catalog.clock_timestamp() - interval '1 hour'),
    (v_order_ids[2], v_product_ids[2], 1, 'released', pg_catalog.clock_timestamp() - interval '1 hour'),
    (v_order_ids[3], v_product_ids[3], 1, 'active', pg_catalog.clock_timestamp() + interval '20 minutes'),
    (v_order_ids[4], v_product_ids[4], 1, 'active', pg_catalog.clock_timestamp() - interval '1 hour'),
    (v_order_ids[5], v_product_ids[5], 1, 'active', pg_catalog.clock_timestamp() - interval '1 hour'),
    (v_order_ids[6], v_product_ids[6], 1, 'active', pg_catalog.clock_timestamp() - interval '1 hour'),
    (v_order_ids[7], v_product_ids[7], 1, 'active', pg_catalog.clock_timestamp() - interval '1 hour'),
    (v_coverage_order_id, v_product_ids[6], 3, 'active', pg_catalog.clock_timestamp() + interval '20 minutes');

  INSERT INTO public.payments (id, order_id, payment_provider, status, amount, currency)
  SELECT v_payment_ids[generated_index], v_order_ids[generated_index], 'wompi',
    CASE WHEN generated_index = 5 THEN 'pending' ELSE 'approved' END,
    10010, 'COP'
  FROM generate_series(1, 7) AS series(generated_index);

  INSERT INTO public.payment_attempts (
    id, order_id, payment_id, reference, attempt_number, status, transaction_id,
    expected_amount, currency, session_state, checkout_url,
    checkout_expires_at, session_created_at, provider_session_id,
    provider_session_type, provider_session_expires_at
  )
  SELECT v_attempt_ids[generated_index], v_order_ids[generated_index], v_payment_ids[generated_index], v_references[generated_index], 1,
    'approved', v_transactions[generated_index], 10010, 'COP', 'ready',
    'https://checkout.wompi.co/l/reconciliation-' || generated_index,
    v_session_expires_at,
    v_session_created_at, 'reconciliation-link-' || generated_index, 'payment_link',
    v_session_expires_at
  FROM generate_series(1, 7) AS series(generated_index);

  INSERT INTO public.payment_events (
    event_fingerprint, attempt_id, order_id, provider_reference,
    event_type, provider_status, received_at, processed_at, processing_result
  )
  SELECT pg_catalog.encode(extensions.digest('reconciliation-event-' || generated_index, 'sha256'), 'hex'),
      v_attempt_ids[generated_index], v_order_ids[generated_index], v_references[generated_index],
    'transaction.updated', 'approved', pg_catalog.clock_timestamp(),
    pg_catalog.clock_timestamp(), 'applied'
  FROM generate_series(1, 7) AS series(generated_index);

  INSERT INTO public.audit_logs (
    actor_id, action, entity, entity_id, entity_id_uuid,
    before_data, after_data, created_at
  )
  VALUES (
    v_user_id, 'update_product', 'product', v_product_ids[7]::text, v_product_ids[7],
    pg_catalog.jsonb_build_object('stock', 4),
    pg_catalog.jsonb_build_object('stock', 3),
    pg_catalog.clock_timestamp()
  );

  PERFORM pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);

  v_result := public.reconcile_paid_order_inventory(
    v_order_ids[1], v_transactions[1], v_user_id,
    'One-time reconciliation of historical Sandbox payment',
    'STAGING-SYNTH-001', 4,
    'Read-only baseline confirmed stock 4 and no prior stock debit for this order; prior Wompi processor did not consume stock.'
  );
  SELECT status, total INTO v_order_status, v_order_total FROM public.orders WHERE id = v_order_ids[1];
  SELECT status, amount INTO v_payment_status, v_payment_amount FROM public.payments WHERE id = v_payment_ids[1];
  SELECT status, transaction_id INTO v_attempt_status, v_attempt_transaction_id
  FROM public.payment_attempts WHERE id = v_attempt_ids[1];
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[1];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[1];
  SELECT pg_catalog.count(*)::integer INTO v_audit_count
  FROM public.inventory_reconciliation_audit
  WHERE order_id = v_order_ids[1] AND reconciliation_type = 'paid_order_inventory';
  IF v_result ->> 'status' <> 'reconciled'
    OR v_result ->> 'stock_before' <> '4'
    OR v_result ->> 'stock_after' <> '3'
    OR v_order_status <> 'paid'
    OR v_order_total <> 10010
    OR v_payment_status <> 'approved'
    OR v_payment_amount <> 10010
    OR v_attempt_status <> 'approved'
    OR v_attempt_transaction_id <> v_transactions[1]
    OR v_reservation_status <> 'consumed'
    OR v_stock <> 3
    OR v_audit_count <> 1
    OR NOT EXISTS (
      SELECT 1 FROM public.inventory_reconciliation_audit audit
      WHERE audit.order_id = v_order_ids[1]
        AND audit.reconciliation_type = 'paid_order_inventory'
        AND audit.actor_id = v_user_id
        AND audit.reason = 'One-time reconciliation of historical Sandbox payment'
        AND audit.transaction_id = v_transactions[1]
        AND audit.product_id = v_product_ids[1]
        AND audit.quantity = 1
        AND audit.stock_before = 4
        AND audit.stock_after = 3
    ) THEN
    RAISE EXCEPTION 'Successful reconciliation did not apply the exact audited one-unit change';
  END IF;
  RAISE NOTICE 'PASS: reconciliation succeeds once, decrements one unit, consumes reservation, and records complete audit';

  v_result := public.reconcile_paid_order_inventory(
    v_order_ids[1], v_transactions[1], v_user_id,
    'One-time reconciliation of historical Sandbox payment',
    'STAGING-SYNTH-001', 4,
    'Read-only baseline confirmed stock 4 and no prior stock debit for this order; prior Wompi processor did not consume stock.'
  );
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[1];
  SELECT pg_catalog.count(*)::integer INTO v_audit_count
  FROM public.inventory_reconciliation_audit
  WHERE order_id = v_order_ids[1] AND reconciliation_type = 'paid_order_inventory';
  IF v_result ->> 'status' <> 'already_reconciled'
    OR v_result ->> 'stock_before' <> '4'
    OR v_result ->> 'stock_after' <> '3'
    OR v_stock <> 3
    OR v_audit_count <> 1 THEN
    RAISE EXCEPTION 'Second reconciliation call was not idempotent';
  END IF;
  RAISE NOTICE 'PASS: second call returns prior success without another stock decrement';

  v_failure_reason := NULL;
  BEGIN
    PERFORM public.reconcile_paid_order_inventory(
      v_order_ids[2], v_transactions[2], v_user_id, 'Rejected released reservation',
      'RECON-RELEASED-' || v_product_ids[2]::text, 5,
      'Read-only test fixture with released reservation and unchanged stock.'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_failure_reason = MESSAGE_TEXT;
  END;
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[2];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[2];
  IF v_failure_reason <> 'Reservation must match the item, remain active, and be expired'
    OR v_reservation_status <> 'released' OR v_stock <> 5
    OR EXISTS (SELECT 1 FROM public.inventory_reconciliation_audit WHERE order_id = v_order_ids[2]) THEN
    RAISE EXCEPTION 'Released reservation rejection changed data or returned the wrong reason';
  END IF;
  RAISE NOTICE 'PASS: non-active reservation is rejected without changes';

  v_failure_reason := NULL;
  BEGIN
    PERFORM public.reconcile_paid_order_inventory(
      v_order_ids[3], v_transactions[3], v_user_id, 'Rejected unexpired reservation',
      'RECON-UNEXPIRED-' || v_product_ids[3]::text, 5,
      'Read-only test fixture with unexpired reservation and unchanged stock.'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_failure_reason = MESSAGE_TEXT;
  END;
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[3];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[3];
  IF v_failure_reason <> 'Reservation must match the item, remain active, and be expired'
    OR v_reservation_status <> 'active' OR v_stock <> 5
    OR EXISTS (SELECT 1 FROM public.inventory_reconciliation_audit WHERE order_id = v_order_ids[3]) THEN
    RAISE EXCEPTION 'Unexpired reservation rejection changed data or returned the wrong reason';
  END IF;
  RAISE NOTICE 'PASS: unexpired reservation is rejected without changes';

  v_failure_reason := NULL;
  BEGIN
    PERFORM public.reconcile_paid_order_inventory(
      v_order_ids[4], v_transactions[4], v_user_id, 'Rejected unpaid order',
      'RECON-UNPAID-ORDER-' || v_product_ids[4]::text, 5,
      'Read-only test fixture for an order that is not paid.'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_failure_reason = MESSAGE_TEXT;
  END;
  SELECT status INTO v_order_status FROM public.orders WHERE id = v_order_ids[4];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[4];
  IF v_failure_reason <> 'Order must be paid for exactly 10010 COP'
    OR v_order_status <> 'pending_payment' OR v_stock <> 5
    OR EXISTS (SELECT 1 FROM public.inventory_reconciliation_audit WHERE order_id = v_order_ids[4]) THEN
    RAISE EXCEPTION 'Unpaid order rejection changed data or returned the wrong reason';
  END IF;
  RAISE NOTICE 'PASS: non-paid order is rejected without changes';

  v_failure_reason := NULL;
  BEGIN
    PERFORM public.reconcile_paid_order_inventory(
      v_order_ids[5], v_transactions[5], v_user_id, 'Rejected unapproved payment',
      'RECON-UNAPPROVED-PAYMENT-' || v_product_ids[5]::text, 5,
      'Read-only test fixture for a payment that is not approved.'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_failure_reason = MESSAGE_TEXT;
  END;
  SELECT status INTO v_payment_status FROM public.payments WHERE id = v_payment_ids[5];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[5];
  IF v_failure_reason <> 'Payment must be approved for exactly 10010 COP'
    OR v_payment_status <> 'pending' OR v_stock <> 5
    OR EXISTS (SELECT 1 FROM public.inventory_reconciliation_audit WHERE order_id = v_order_ids[5]) THEN
    RAISE EXCEPTION 'Unapproved payment rejection changed data or returned the wrong reason';
  END IF;
  RAISE NOTICE 'PASS: non-approved payment is rejected without changes';

  v_failure_reason := NULL;
  BEGIN
    PERFORM public.reconcile_paid_order_inventory(
      v_order_ids[6], v_transactions[6], v_user_id, 'Rejected uncovered reservation',
      'RECON-COVERAGE-' || v_product_ids[6]::text, 3,
      'Read-only test fixture where another active reservation uses all three units.'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_failure_reason = MESSAGE_TEXT;
  END;
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[6];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[6];
  IF v_failure_reason <> 'Reconciliation would leave another active reservation uncovered'
    OR v_reservation_status <> 'active' OR v_stock <> 3
    OR EXISTS (SELECT 1 FROM public.inventory_reconciliation_audit WHERE order_id = v_order_ids[6]) THEN
    RAISE EXCEPTION 'Uncovered-reservation rejection changed data or returned the wrong reason';
  END IF;
  RAISE NOTICE 'PASS: stock that would uncover another active reservation is rejected';

  v_failure_reason := NULL;
  BEGIN
    PERFORM public.reconcile_paid_order_inventory(
      v_order_ids[7], v_transactions[7], v_user_id, 'Rejected prior stock adjustment',
      'RECON-STOCK-AUDIT-' || v_product_ids[7]::text, 3,
      'Read-only test fixture includes a recorded stock decrease after the order.'
    );
  EXCEPTION WHEN SQLSTATE '55000' THEN
    GET STACKED DIAGNOSTICS v_failure_reason = MESSAGE_TEXT;
  END;
  SELECT status INTO v_reservation_status FROM public.inventory_reservations WHERE order_id = v_order_ids[7];
  SELECT stock INTO v_stock FROM public.products WHERE id = v_product_ids[7];
  IF v_failure_reason <> 'A prior audited product stock change prevents safe reconciliation'
    OR v_reservation_status <> 'active' OR v_stock <> 3
    OR EXISTS (SELECT 1 FROM public.inventory_reconciliation_audit WHERE order_id = v_order_ids[7]) THEN
    RAISE EXCEPTION 'Prior-stock-change rejection changed data or returned the wrong reason';
  END IF;
  RAISE NOTICE 'PASS: prior audited stock change is rejected without new changes';
END;
$assertions$;

ROLLBACK;
