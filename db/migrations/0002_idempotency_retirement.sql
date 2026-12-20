-- TK-005: durable idempotency-key retirement. This migration is additive and
-- never deletes or expires a retired key. Rollback is possible only to code
-- that still enforces this table; never remove it or reopen a paid checkout.

CREATE TABLE retired_idempotency_keys (
  idempotency_key text PRIMARY KEY
    CHECK (char_length(idempotency_key) BETWEEN 16 AND 200),
  retired_at timestamptz NOT NULL DEFAULT now()
);

CREATE FUNCTION api_retire_idempotency_key(p_idempotency_key text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF p_idempotency_key IS NULL
     OR length(p_idempotency_key) < 16
     OR length(p_idempotency_key) > 200 THEN
    RAISE EXCEPTION 'INVALID_IDEMPOTENCY_KEY' USING ERRCODE = 'P0001';
  END IF;

  -- Serialize retirement with checkout settlement using the same per-key lock.
  PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key, 0));
  INSERT INTO retired_idempotency_keys (idempotency_key)
  VALUES (p_idempotency_key)
  ON CONFLICT (idempotency_key) DO NOTHING;
END;
$$;

CREATE OR REPLACE FUNCTION api_create_sale(
  p_checkout_id text,
  p_shift_id text,
  p_staff_id text,
  p_idempotency_key text,
  p_fingerprint text,
  p_items jsonb,
  p_method text,
  p_tendered_sen integer,
  p_now timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_request checkout_requests%ROWTYPE;
  v_checkout checkouts%ROWTYPE;
  v_staff staff%ROWTYPE;
  v_shift shifts%ROWTYPE;
  v_item jsonb;
  v_modifier jsonb;
  v_product menu_items%ROWTYPE;
  v_modifier_row modifiers%ROWTYPE;
  v_line integer := 0;
  v_quantity integer;
  v_unit_total integer;
  v_line_total integer;
  v_total integer := 0;
  v_change integer;
  v_business_date date;
  v_sale_id uuid := gen_random_uuid();
  v_order_id uuid := gen_random_uuid();
  v_payment_id uuid := gen_random_uuid();
  v_receipt_id uuid := gen_random_uuid();
  v_event_id uuid := gen_random_uuid();
  v_order_number bigint;
  v_receipt_number bigint;
  v_lines jsonb := '[]'::jsonb;
  v_modifier_snapshot jsonb;
  v_response jsonb;
  v_event_payload jsonb;
BEGIN
  IF p_idempotency_key IS NULL OR length(p_idempotency_key) < 16 OR length(p_idempotency_key) > 200 THEN
    RAISE EXCEPTION 'INVALID_IDEMPOTENCY_KEY' USING ERRCODE = 'P0001';
  END IF;
  IF p_fingerprint IS NULL OR p_fingerprint !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'INVALID_FINGERPRINT' USING ERRCODE = 'P0001';
  END IF;
  IF p_checkout_id IS NULL OR length(p_checkout_id) NOT BETWEEN 1 AND 128 THEN
    RAISE EXCEPTION 'INVALID_CHECKOUT_ID' USING ERRCODE = 'P0001';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'EMPTY_SALE' USING ERRCODE = 'P0001';
  END IF;

  -- Serialize attempts using the same installation request key before reading
  -- the request record. This function executes inside one database transaction.
  PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key, 0));

  -- Retirement is durable and takes precedence over every request state.
  IF EXISTS (
    SELECT 1 FROM retired_idempotency_keys
    WHERE idempotency_key = p_idempotency_key
  ) THEN
    RAISE EXCEPTION 'IDEMPOTENCY_KEY_RETIRED' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_request
  FROM checkout_requests
  WHERE idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_request.payload_fingerprint <> p_fingerprint THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = 'P0001';
    END IF;
    IF v_request.response IS NULL THEN
      RAISE EXCEPTION 'REQUEST_INCOMPLETE' USING ERRCODE = 'P0001';
    END IF;
    RETURN v_request.response;
  END IF;

  SELECT * INTO v_staff FROM staff WHERE id = p_staff_id FOR SHARE;
  IF NOT FOUND OR NOT v_staff.active THEN
    RAISE EXCEPTION 'STAFF_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF v_staff.role NOT IN ('cashier', 'manager', 'owner') THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_shift FROM shifts WHERE id = p_shift_id FOR SHARE;
  IF NOT FOUND OR v_shift.staff_id <> p_staff_id OR v_shift.closed_at IS NOT NULL
     OR p_now < v_shift.opened_at THEN
    RAISE EXCEPTION 'SHIFT_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;

  -- The server function independently prices every item from current menu
  -- rows. Snapshots preserve what was sold even when the menu changes later.
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
    IF jsonb_typeof(v_item) <> 'object'
       OR jsonb_typeof(v_item->'quantity') <> 'number'
       OR (v_item->>'quantity') !~ '^[0-9]+$' THEN
      RAISE EXCEPTION 'INVALID_ITEM' USING ERRCODE = 'P0001';
    END IF;
    v_quantity := (v_item->>'quantity')::integer;
    IF v_quantity NOT BETWEEN 1 AND 99 THEN
      RAISE EXCEPTION 'INVALID_QUANTITY' USING ERRCODE = 'P0001';
    END IF;
    SELECT * INTO v_product FROM menu_items
      WHERE id = v_item->>'productId' FOR SHARE;
    IF NOT FOUND OR NOT v_product.active OR v_product.price_sen < 0 THEN
      RAISE EXCEPTION 'PRODUCT_UNAVAILABLE' USING ERRCODE = 'P0001';
    END IF;
    v_unit_total := v_product.price_sen;
    v_modifier_snapshot := '[]'::jsonb;
    FOR v_modifier IN
      SELECT value FROM jsonb_array_elements(COALESCE(v_item->'modifierIds', '[]'::jsonb))
    LOOP
      IF jsonb_typeof(v_modifier) <> 'string' THEN
        RAISE EXCEPTION 'INVALID_MODIFIER' USING ERRCODE = 'P0001';
      END IF;
      SELECT * INTO v_modifier_row
      FROM modifiers m
      WHERE m.id = v_modifier #>> '{}'
        AND m.active
        AND EXISTS (
          SELECT 1 FROM product_modifiers pm
          WHERE pm.product_id = v_product.id AND pm.modifier_id = m.id
        )
      FOR SHARE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'MODIFIER_UNAVAILABLE' USING ERRCODE = 'P0001';
      END IF;
      v_unit_total := v_unit_total + v_modifier_row.price_sen;
      v_modifier_snapshot := v_modifier_snapshot || jsonb_build_array(
        jsonb_build_object(
          'id', v_modifier_row.id,
          'name', v_modifier_row.name,
          'priceSen', v_modifier_row.price_sen
        )
      );
    END LOOP;
    v_line := v_line + 1;
    v_line_total := v_unit_total * v_quantity;
    v_total := v_total + v_line_total;
    v_lines := v_lines || jsonb_build_array(
      jsonb_build_object(
        'lineNumber', v_line,
        'productId', v_product.id,
        'name', v_product.name,
        'quantity', v_quantity,
        'unitPriceSen', v_unit_total,
        'modifiers', v_modifier_snapshot,
        'lineTotalSen', v_line_total
      )
    );
  END LOOP;

  IF p_method IS DISTINCT FROM 'cash' THEN
    RAISE EXCEPTION 'PAYMENT_METHOD_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF p_tendered_sen IS NULL OR p_tendered_sen < v_total OR v_total > 2147483647 THEN
    RAISE EXCEPTION 'INSUFFICIENT_TENDER' USING ERRCODE = 'P0001';
  END IF;
  v_change := p_tendered_sen - v_total;

  -- One checkout may be settled once. A concurrent different idempotency key
  -- blocks on this row, then observes the committed paid state and conflicts.
  INSERT INTO checkouts (id, staff_id, shift_id, status, business_date, created_at)
  VALUES (
    p_checkout_id, p_staff_id, p_shift_id, 'pending',
    taukei_business_date(p_now), p_now
  )
  ON CONFLICT (id) DO NOTHING;
  SELECT * INTO v_checkout FROM checkouts WHERE id = p_checkout_id FOR UPDATE;
  IF v_checkout.status = 'paid' OR v_checkout.order_id IS NOT NULL THEN
    RAISE EXCEPTION 'CHECKOUT_ALREADY_PAID' USING ERRCODE = 'P0001';
  END IF;
  IF v_checkout.staff_id <> p_staff_id OR v_checkout.shift_id <> p_shift_id THEN
    RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
  END IF;
  v_business_date := v_checkout.business_date;

  INSERT INTO orders (
    id, sale_id, checkout_id, staff_id, shift_id, status, revision,
    total_sen, business_date, created_at
  ) VALUES (
    v_order_id, v_sale_id, p_checkout_id, p_staff_id, p_shift_id, 'paid', 1,
    v_total, v_business_date, p_now
  );
  SELECT order_number INTO v_order_number FROM orders WHERE id = v_order_id;

  FOR v_item IN SELECT value FROM jsonb_array_elements(v_lines) LOOP
    INSERT INTO order_items (
      order_id, line_number, product_id, product_name, unit_base_price_sen,
      quantity, modifiers, line_total_sen
    ) VALUES (
      v_order_id,
      (v_item->>'lineNumber')::integer,
      v_item->>'productId',
      v_item->>'name',
      (v_item->>'unitPriceSen')::integer - COALESCE((
        SELECT sum((m->>'priceSen')::integer)
        FROM jsonb_array_elements(v_item->'modifiers') m
      ), 0),
      (v_item->>'quantity')::integer,
      v_item->'modifiers',
      (v_item->>'lineTotalSen')::integer
    );
  END LOOP;

  INSERT INTO payments (
    id, sale_id, checkout_id, method, total_sen, tendered_sen, change_sen,
    status, created_at
  ) VALUES (
    v_payment_id, v_sale_id, p_checkout_id, 'cash', v_total, p_tendered_sen,
    v_change, 'settled', p_now
  );
  INSERT INTO payment_allocations (payment_id, order_id, amount_sen)
  VALUES (v_payment_id, v_order_id, v_total);
  INSERT INTO receipts (id, payment_id, order_id, total_sen, issued_at)
  VALUES (v_receipt_id, v_payment_id, v_order_id, v_total, p_now)
  RETURNING receipt_number INTO v_receipt_number;

  UPDATE checkouts
  SET status = 'paid', order_id = v_order_id, paid_at = p_now
  WHERE id = p_checkout_id;

  v_response := jsonb_build_object(
    'saleId', v_sale_id::text,
    'receiptId', v_receipt_id::text,
    'orderId', v_order_id::text,
    'orderNumber', v_order_number::text,
    'businessDate', v_business_date::text,
    'totalSen', v_total,
    'tenderedSen', p_tendered_sen,
    'changeSen', v_change,
    'status', 'paid',
    'lines', v_lines
  );

  INSERT INTO checkout_requests (
    idempotency_key, payload_fingerprint, checkout_id, staff_id, response, created_at
  ) VALUES (
    p_idempotency_key, p_fingerprint, p_checkout_id, p_staff_id, v_response, p_now
  );

  v_event_payload := jsonb_build_object(
    'schemaVersion', 1,
    'type', 'order.updated',
    'eventId', v_event_id::text,
    'orderId', v_order_id::text,
    'saleId', v_sale_id::text,
    'checkoutId', p_checkout_id,
    'revision', 1,
    'status', 'paid',
    'createdAt', to_char(p_now AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
  );
  INSERT INTO outbox_events (
    id, job_id, order_id, sale_id, topic, revision, payload, status,
    available_at, created_at
  ) VALUES (
    v_event_id, 'order.updated:' || v_order_id::text || ':1', v_order_id,
    v_sale_id, 'order.updated', 1, v_event_payload, 'pending', p_now, p_now
  );

  RETURN v_response;
END;
$$;

REVOKE ALL ON TABLE retired_idempotency_keys FROM PUBLIC;
REVOKE ALL ON TABLE retired_idempotency_keys FROM taukei_app;
REVOKE ALL ON FUNCTION api_retire_idempotency_key(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION api_retire_idempotency_key(text) FROM taukei_app;
