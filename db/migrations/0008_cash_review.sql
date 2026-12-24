-- Apply after 0006 (0007 remains an optional strict cutover).
BEGIN;
CREATE FUNCTION current_register_quote() RETURNS boolean LANGUAGE sql VOLATILE
SET search_path=pg_catalog,public AS $$
 SELECT EXISTS(SELECT FROM menu_items p JOIN product_modifiers pm ON pm.product_id=p.id
   JOIN modifiers m ON m.id=pm.modifier_id
   WHERE p.id='nasi-lemak-ayam' AND p.active AND p.price_sen=1200
     AND m.id='extra-ayam' AND m.active AND m.price_sen=300 FOR SHARE OF p,pm,m)
$$;
REVOKE ALL ON FUNCTION current_register_quote FROM PUBLIC;
ALTER FUNCTION api_cash_intent RENAME TO cash_intent_v6;
REVOKE ALL ON FUNCTION cash_intent_v6 FROM taukei_app,PUBLIC;
CREATE FUNCTION api_cash_intent(inst text, hostname text, actor text, ver integer, sess text,
  at_time timestamptz, action_name text, cid text, shift_key text, idem text, fp text,
  tender integer, expected text, reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE result jsonb; ctx jsonb;
BEGIN
  result := cash_intent_v6(inst,hostname,actor,ver,sess,at_time,action_name,cid,shift_key,idem,fp,tender,expected,reason);
  IF result->>'state'='prepared' THEN
    ctx := taukei_auth_context(inst,hostname,actor,ver,sess,at_time);
    IF ctx->>'role'='cashier' AND (NOT api_cash_shift(inst,hostname,actor,ver,sess,at_time,result->>'shiftId')
      OR EXISTS(SELECT FROM retired_idempotency_keys WHERE idempotency_key=idem)
      OR NOT current_register_quote()) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001';
    END IF;
  END IF;
  RETURN result;
END $$;

-- Check bound attempts before either non-transactional sequence advances.
ALTER FUNCTION api_create_sale RENAME TO create_sale_v6;
CREATE FUNCTION api_create_sale(p_checkout_id text,p_shift_id text,p_staff_id text,
 p_idempotency_key text,p_fingerprint text,p_items jsonb,p_method text,p_tendered_sen integer,p_now timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE i cash_intents%ROWTYPE;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_idempotency_key,0));
  PERFORM pg_advisory_xact_lock(hashtextextended('taukei-checkout:'||p_checkout_id,0));
  -- Preserve the original retired-key rejection and validation order.
  IF EXISTS(SELECT FROM retired_idempotency_keys WHERE idempotency_key=p_idempotency_key) THEN
    RETURN create_sale_v6(p_checkout_id,p_shift_id,p_staff_id,p_idempotency_key,p_fingerprint,p_items,p_method,p_tendered_sen,p_now);
  END IF;
  -- Paid rows still follow legacy replay/conflict rules; inspect all other bound attempts.
  IF NOT EXISTS(SELECT FROM checkouts WHERE id=p_checkout_id AND (status='paid' OR order_id IS NOT NULL)) THEN
    SELECT * INTO i FROM cash_intents WHERE checkout_id=p_checkout_id;
    IF FOUND THEN
      IF (i.cashier,i.shift_id,i.request_key,i.fingerprint,i.tendered_sen) IS DISTINCT FROM
         (p_staff_id,p_shift_id,p_idempotency_key,p_fingerprint,p_tendered_sen)
         OR EXISTS(SELECT FROM no_cash_releases WHERE checkout_id=p_checkout_id)
         OR p_items IS DISTINCT FROM '[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}]'::jsonb
         OR p_method IS DISTINCT FROM 'cash'
         OR p_tendered_sen IS NULL OR p_tendered_sen NOT BETWEEN 1500 AND 2000000000
         OR NOT current_register_quote() THEN
        RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001';
      END IF;
    ELSIF EXISTS(SELECT FROM cash_intents WHERE request_key=p_idempotency_key) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001';
    END IF;
  END IF;
  RETURN create_sale_v6(p_checkout_id,p_shift_id,p_staff_id,p_idempotency_key,p_fingerprint,p_items,p_method,p_tendered_sen,p_now);
END $$;
REVOKE ALL ON FUNCTION api_create_sale,create_sale_v6 FROM PUBLIC,taukei_app;

CREATE FUNCTION api_paid_review(inst text, hostname text, actor text, ver integer, sess text,
  at_time timestamptz, cid text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public AS $$
DECLARE ctx jsonb;
BEGIN
  ctx := taukei_auth_context(inst,hostname,actor,ver,sess,at_time);
  IF ctx->>'role' IN ('manager','owner') THEN
    RETURN (SELECT jsonb_build_object('checkoutId',cid,'receiptId',a.receipt_id,'manager',a.manager_id,
      'reason',a.reason,'resolvedAt',a.resolved_at,'installationId',inst)
      FROM cash_resolutions a JOIN checkouts c ON c.id=a.checkout_id WHERE a.checkout_id=cid
      AND a.installation_id=inst AND a.outlet_id=ctx->>'outletId' AND c.merchant_id=ctx->>'merchantId');
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION api_cash_intent,api_paid_review FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api_cash_intent,api_paid_review TO taukei_app;
COMMIT;
