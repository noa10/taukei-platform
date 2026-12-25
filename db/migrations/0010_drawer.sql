-- Optional supervised synthetic shift rehearsal after 0009.
BEGIN;

CREATE OR REPLACE FUNCTION public.api_installation_ready(site text, hosts text[]) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT (SELECT count(*) FROM installations WHERE active)=1 AND EXISTS (
    SELECT FROM public.installations i
    JOIN public.merchants m ON m.id=i.merchant_id
    JOIN public.outlets o ON o.id=i.outlet_id AND o.merchant_id=m.id
    WHERE i.installation_id=site AND i.active AND i.allowed_host=ANY(hosts)
      AND m.active AND o.active
  )
$$;
CREATE FUNCTION advance_staff_version() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  IF NEW.session_version < OLD.session_version THEN RAISE EXCEPTION 'SESSION_REVOKED'; END IF;
  IF NEW.role<>OLD.role OR NEW.active<>OLD.active THEN
    NEW.session_version:=greatest(NEW.session_version,OLD.session_version+1);
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION advance_staff_version FROM PUBLIC;
CREATE TRIGGER staff_rotation BEFORE UPDATE ON staff FOR EACH ROW EXECUTE FUNCTION advance_staff_version();

CREATE TABLE drawer_events (
  event_id uuid PRIMARY KEY,
  installation_id text NOT NULL REFERENCES installations,
  shift_id text NOT NULL REFERENCES shifts,
  actor text NOT NULL REFERENCES staff,
  kind text NOT NULL CHECK (kind IN ('movement','count')),
  amount_sen integer NOT NULL,
  note text NOT NULL CHECK (length(btrim(note)) BETWEEN 8 AND 240),
  snapshot jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE UNIQUE INDEX drawer_count_once ON drawer_events(shift_id) WHERE kind='count';
REVOKE ALL ON drawer_events FROM PUBLIC,taukei_app;

-- An in-flight prepare must not insert an intent after a manager locks the shift.
CREATE FUNCTION guard_drawer_intent() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  PERFORM FROM shifts WHERE id=NEW.shift_id AND closed_at IS NULL FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIFT_UNAVAILABLE' USING ERRCODE='P0001'; END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION guard_drawer_intent FROM PUBLIC;
CREATE TRIGGER drawer_open BEFORE INSERT ON cash_intents
FOR EACH ROW EXECUTE FUNCTION guard_drawer_intent();

CREATE FUNCTION api_drawer(inst text, hostname text, who text, ver integer, sess text,
  at_time timestamptz, sid text, operation text, eid uuid, amount integer, evidence text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
  ctx jsonb;
  sh shifts%ROWTYPE;
  prior drawer_events%ROWTYPE;
  sales bigint;
  moved bigint;
  expected bigint;
  result jsonb;
BEGIN
  ctx := taukei_auth_context(inst,hostname,who,ver,sess,at_time);
  IF coalesce(ctx->>'role','') NOT IN ('manager','owner') THEN RETURN NULL; END IF;
  SELECT * INTO sh FROM shifts WHERE id=sid AND outlet_id=ctx->>'outletId'
    AND opened_at<=at_time AND staff_id<>who FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF EXISTS (SELECT FROM drawer_events WHERE shift_id=sid AND installation_id<>inst)
    OR EXISTS (SELECT FROM cash_intents WHERE shift_id=sid AND installation_id<>inst)
    THEN RETURN NULL; END IF;
  IF operation='read' THEN
    SELECT * INTO prior FROM drawer_events WHERE shift_id=sid AND kind='count';
    IF FOUND THEN RETURN prior.snapshot; END IF;
  ELSE
    IF operation IS NULL OR operation NOT IN ('count','movement') OR eid IS NULL
      OR amount IS NULL OR evidence IS NULL OR length(btrim(evidence)) NOT BETWEEN 8 AND 240
      OR (operation='movement' AND amount=0) OR (operation='count' AND amount<0)
      THEN RETURN NULL; END IF;
    SELECT * INTO prior FROM drawer_events WHERE event_id=eid;
    IF FOUND THEN
      IF (prior.shift_id,prior.actor,prior.kind,prior.amount_sen,prior.note)
        IS DISTINCT FROM (sid,who,operation,amount,evidence) THEN RETURN NULL; END IF;
      RETURN prior.snapshot;
    END IF;
  END IF;
  IF sh.closed_at IS NOT NULL THEN RETURN NULL; END IF;
  SELECT coalesce(sum(p.total_sen),0) INTO sales FROM payments p JOIN orders o USING(sale_id)
    WHERE o.shift_id=sid AND p.status='settled' AND p.method='cash';
  SELECT coalesce(sum(amount_sen),0) INTO moved FROM drawer_events WHERE shift_id=sid AND kind='movement';
  IF operation='movement' THEN moved:=moved+amount; END IF;
  expected:=sh.opening_float_sen+sales+moved;
  IF expected<0 OR expected>2147483647 THEN RETURN NULL; END IF;
  result:=jsonb_build_object('shiftId',sid,'installationId',inst,'openingSen',sh.opening_float_sen,
    'cashSalesSen',sales,'movementSen',moved,'expectedSen',expected,'state','open');
  IF operation='read' THEN RETURN result; END IF;
  result:=result||jsonb_build_object('eventId',eid,'manager',who,'recordedAt',clock_timestamp());
  IF operation='count' THEN
    IF EXISTS (SELECT FROM cash_intents i WHERE i.shift_id=sid
      AND NOT EXISTS (SELECT FROM payments p WHERE p.checkout_id=i.checkout_id)
      AND NOT EXISTS (SELECT FROM no_cash_releases n WHERE n.checkout_id=i.checkout_id))
      OR EXISTS (SELECT FROM checkouts WHERE shift_id=sid AND status<>'paid') THEN RETURN NULL; END IF;
    UPDATE shifts SET closed_at=clock_timestamp() WHERE id=sid;
    result:=result||jsonb_build_object('countedSen',amount,'varianceSen',amount-expected,
      'state',CASE WHEN amount=expected THEN 'balanced' ELSE 'hold' END);
  END IF;
  INSERT INTO drawer_events(event_id,installation_id,shift_id,actor,kind,amount_sen,note,snapshot)
    VALUES(eid,inst,sid,who,operation,amount,evidence,result) ON CONFLICT DO NOTHING;
  IF NOT FOUND THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT' USING ERRCODE='P0001'; END IF;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION api_drawer FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api_drawer TO taukei_app;
COMMIT;
