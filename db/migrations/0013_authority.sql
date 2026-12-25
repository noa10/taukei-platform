BEGIN;
-- Never infer a generation for pre-upgrade attempts. Preserve paid replay and manager inspection.
CREATE TABLE intent_authority (
  checkout_id text PRIMARY KEY REFERENCES cash_intents,
  generation integer NOT NULL
);
REVOKE ALL ON intent_authority FROM PUBLIC,taukei_app;
CREATE FUNCTION bind_intent_authority() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  INSERT INTO intent_authority VALUES(NEW.checkout_id,
    (SELECT session_version FROM staff WHERE id=NEW.cashier AND active FOR SHARE));
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION bind_intent_authority FROM PUBLIC;
CREATE TRIGGER bind_authority AFTER INSERT ON cash_intents
FOR EACH ROW EXECUTE FUNCTION bind_intent_authority();

CREATE OR REPLACE FUNCTION api_cash_intent(inst text, hostname text, actor text, ver integer, sess text,
  at_time timestamptz, action_name text, cid text, shift_key text, idem text, fp text,
  tender integer, expected text, reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE result jsonb; ctx jsonb;
BEGIN
  result := cash_intent_v6(inst,hostname,actor,ver,sess,at_time,action_name,cid,shift_key,idem,fp,tender,expected,reason);
  IF result->>'state'='prepared' THEN
    ctx := taukei_auth_context(inst,hostname,actor,ver,sess,at_time);
    IF ctx->>'role'='cashier' AND (NOT EXISTS (SELECT FROM intent_authority WHERE checkout_id=cid AND generation=ver) OR NOT api_cash_shift(inst,hostname,actor,ver,sess,at_time,result->>'shiftId')
      OR EXISTS(SELECT FROM retired_idempotency_keys WHERE idempotency_key=idem)
      OR NOT current_register_quote()) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001';
    END IF;
  END IF;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION api_create_sale(p_checkout_id text,p_shift_id text,p_staff_id text,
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
      IF NOT EXISTS (SELECT FROM intent_authority a JOIN staff s ON s.id=i.cashier
          WHERE a.checkout_id=i.checkout_id AND a.generation=s.session_version AND s.active FOR SHARE OF s)
         OR (i.cashier,i.shift_id,i.request_key,i.fingerprint,i.tendered_sen) IS DISTINCT FROM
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

REVOKE EXECUTE ON FUNCTION worker_claim_events(text,integer) FROM PUBLIC,taukei_app;
CREATE FUNCTION worker_claim_events(p_site text, p_worker_id text, p_limit integer)
RETURNS TABLE (
  id uuid,
  job_id text,
  order_id uuid,
  revision integer,
  attempts integer,
  payload jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF p_worker_id IS NULL OR length(p_worker_id) < 1 OR p_limit NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'INVALID_WORKER_CLAIM' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  WITH candidates AS (
    SELECT e.id
    FROM outbox_events e
    JOIN orders o ON o.id=e.order_id
    JOIN installations i ON (i.merchant_id,i.outlet_id)=(o.merchant_id,o.outlet_id)
    WHERE i.active AND i.installation_id=p_site
      AND NOT EXISTS (SELECT FROM installations j WHERE j.active AND j.outlet_id=i.outlet_id AND j.installation_id<>p_site)
      AND ((e.status IN ('pending', 'failed') AND e.available_at <= now())
       OR (e.status = 'publishing' AND e.claimed_at < now() - interval '5 minutes'))
    ORDER BY e.created_at, e.id
    FOR UPDATE OF e SKIP LOCKED
    LIMIT p_limit
  )
  UPDATE outbox_events e
  SET status = 'publishing', claimed_at = now(), claimed_by = p_worker_id,
      attempts = e.attempts + 1, last_error = NULL
  FROM candidates c
  WHERE e.id = c.id
  RETURNING e.id, e.job_id, e.order_id, e.revision, e.attempts, e.payload;
END;
$$;
REVOKE ALL ON FUNCTION worker_claim_events(text,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION worker_claim_events(text,text,integer) TO taukei_app;

CREATE OR REPLACE FUNCTION public.api_installation_ready(site text, hosts text[]) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT EXISTS (
    SELECT FROM public.installations i
    JOIN public.merchants m ON m.id=i.merchant_id
    JOIN public.outlets o ON o.id=i.outlet_id AND o.merchant_id=m.id
    WHERE i.installation_id=site AND i.active AND i.allowed_host=ANY(hosts)
      AND m.active AND o.active
      AND NOT EXISTS (SELECT FROM installations other WHERE other.active
        AND other.outlet_id=i.outlet_id AND other.installation_id<>site)
  )
$$;
COMMIT;
