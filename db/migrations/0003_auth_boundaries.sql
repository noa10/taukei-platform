-- Merchant/outlet scope, staff membership, immutable request scope and opaque web sessions.
-- Apply after 0001 and the synthetic seed. Existing synthetic rows are assigned
-- to one deterministic merchant/outlet; installations bind explicitly.
-- Numbered 0003 so TK-005's 0002_idempotency_retirement.sql can merge first.

CREATE TABLE merchants (
  id text PRIMARY KEY,
  name text NOT NULL,
  active boolean NOT NULL DEFAULT true
);

CREATE TABLE outlets (
  id text PRIMARY KEY,
  merchant_id text NOT NULL REFERENCES merchants(id),
  name text NOT NULL,
  active boolean NOT NULL DEFAULT true,
  UNIQUE (id, merchant_id)
);

CREATE TABLE installations (
  installation_id text PRIMARY KEY,
  merchant_id text NOT NULL,
  outlet_id text NOT NULL,
  allowed_host text NOT NULL UNIQUE,
  active boolean NOT NULL DEFAULT true,
  FOREIGN KEY (outlet_id, merchant_id) REFERENCES outlets(id, merchant_id)
);

CREATE TABLE outlet_memberships (
  staff_id text NOT NULL REFERENCES staff(id),
  outlet_id text NOT NULL REFERENCES outlets(id),
  role text NOT NULL CHECK (role IN ('cashier', 'manager', 'owner')),
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY (staff_id, outlet_id)
);

CREATE TABLE web_sessions (
  token_hash text PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  staff_id text NOT NULL REFERENCES staff(id),
  installation_id text NOT NULL REFERENCES installations(installation_id),
  session_version integer NOT NULL CHECK (session_version >= 1),
  created_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  CHECK (expires_at > created_at)
);

CREATE INDEX web_sessions_staff_installation_idx
  ON web_sessions (staff_id, installation_id);

INSERT INTO merchants (id, name) VALUES ('merchant-synthetic', 'Synthetic Merchant');
INSERT INTO outlets (id, merchant_id, name)
  VALUES ('outlet-synthetic', 'merchant-synthetic', 'Synthetic Outlet');

ALTER TABLE shifts ADD COLUMN outlet_id text REFERENCES outlets(id);
UPDATE shifts SET outlet_id = 'outlet-synthetic' WHERE outlet_id IS NULL;
ALTER TABLE shifts ALTER COLUMN outlet_id SET NOT NULL;
CREATE INDEX shifts_outlet_idx ON shifts (outlet_id);

-- Freeze which staff and outlet own a shift. Sales, lookups, exports and replay
-- all use the merchant/outlet snapshot written when the checkout is created.
CREATE FUNCTION taukei_shift_scope_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.staff_id IS DISTINCT FROM OLD.staff_id
    OR NEW.outlet_id IS DISTINCT FROM OLD.outlet_id THEN
    RAISE EXCEPTION 'SHIFT_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER shifts_scope_guard
BEFORE UPDATE OF staff_id, outlet_id ON shifts
FOR EACH ROW EXECUTE FUNCTION taukei_shift_scope_guard();

-- Snapshot sale-time scope on checkouts, orders and idempotency records. The
-- legacy inner sale function inserts its original columns, so triggers fill
-- and validate the snapshot before constraints. Scope columns are immutable.
ALTER TABLE checkouts ADD COLUMN outlet_id text, ADD COLUMN merchant_id text;
UPDATE checkouts c
SET outlet_id = sh.outlet_id, merchant_id = o.merchant_id
FROM shifts sh
JOIN outlets o ON o.id = sh.outlet_id
WHERE sh.id = c.shift_id;
ALTER TABLE checkouts
  ALTER COLUMN outlet_id SET NOT NULL,
  ALTER COLUMN merchant_id SET NOT NULL;
