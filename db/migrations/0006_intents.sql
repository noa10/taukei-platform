BEGIN;
CREATE TABLE cash_intents (
  checkout_id text PRIMARY KEY,
  installation_id text NOT NULL REFERENCES installations,
  outlet_id text NOT NULL,
  merchant_id text NOT NULL,
  cashier text NOT NULL REFERENCES staff(id),
  shift_id text NOT NULL REFERENCES shifts(id),
  request_key text UNIQUE NOT NULL,
  fingerprint text NOT NULL,
  tendered_sen integer NOT NULL,
  revision uuid NOT NULL DEFAULT gen_random_uuid(),
  prepared_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  FOREIGN KEY(outlet_id,merchant_id) REFERENCES outlets(id,merchant_id)
);
CREATE TABLE no_cash_releases (
  checkout_id text PRIMARY KEY REFERENCES cash_intents,
  manager text NOT NULL REFERENCES staff(id),
  evidence text NOT NULL CHECK(length(trim(evidence)) BETWEEN 8 AND 240),
  released_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON cash_intents, no_cash_releases FROM PUBLIC, taukei_app;

-- Sales take the same checkout lock before writing. Reject every key on a
-- released checkout, including delayed requests from pre-intent clients.
CREATE FUNCTION enforce_cash_intent() RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, public AS $$
BEGIN
  IF EXISTS (SELECT FROM no_cash_releases WHERE checkout_id = NEW.checkout_id)
    OR EXISTS (SELECT FROM cash_intents i WHERE
      (i.checkout_id = NEW.checkout_id OR i.request_key = NEW.idempotency_key)
      AND (i.checkout_id <> NEW.checkout_id OR i.request_key <> NEW.idempotency_key
        OR i.cashier <> NEW.staff_id OR i.fingerprint <> NEW.payload_fingerprint))
  THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001'; END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER cash_intent_guard BEFORE INSERT ON checkout_requests
FOR EACH ROW EXECUTE FUNCTION enforce_cash_intent();

CREATE FUNCTION api_cash_intent(inst text, hostname text, actor text, ver integer, sess text,
  at_time timestamptz, action_name text, cid text, shift_key text, idem text, fp text,
  tender integer, expected text, reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  ctx jsonb;
  intent cash_intents%ROWTYPE;
  decision no_cash_releases%ROWTYPE;
  paid boolean;
BEGIN
  ctx := taukei_auth_context(inst, hostname, actor, ver, sess, at_time);
  IF action_name = 'prepare' THEN
    IF NOT api_cash_shift(inst,hostname,actor,ver,sess,at_time,shift_key) THEN
      RAISE EXCEPTION 'SHIFT_UNAVAILABLE' USING ERRCODE='P0001';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(idem,0));
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('taukei-checkout:' || cid,0));
  paid := EXISTS (SELECT FROM checkouts WHERE id=cid);
  IF action_name='prepare' THEN
    IF paid OR EXISTS (SELECT FROM retired_idempotency_keys WHERE idempotency_key=idem) OR EXISTS (SELECT FROM checkout_requests WHERE idempotency_key=idem)
      THEN RETURN NULL; END IF;
    INSERT INTO cash_intents(checkout_id,installation_id,outlet_id,merchant_id,cashier,shift_id,request_key,fingerprint,tendered_sen)
      VALUES(cid,inst,ctx->>'outletId',ctx->>'merchantId',actor,shift_key,idem,fp,tender)
      ON CONFLICT DO NOTHING;
  END IF;
  SELECT * INTO intent FROM cash_intents WHERE checkout_id=cid AND installation_id=inst
    AND outlet_id=ctx->>'outletId' AND merchant_id=ctx->>'merchantId';
  IF NOT FOUND OR (ctx->>'role' NOT IN ('manager','owner') AND
    (actor<>intent.cashier OR idem IS DISTINCT FROM intent.request_key)) THEN RETURN NULL; END IF;
  IF action_name='prepare' AND (fp IS DISTINCT FROM intent.fingerprint OR idem IS DISTINCT FROM intent.request_key)
    THEN RETURN NULL; END IF;
  IF action_name='release' THEN
    IF paid OR ctx->>'role' NOT IN ('manager','owner') OR actor=intent.cashier
      OR expected IS DISTINCT FROM intent.revision::text THEN RETURN NULL; END IF;
    INSERT INTO no_cash_releases(checkout_id,manager,evidence) VALUES(cid,actor,reason)
      ON CONFLICT DO NOTHING;
  END IF;
  SELECT * INTO decision FROM no_cash_releases WHERE checkout_id=cid;
  IF FOUND AND (action_name='prepare' OR (action_name='release' AND
    (decision.manager<>actor OR decision.evidence IS DISTINCT FROM reason))) THEN RETURN NULL; END IF;
  RETURN jsonb_build_object('checkoutId',cid,'installationId',inst,'cashier',intent.cashier,
    'shiftId',intent.shift_id,'revision',intent.revision,'preparedAt',intent.prepared_at,
    'tenderedSen',intent.tendered_sen,'state',CASE WHEN paid THEN 'committed'
      WHEN decision.checkout_id IS NOT NULL THEN 'released' ELSE 'prepared' END)
    || CASE WHEN decision.checkout_id IS NOT NULL AND ctx->>'role' IN ('manager','owner')
      THEN jsonb_build_object('audit',jsonb_build_object('manager',decision.manager,
        'reason',decision.evidence,'releasedAt',decision.released_at))
      ELSE '{}'::jsonb END;
END $$;
REVOKE ALL ON FUNCTION api_cash_intent, enforce_cash_intent FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api_cash_intent TO taukei_app;
COMMIT;
