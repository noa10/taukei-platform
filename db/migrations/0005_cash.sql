BEGIN;
CREATE TABLE cash_resolutions (
  checkout_id text PRIMARY KEY REFERENCES checkouts(id),
  receipt_id uuid NOT NULL REFERENCES receipts(id),
  manager_id text NOT NULL REFERENCES staff(id),
  outlet_id text NOT NULL,
  installation_id text NOT NULL,
  reason text NOT NULL CHECK (length(trim(reason)) BETWEEN 8 AND 240),
  resolved_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON cash_resolutions FROM PUBLIC, taukei_app;

CREATE FUNCTION api_cash_shift(inst text, hostname text, actor text, ver integer, sess text, at_time timestamptz, shift_key text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE ctx jsonb;
BEGIN
  ctx := taukei_auth_context(inst, hostname, actor, ver, sess, at_time);
  RETURN ctx->>'role' = 'cashier' AND EXISTS (
    SELECT FROM shifts s WHERE s.id = shift_key AND s.staff_id = actor
    AND s.outlet_id = ctx->>'outletId' AND s.closed_at IS NULL AND s.opened_at <= at_time
  );
END $$;

-- Confirm a matched, paid receipt only. No sale, refund or change is issued.
CREATE FUNCTION api_confirm_cash(inst text, hostname text, actor text, ver integer, sess text, at_time timestamptz,
  checkout_key text, receipt_key text, explanation text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE ctx jsonb;
BEGIN
  ctx := taukei_auth_context(inst, hostname, actor, ver, sess, at_time);
  IF coalesce(ctx->>'role','') NOT IN ('manager','owner') THEN RETURN false; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('taukei-checkout:' || checkout_key, 0));
  INSERT INTO cash_resolutions(checkout_id, receipt_id, manager_id, outlet_id, installation_id, reason)
    SELECT c.id, r.id, actor, c.outlet_id, inst, explanation
    FROM checkouts c JOIN receipts r ON r.order_id = c.order_id
    WHERE c.status = 'paid' AND c.id = checkout_key AND r.id::text = receipt_key
      AND c.outlet_id = ctx->>'outletId' AND c.merchant_id = ctx->>'merchantId'
    ON CONFLICT DO NOTHING;
  RETURN EXISTS (SELECT FROM cash_resolutions a WHERE a.checkout_id = checkout_key
    AND a.receipt_id::text = receipt_key AND a.manager_id = actor AND a.reason = explanation
    AND a.installation_id = inst AND a.outlet_id = ctx->>'outletId');
END $$;
REVOKE ALL ON FUNCTION api_cash_shift, api_confirm_cash FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api_cash_shift, api_confirm_cash TO taukei_app;
COMMIT;