ALTER TABLE checkouts
  ADD CONSTRAINT checkouts_outlet_merchant_fk
  FOREIGN KEY (outlet_id, merchant_id) REFERENCES outlets(id, merchant_id);
CREATE INDEX checkouts_scope_idx ON checkouts (merchant_id, outlet_id);

ALTER TABLE orders ADD COLUMN outlet_id text, ADD COLUMN merchant_id text;
UPDATE orders ord
SET outlet_id = c.outlet_id, merchant_id = c.merchant_id
FROM checkouts c
WHERE c.id = ord.checkout_id;
ALTER TABLE orders
  ALTER COLUMN outlet_id SET NOT NULL,
  ALTER COLUMN merchant_id SET NOT NULL;
ALTER TABLE orders
  ADD CONSTRAINT orders_outlet_merchant_fk
  FOREIGN KEY (outlet_id, merchant_id) REFERENCES outlets(id, merchant_id);
CREATE INDEX orders_scope_idx ON orders (merchant_id, outlet_id);

ALTER TABLE checkout_requests ADD COLUMN outlet_id text, ADD COLUMN merchant_id text;
UPDATE checkout_requests cr
SET outlet_id = c.outlet_id, merchant_id = c.merchant_id
FROM checkouts c
WHERE c.id = cr.checkout_id;
ALTER TABLE checkout_requests ALTER COLUMN outlet_id SET NOT NULL;
ALTER TABLE checkout_requests ALTER COLUMN merchant_id SET NOT NULL;
ALTER TABLE checkout_requests
  ADD CONSTRAINT checkout_requests_outlet_merchant_fk
  FOREIGN KEY (outlet_id, merchant_id) REFERENCES outlets(id, merchant_id);
CREATE INDEX checkout_requests_scope_idx ON checkout_requests (merchant_id, outlet_id);

CREATE FUNCTION taukei_checkout_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_outlet_id text;
  v_merchant_id text;
  v_shift_staff text;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.id IS DISTINCT FROM OLD.id
      OR NEW.staff_id IS DISTINCT FROM OLD.staff_id
      OR NEW.shift_id IS DISTINCT FROM OLD.shift_id
      OR NEW.outlet_id IS DISTINCT FROM OLD.outlet_id
      OR NEW.merchant_id IS DISTINCT FROM OLD.merchant_id THEN
      RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
  END IF;
  SELECT sh.outlet_id, sh.staff_id, o.merchant_id
  INTO v_outlet_id, v_shift_staff, v_merchant_id
  FROM shifts sh
  JOIN outlets o ON o.id = sh.outlet_id
  WHERE sh.id = NEW.shift_id;
  IF NOT FOUND OR NEW.staff_id IS DISTINCT FROM v_shift_staff THEN
    RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
  END IF;
  IF (NEW.outlet_id IS NOT NULL OR NEW.merchant_id IS NOT NULL)
    AND (NEW.outlet_id IS DISTINCT FROM v_outlet_id
      OR NEW.merchant_id IS DISTINCT FROM v_merchant_id) THEN
    RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
  END IF;
  NEW.outlet_id := v_outlet_id;
  NEW.merchant_id := v_merchant_id;
  RETURN NEW;
END;
$$;

CREATE TRIGGER checkouts_scope_guard
BEFORE INSERT OR UPDATE ON checkouts
FOR EACH ROW EXECUTE FUNCTION taukei_checkout_scope();

