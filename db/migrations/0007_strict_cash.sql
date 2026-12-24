-- Cutover for the synthetic RM15 register only. Keep 0006's release guard
-- and all existing settlement/replay records, including legacy receipts.
BEGIN;
CREATE FUNCTION require_register_quote() RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, public AS $$
BEGIN
  IF TG_TABLE_NAME = 'checkouts' THEN
    -- Even owner-side legacy callers must serialize before order allocation.
    PERFORM pg_advisory_xact_lock(hashtextextended('taukei-checkout:' || NEW.id,0));
    IF NOT EXISTS (SELECT FROM cash_intents i WHERE i.checkout_id=NEW.id
        AND i.cashier=NEW.staff_id AND i.shift_id=NEW.shift_id)
      OR EXISTS (SELECT FROM no_cash_releases r WHERE r.checkout_id=NEW.id)
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001'; END IF;
  ELSIF TG_TABLE_NAME = 'cash_intents' THEN
    -- Fires also on the ON CONFLICT path when rechecking an open prompt.
    PERFORM 1 FROM menu_items p JOIN product_modifiers pm ON pm.product_id=p.id
      JOIN modifiers m ON m.id=pm.modifier_id
      WHERE p.id='nasi-lemak-ayam' AND p.active AND p.price_sen=1200
        AND m.id='extra-ayam' AND m.active AND m.price_sen=300
      FOR SHARE OF p,pm,m;
    IF NOT FOUND OR NEW.tendered_sen < 1500 THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001';
    END IF;
  ELSE
    -- The settlement function generated this response from locked menu rows.
    -- Reject a changed component even if the total stayed the same.
    IF NOT EXISTS (
      SELECT FROM cash_intents i JOIN checkouts c ON c.id=i.checkout_id
      WHERE i.checkout_id=NEW.checkout_id AND i.request_key=NEW.idempotency_key
        AND i.cashier=NEW.staff_id AND i.fingerprint=NEW.payload_fingerprint
        AND i.shift_id=c.shift_id AND i.merchant_id=c.merchant_id AND i.outlet_id=c.outlet_id
        AND i.tendered_sen=(NEW.response->>'tenderedSen')::integer
    ) OR NOT (
      NEW.response @> '{"totalSen":1500,"lines":[{"productId":"nasi-lemak-ayam","quantity":1,"unitPriceSen":1500,"modifiers":[{"id":"extra-ayam","priceSen":300}]}]}'::jsonb
      AND jsonb_array_length(NEW.response->'lines')=1
      AND jsonb_array_length(NEW.response#>'{lines,0,modifiers}')=1
    ) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001';
    END IF;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION require_register_quote FROM PUBLIC;
CREATE TRIGGER register_checkout BEFORE INSERT ON checkouts
  FOR EACH ROW EXECUTE FUNCTION require_register_quote();
CREATE TRIGGER register_quote BEFORE INSERT ON cash_intents
  FOR EACH ROW EXECUTE FUNCTION require_register_quote();
CREATE TRIGGER register_settlement BEFORE INSERT ON checkout_requests
  FOR EACH ROW EXECUTE FUNCTION require_register_quote();
COMMIT;
