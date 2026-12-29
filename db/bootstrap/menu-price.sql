-- Direct execution restricted to provisioning. The station wrapper checks device permissions. Owner and enrolled station must still be current.
BEGIN;
CREATE TABLE menu_price_history (
  site_id text NOT NULL, actor_id text NOT NULL REFERENCES staff, fingerprint text NOT NULL,
  product_id text NOT NULL, modifier_id text, previous_sen integer NOT NULL,
  price_sen integer NOT NULL, changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY(site_id,fingerprint) REFERENCES station_devices
);
REVOKE ALL ON menu_price_history FROM PUBLIC,taukei_app;

CREATE FUNCTION owner_price(site text, hostname text, actor text, ver integer, pin text,
  product text, extra text, expected integer, replacement integer)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,public AS $$
DECLARE ctx jsonb;
BEGIN
  ctx:=taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
  IF ctx->>'role' IS DISTINCT FROM 'owner' THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  PERFORM station_command(site,hostname,actor,ver,pin,'catalog','{}');
  IF replacement IS NULL OR replacement < 0 OR
     replacement=expected THEN RAISE EXCEPTION 'INVALID_ITEM'; END IF;
  -- Prices are global. Refuse edits that would change another outlet or item.
  LOCK TABLE outlet_products,product_modifiers IN SHARE ROW EXCLUSIVE MODE;
  IF NOT EXISTS(SELECT FROM outlet_products WHERE product_id=product AND outlet_id=ctx->>'outletId')
    OR EXISTS(SELECT FROM outlet_products WHERE product_id=product AND outlet_id<>ctx->>'outletId')
    THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  IF extra IS NULL THEN
    UPDATE menu_items SET price_sen=replacement WHERE id=product AND active AND price_sen=expected;
  ELSE
    IF NOT EXISTS(SELECT FROM product_modifiers WHERE product_id=product AND modifier_id=extra)
      OR EXISTS(SELECT FROM product_modifiers WHERE product_id<>product AND modifier_id=extra)
      THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    UPDATE modifiers SET price_sen=replacement WHERE id=extra AND active AND price_sen=expected;
  END IF;
  IF NOT FOUND THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  INSERT INTO menu_price_history(site_id,actor_id,fingerprint,product_id,modifier_id,previous_sen,price_sen)
    VALUES(site,actor,pin,product,extra,expected,replacement);
END $$;
REVOKE ALL ON FUNCTION owner_price(text,text,text,integer,text,text,text,integer,integer) FROM PUBLIC,taukei_app;
COMMIT;