CREATE FUNCTION taukei_order_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_checkout checkouts%ROWTYPE;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.id IS DISTINCT FROM OLD.id
      OR NEW.sale_id IS DISTINCT FROM OLD.sale_id
      OR NEW.checkout_id IS DISTINCT FROM OLD.checkout_id
      OR NEW.order_number IS DISTINCT FROM OLD.order_number
      OR NEW.staff_id IS DISTINCT FROM OLD.staff_id
      OR NEW.shift_id IS DISTINCT FROM OLD.shift_id
      OR NEW.outlet_id IS DISTINCT FROM OLD.outlet_id
      OR NEW.merchant_id IS DISTINCT FROM OLD.merchant_id THEN
      RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
  END IF;
  SELECT * INTO v_checkout FROM checkouts WHERE id = NEW.checkout_id;
  IF NOT FOUND
    OR NEW.staff_id IS DISTINCT FROM v_checkout.staff_id
    OR NEW.shift_id IS DISTINCT FROM v_checkout.shift_id THEN
    RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
  END IF;
  IF (NEW.outlet_id IS NOT NULL OR NEW.merchant_id IS NOT NULL)
    AND (NEW.outlet_id IS DISTINCT FROM v_checkout.outlet_id
      OR NEW.merchant_id IS DISTINCT FROM v_checkout.merchant_id) THEN
    RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
  END IF;
  NEW.outlet_id := v_checkout.outlet_id;
  NEW.merchant_id := v_checkout.merchant_id;
  RETURN NEW;
END;
$$;

CREATE TRIGGER orders_scope_guard
BEFORE INSERT OR UPDATE ON orders
FOR EACH ROW EXECUTE FUNCTION taukei_order_scope();

CREATE FUNCTION taukei_checkout_request_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_request_staff text;
  v_outlet_id text;
  v_merchant_id text;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
      OR NEW.payload_fingerprint IS DISTINCT FROM OLD.payload_fingerprint
      OR NEW.checkout_id IS DISTINCT FROM OLD.checkout_id
      OR NEW.staff_id IS DISTINCT FROM OLD.staff_id
      OR NEW.outlet_id IS DISTINCT FROM OLD.outlet_id
      OR NEW.merchant_id IS DISTINCT FROM OLD.merchant_id THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
  END IF;
  SELECT c.staff_id, c.outlet_id, c.merchant_id
  INTO v_request_staff, v_outlet_id, v_merchant_id
  FROM checkouts c
  WHERE c.id = NEW.checkout_id;
  IF NOT FOUND OR v_outlet_id IS NULL
    OR NEW.staff_id IS DISTINCT FROM v_request_staff THEN
    RAISE EXCEPTION 'CHECKOUT_OWNERSHIP_CONFLICT' USING ERRCODE = 'P0001';
  END IF;
  IF (NEW.outlet_id IS NOT NULL OR NEW.merchant_id IS NOT NULL)
    AND (NEW.outlet_id IS DISTINCT FROM v_outlet_id
      OR NEW.merchant_id IS DISTINCT FROM v_merchant_id) THEN
    RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = 'P0001';
  END IF;
  NEW.outlet_id := v_outlet_id;
  NEW.merchant_id := v_merchant_id;
  RETURN NEW;
END;
$$;

CREATE TRIGGER checkout_requests_scope_guard
BEFORE INSERT OR UPDATE ON checkout_requests
FOR EACH ROW EXECUTE FUNCTION taukei_checkout_request_scope();

INSERT INTO outlet_memberships (staff_id, outlet_id, role, active)
SELECT id, 'outlet-synthetic', role, active FROM staff;

CREATE FUNCTION admin_bind_installation(
  p_installation_id text,
  p_merchant_id text,
  p_outlet_id text,
  p_allowed_host text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_host text := lower(btrim(COALESCE(p_allowed_host, '')));
  v_merchant merchants%ROWTYPE;
  v_outlet outlets%ROWTYPE;
BEGIN
  IF p_installation_id IS NULL OR p_installation_id !~ '^[a-z0-9][a-z0-9-]{0,31}$' THEN
    RAISE EXCEPTION 'INVALID_INSTALLATION_BINDING' USING ERRCODE = 'P0001';
  END IF;
  IF v_host !~ '^[a-z0-9][a-z0-9.-]*(:[0-9]{1,5})?$' THEN
    RAISE EXCEPTION 'HOST_NOT_ALLOWED' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_merchant FROM merchants WHERE id = p_merchant_id FOR SHARE;
  SELECT * INTO v_outlet FROM outlets WHERE id = p_outlet_id AND merchant_id = p_merchant_id FOR SHARE;
  IF NOT FOUND OR v_merchant.id IS NULL OR v_outlet.id IS NULL OR NOT v_merchant.active OR NOT v_outlet.active THEN
    RAISE EXCEPTION 'INSTALLATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (
    SELECT 1 FROM installations
    WHERE allowed_host = v_host AND installation_id <> p_installation_id
  ) THEN
    RAISE EXCEPTION 'HOST_NOT_ALLOWED' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO installations (installation_id, merchant_id, outlet_id, allowed_host, active)
  VALUES (p_installation_id, p_merchant_id, p_outlet_id, v_host, true)
  ON CONFLICT (installation_id) DO UPDATE
  SET merchant_id = EXCLUDED.merchant_id,
      outlet_id = EXCLUDED.outlet_id,
      allowed_host = EXCLUDED.allowed_host,
      active = true;
END;
$$;

-- Private authority context. p_session_hash is NULL for a signed bearer token
-- (whose sv was already verified); a 64-hex hash rechecks an opaque web session
-- in the same transaction and locks it against concurrent revocation.
CREATE FUNCTION taukei_auth_context(
  p_installation_id text,
  p_host text,
  p_staff_id text,
  p_session_version integer,
  p_session_hash text,
  p_now timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_installation installations%ROWTYPE;
  v_outlet outlets%ROWTYPE;
  v_merchant merchants%ROWTYPE;
  v_staff staff%ROWTYPE;
  v_membership outlet_memberships%ROWTYPE;
  v_session web_sessions%ROWTYPE;
BEGIN
  IF p_now IS NULL OR p_host IS NULL OR btrim(p_host) = '' THEN
    RAISE EXCEPTION 'INVALID_AUTH_CONTEXT' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_installation FROM installations
  WHERE installation_id = p_installation_id FOR SHARE;
  IF NOT FOUND OR NOT v_installation.active THEN
    RAISE EXCEPTION 'INSTALLATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_outlet FROM outlets
  WHERE id = v_installation.outlet_id AND merchant_id = v_installation.merchant_id FOR SHARE;
  SELECT * INTO v_merchant FROM merchants WHERE id = v_installation.merchant_id FOR SHARE;
  IF v_outlet.id IS NULL OR v_merchant.id IS NULL OR NOT v_outlet.active OR NOT v_merchant.active THEN
    RAISE EXCEPTION 'INSTALLATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF lower(btrim(p_host)) IS DISTINCT FROM v_installation.allowed_host THEN
    RAISE EXCEPTION 'HOST_NOT_ALLOWED' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_staff FROM staff WHERE id = p_staff_id FOR SHARE;
  IF NOT FOUND OR NOT v_staff.active OR v_staff.session_version IS DISTINCT FROM p_session_version THEN
    RAISE EXCEPTION 'SESSION_REVOKED' USING ERRCODE = 'P0001';
  END IF;
  IF v_staff.role NOT IN ('cashier', 'manager', 'owner') THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_membership FROM outlet_memberships
  WHERE staff_id = p_staff_id AND outlet_id = v_installation.outlet_id FOR SHARE;
  IF NOT FOUND OR NOT v_membership.active OR v_membership.role IS DISTINCT FROM v_staff.role THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN' USING ERRCODE = 'P0001';
  END IF;
  IF p_session_hash IS NOT NULL THEN
    SELECT * INTO v_session FROM web_sessions
    WHERE token_hash = p_session_hash FOR SHARE;
    IF NOT FOUND
      OR v_session.staff_id IS DISTINCT FROM p_staff_id
      OR v_session.installation_id IS DISTINCT FROM p_installation_id
      OR v_session.session_version IS DISTINCT FROM p_session_version
      OR v_session.revoked_at IS NOT NULL
      OR v_session.expires_at <= p_now THEN
      RAISE EXCEPTION 'SESSION_REVOKED' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  RETURN jsonb_build_object(
    'staffId', v_staff.id,
    'role', v_staff.role,
    'merchantId', v_installation.merchant_id,
    'outletId', v_installation.outlet_id,
    'installationId', v_installation.installation_id,
    'sessionVersion', v_staff.session_version,
    'sessionExpiresAt', CASE WHEN p_session_hash IS NULL THEN NULL ELSE to_char(
      v_session.expires_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'
    ) END
  );
END;
$$;

CREATE FUNCTION api_authorize_bearer(
  p_installation_id text,
  p_host text,
  p_staff_id text,
  p_session_version integer,
  p_now timestamptz
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  SELECT taukei_auth_context(
    p_installation_id, p_host, p_staff_id, p_session_version, NULL, p_now
  );
$$;

CREATE FUNCTION api_create_web_session(
  p_installation_id text,
  p_host text,
  p_staff_id text,
  p_session_version integer,
  p_token_hash text,
  p_expires_at timestamptz,
  p_now timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_context jsonb;
BEGIN
  IF p_now IS NULL OR p_expires_at IS NULL
    OR p_expires_at <= p_now OR p_expires_at > p_now + interval '24 hours' THEN
    RAISE EXCEPTION 'INVALID_SESSION_TTL' USING ERRCODE = 'P0001';
  END IF;
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'INVALID_SESSION_TOKEN' USING ERRCODE = 'P0001';
  END IF;
  v_context := taukei_auth_context(
    p_installation_id, p_host, p_staff_id, p_session_version, NULL, p_now
  );
  INSERT INTO web_sessions (
    token_hash, staff_id, installation_id, session_version, created_at, expires_at
  ) VALUES (
    p_token_hash, p_staff_id, p_installation_id, p_session_version, p_now, p_expires_at
  );
  RETURN v_context;
END;
$$;

CREATE FUNCTION api_resolve_web_session(
  p_installation_id text,
  p_host text,
  p_token_hash text,
  p_now timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_session web_sessions%ROWTYPE;
BEGIN
  SELECT * INTO v_session FROM web_sessions WHERE token_hash = p_token_hash;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'SESSION_REVOKED' USING ERRCODE = 'P0001';
  END IF;
  RETURN taukei_auth_context(
    p_installation_id, p_host, v_session.staff_id, v_session.session_version,
    p_token_hash, p_now
  );
END;
$$;

CREATE FUNCTION api_revoke_web_session(
  p_installation_id text,
  p_host text,
  p_token_hash text,
  p_now timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_installation installations%ROWTYPE;
BEGIN
  IF p_now IS NULL OR p_host IS NULL THEN
    RAISE EXCEPTION 'INVALID_AUTH_CONTEXT' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_installation FROM installations
  WHERE installation_id = p_installation_id FOR SHARE;
  IF NOT FOUND OR NOT v_installation.active
    OR NOT EXISTS (
      SELECT 1 FROM outlets o JOIN merchants m ON m.id = o.merchant_id
      WHERE o.id = v_installation.outlet_id AND o.merchant_id = v_installation.merchant_id
        AND o.active AND m.active
    ) THEN
    RAISE EXCEPTION 'INSTALLATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF lower(btrim(p_host)) IS DISTINCT FROM v_installation.allowed_host THEN
    RAISE EXCEPTION 'HOST_NOT_ALLOWED' USING ERRCODE = 'P0001';
  END IF;
  UPDATE web_sessions
  SET revoked_at = p_now
  WHERE token_hash = p_token_hash
    AND installation_id = p_installation_id
    AND revoked_at IS NULL;
  RETURN FOUND;
END;
$$;

CREATE FUNCTION api_create_sale_scoped(
  p_installation_id text,
  p_host text,
  p_staff_id text,
  p_session_version integer,
  p_session_hash text,
  p_checkout_id text,
  p_shift_id text,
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
  v_context jsonb;
  v_outlet_id text;
  v_merchant_id text;
  v_request checkout_requests%ROWTYPE;
  v_existing_checkout checkouts%ROWTYPE;
  v_checkout checkouts%ROWTYPE;
  v_shift shifts%ROWTYPE;
BEGIN
  v_context := taukei_auth_context(
    p_installation_id, p_host, p_staff_id, p_session_version, p_session_hash, p_now
  );
  v_outlet_id := v_context->>'outletId';
  v_merchant_id := v_context->>'merchantId';
  IF p_idempotency_key IS NULL
    OR length(p_idempotency_key) < 16 OR length(p_idempotency_key) > 200 THEN
    RAISE EXCEPTION 'INVALID_IDEMPOTENCY_KEY' USING ERRCODE = 'P0001';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key, 0));
  IF p_checkout_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('taukei-checkout:' || p_checkout_id, 0));
  END IF;
  SELECT * INTO v_request FROM checkout_requests WHERE idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_request.staff_id IS DISTINCT FROM p_staff_id
      OR v_request.checkout_id IS DISTINCT FROM p_checkout_id
      OR v_request.outlet_id IS DISTINCT FROM v_outlet_id
      OR v_request.merchant_id IS DISTINCT FROM v_merchant_id THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = 'P0001';
    END IF;
    SELECT * INTO v_existing_checkout FROM checkouts WHERE id = p_checkout_id;
    IF NOT FOUND
      OR v_existing_checkout.staff_id IS DISTINCT FROM p_staff_id
      OR v_existing_checkout.shift_id IS DISTINCT FROM p_shift_id
      OR v_existing_checkout.outlet_id IS DISTINCT FROM v_request.outlet_id
      OR v_existing_checkout.merchant_id IS DISTINCT FROM v_request.merchant_id
      OR v_existing_checkout.outlet_id IS DISTINCT FROM v_outlet_id
      OR v_existing_checkout.merchant_id IS DISTINCT FROM v_merchant_id THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE = 'P0001';
    END IF;
    RETURN api_create_sale(
      p_checkout_id, p_shift_id, p_staff_id, p_idempotency_key, p_fingerprint,
      p_items, p_method, p_tendered_sen, p_now
    );
  END IF;

  SELECT * INTO v_shift FROM shifts WHERE id = p_shift_id FOR SHARE;
  IF NOT FOUND
    OR v_shift.outlet_id IS DISTINCT FROM v_outlet_id
    OR v_shift.staff_id IS DISTINCT FROM p_staff_id
    OR v_shift.closed_at IS NOT NULL
    OR p_now < v_shift.opened_at THEN
    RAISE EXCEPTION 'SHIFT_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  -- Authorize a stored checkout against this shift before the inner function
  -- can distinguish its paid state. Unauthorized targets look missing.
  SELECT * INTO v_checkout FROM checkouts WHERE id = p_checkout_id;
  IF FOUND THEN
    IF v_checkout.staff_id IS DISTINCT FROM p_staff_id
      OR v_checkout.shift_id IS DISTINCT FROM p_shift_id
      OR v_checkout.outlet_id IS DISTINCT FROM v_outlet_id
      OR v_checkout.merchant_id IS DISTINCT FROM v_merchant_id THEN
      RAISE EXCEPTION 'CHECKOUT_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  RETURN api_create_sale(
    p_checkout_id, p_shift_id, p_staff_id, p_idempotency_key, p_fingerprint,
    p_items, p_method, p_tendered_sen, p_now
  );
END;
$$;

CREATE FUNCTION api_get_checkout_scoped(
  p_installation_id text,
  p_host text,
  p_checkout_id text,
  p_staff_id text,
  p_session_version integer,
  p_session_hash text,
  p_now timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_context jsonb;
  v_owner text;
  v_outlet text;
  v_merchant text;
BEGIN
  v_context := taukei_auth_context(
    p_installation_id, p_host, p_staff_id, p_session_version, p_session_hash, p_now
  );
  SELECT c.staff_id, c.outlet_id, c.merchant_id INTO v_owner, v_outlet, v_merchant
  FROM checkouts c
  WHERE c.id = p_checkout_id;
  IF NOT FOUND
    OR v_outlet IS DISTINCT FROM (v_context->>'outletId')
    OR v_merchant IS DISTINCT FROM (v_context->>'merchantId')
    OR ((v_context->>'role') = 'cashier' AND v_owner IS DISTINCT FROM p_staff_id) THEN
    RAISE EXCEPTION 'CHECKOUT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  RETURN api_get_checkout(p_checkout_id, p_staff_id);
END;
$$;

CREATE FUNCTION api_export_sales(
  p_installation_id text,
  p_host text,
  p_staff_id text,
  p_session_version integer,
  p_session_hash text,
  p_now timestamptz
)
RETURNS TABLE (
  order_id text,
  receipt_id text,
  order_number text,
  business_date text,
  payment_method text,
  total_sen integer,
  tendered_sen integer,
  change_sen integer,
  status text,
  paid_at text,
  cashier_id text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_context jsonb;
  v_merchant_id text;
BEGIN
  v_context := taukei_auth_context(
    p_installation_id, p_host, p_staff_id, p_session_version, p_session_hash, p_now
  );
  IF (v_context->>'role') NOT IN ('manager', 'owner') THEN
    RAISE EXCEPTION 'ROLE_FORBIDDEN' USING ERRCODE = 'P0001';
  END IF;
  v_merchant_id := v_context->>'merchantId';
  RETURN QUERY
  SELECT
    o.id::text,
    r.id::text,
    o.order_number::text,
    o.business_date::text,
    p.method,
    o.total_sen,
    p.tendered_sen,
    p.change_sen,
    p.status,
    to_char(c.paid_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    o.staff_id
  FROM orders o
  JOIN checkouts c ON c.id = o.checkout_id AND c.order_id = o.id
    AND c.outlet_id = o.outlet_id AND c.merchant_id = o.merchant_id
  JOIN payments p ON p.sale_id = o.sale_id AND p.checkout_id = c.id AND p.status = 'settled'
  JOIN receipts r ON r.order_id = o.id AND r.payment_id = p.id
  WHERE o.merchant_id = v_merchant_id AND o.outlet_id = v_context->>'outletId'
  ORDER BY c.paid_at, o.id;
END;
$$;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;

REVOKE EXECUTE ON FUNCTION api_create_sale(text, text, text, text, text, jsonb, text, integer, timestamptz) FROM taukei_app;
REVOKE EXECUTE ON FUNCTION api_get_checkout(text, text) FROM taukei_app;
REVOKE SELECT ON staff, shifts FROM taukei_app;

GRANT EXECUTE ON FUNCTION api_authorize_bearer(text, text, text, integer, timestamptz) TO taukei_app;
GRANT EXECUTE ON FUNCTION api_create_web_session(text, text, text, integer, text, timestamptz, timestamptz) TO taukei_app;
GRANT EXECUTE ON FUNCTION api_resolve_web_session(text, text, text, timestamptz) TO taukei_app;
GRANT EXECUTE ON FUNCTION api_revoke_web_session(text, text, text, timestamptz) TO taukei_app;
GRANT EXECUTE ON FUNCTION api_create_sale_scoped(text, text, text, integer, text, text, text, text, text, jsonb, text, integer, timestamptz) TO taukei_app;
GRANT EXECUTE ON FUNCTION api_get_checkout_scoped(text, text, text, text, integer, text, timestamptz) TO taukei_app;
GRANT EXECUTE ON FUNCTION api_export_sales(text, text, text, integer, text, timestamptz) TO taukei_app;
