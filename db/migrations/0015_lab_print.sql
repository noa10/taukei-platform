-- Disposable synthetic lab only. Stop writers before an explicit historical import.
BEGIN;
LOCK TABLE installations, shifts, payments, payment_allocations, orders, receipts, kitchen_tickets,
  drawer_events, table_lab.payments, table_lab.allocations IN ACCESS EXCLUSIVE MODE;
DO $$
BEGIN
  IF EXISTS (SELECT FROM drawer_events) OR
    ((EXISTS (SELECT FROM payments) OR EXISTS (SELECT FROM table_lab.payments))
      AND current_setting('taukei.lab_import',true) IS DISTINCT FROM 'synthetic') THEN
    RAISE EXCEPTION 'Fresh drawer fixture required';
  END IF;
END $$;
ALTER TABLE table_lab.payments ADD COLUMN shift_id text REFERENCES shifts;
-- Scalar assignment rejects overlapping shifts. NOT NULL rejects missing history.
UPDATE table_lab.payments p SET shift_id=(
  SELECT s.id FROM shifts s JOIN installations i USING(outlet_id)
  WHERE i.installation_id=p.site AND i.active AND s.staff_id=p.actor
    AND s.opened_at<=p.created AND (s.closed_at IS NULL OR p.created<s.closed_at)
    AND p.amount=(SELECT sum(a.amount) FROM table_lab.allocations a
      WHERE a.site=p.site AND a.payment=p.payment)
);
ALTER TABLE table_lab.payments ALTER COLUMN shift_id SET NOT NULL;
CREATE FUNCTION table_lab.bind_shift() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  SELECT s.id INTO STRICT NEW.shift_id FROM shifts s JOIN installations i USING(outlet_id)
    WHERE i.installation_id=NEW.site AND i.active AND s.staff_id=NEW.actor
      AND s.closed_at IS NULL AND s.opened_at<=clock_timestamp() FOR SHARE OF s;
  RETURN NEW;
END $$;
CREATE TRIGGER bind_shift BEFORE INSERT ON table_lab.payments
FOR EACH ROW EXECUTE FUNCTION table_lab.bind_shift();

CREATE FUNCTION table_lab.fixed_site() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'Use a fresh lab for a different installation';
END $$;
CREATE TRIGGER fixed_site BEFORE INSERT OR DELETE OR UPDATE OF installation_id,merchant_id,outlet_id ON installations
FOR EACH ROW EXECUTE FUNCTION table_lab.fixed_site();

CREATE TABLE table_lab.print_jobs(
  site text NOT NULL REFERENCES installations, id uuid PRIMARY KEY,
  original uuid REFERENCES table_lab.print_jobs, document jsonb NOT NULL,
  actor text REFERENCES staff, reason text, created timestamptz NOT NULL DEFAULT clock_timestamp(),
  attempt uuid UNIQUE, claimed_by text REFERENCES staff, claimed_at timestamptz, stopped_at timestamptz,
  CHECK ((original IS NULL AND actor IS NULL AND reason IS NULL) OR
         (original IS NOT NULL AND actor IS NOT NULL AND reason IS NOT NULL))
);
CREATE UNIQUE INDEX pending_copy ON table_lab.print_jobs(original)
  WHERE original IS NOT NULL AND stopped_at IS NULL;
CREATE FUNCTION table_lab.enqueue() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
DECLARE dest text;
BEGIN
  IF TG_TABLE_SCHEMA='table_lab' THEN
    INSERT INTO table_lab.print_jobs(site,id,document) VALUES(NEW.site,NEW.receipt,
      jsonb_build_object('channel','web','amountSen',NEW.amount,'ticket',NEW.ticket,'receipt',NEW.receipt));
  ELSE
    SELECT installation_id INTO STRICT dest FROM kitchen_tickets WHERE order_id=NEW.order_id;
    INSERT INTO table_lab.print_jobs(site,id,document) VALUES(dest,NEW.id,
      jsonb_build_object('channel','counter','amountSen',NEW.total_sen,'ticket',NEW.receipt_number,'receipt',NEW.id));
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER enqueue_table AFTER INSERT ON table_lab.allocations
FOR EACH ROW EXECUTE FUNCTION table_lab.enqueue();
CREATE TRIGGER enqueue_counter AFTER INSERT ON receipts
FOR EACH ROW EXECUTE FUNCTION table_lab.enqueue();

CREATE FUNCTION public.lab_print(inst text, hostname text, who text, ver integer, op text,
  target uuid, request_id uuid, note text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public AS $$
DECLARE ctx jsonb; job table_lab.print_jobs%ROWTYPE;
BEGIN
  ctx:=taukei_auth_context(inst,hostname,who,ver,NULL,clock_timestamp());
  IF coalesce(ctx->>'role','') NOT IN ('manager','owner') THEN RETURN NULL; END IF;
  IF op='jobs' THEN
    RETURN (SELECT coalesce(jsonb_agg(to_jsonb(j) - 'attempt' ORDER BY created,id),'[]') FROM table_lab.print_jobs j WHERE site=inst);
  ELSIF op='claim' THEN
    -- Commit a review hold before returning bytes to a connector. Never requeue on timeout.
    UPDATE table_lab.print_jobs SET attempt=gen_random_uuid(),claimed_by=who,claimed_at=clock_timestamp()
      WHERE site=inst AND id=target AND claimed_at IS NULL RETURNING * INTO job;
    IF NOT FOUND THEN RETURN NULL; END IF;
  ELSIF op='stop' THEN
    UPDATE table_lab.print_jobs SET stopped_at=coalesce(stopped_at,clock_timestamp())
      WHERE site=inst AND id=target AND attempt=request_id AND claimed_by=who RETURNING * INTO job;
    IF NOT FOUND THEN RETURN NULL; END IF;
  ELSIF op='reprint' AND request_id IS NOT NULL AND length(btrim(note)) BETWEEN 8 AND 240 THEN
    INSERT INTO table_lab.print_jobs(site,id,original,document,actor,reason)
      SELECT inst,request_id,target,document,who,note FROM table_lab.print_jobs
      WHERE site=inst AND id=target AND original IS NULL AND stopped_at IS NOT NULL
      ON CONFLICT DO NOTHING;
    SELECT * INTO job FROM table_lab.print_jobs WHERE site=inst AND id=request_id;
    IF NOT FOUND OR (job.original,job.actor,job.reason) IS DISTINCT FROM (target,who,note) THEN RETURN NULL; END IF;
  ELSE RETURN NULL;
  END IF;
  IF op IN ('claim','stop') THEN RETURN to_jsonb(job); END IF;
  RETURN to_jsonb(job)-'attempt';
END $$;
REVOKE ALL ON FUNCTION public.lab_print FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_print TO taukei_app;

-- One row per payment, never one row per receipt. Keep the source as part of the key.
CREATE TABLE table_lab.ledger(
  site text NOT NULL REFERENCES installations,
  shift_id text NOT NULL REFERENCES shifts,
  channel text NOT NULL CHECK(channel IN ('web','counter')),
  payment_id uuid NOT NULL, amount_sen bigint NOT NULL CHECK(amount_sen>0),
  posted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(site,channel,payment_id)
);
-- Historical receipts never enter the dispatch queue.
INSERT INTO table_lab.ledger(site,shift_id,channel,payment_id,amount_sen,posted_at)
  SELECT site,shift_id,'web',payment,amount,created FROM table_lab.payments
  UNION ALL
  SELECT k.installation_id,o.shift_id,'counter',p.id,p.total_sen,p.created_at
    FROM payments p JOIN orders o USING(sale_id)
    JOIN receipts r ON r.order_id=o.id AND r.payment_id=p.id
    JOIN kitchen_tickets k ON k.order_id=o.id
    JOIN shifts s ON s.id=o.shift_id AND s.staff_id=o.staff_id
    JOIN installations i ON i.installation_id=k.installation_id AND i.active
      AND i.outlet_id=s.outlet_id
    WHERE p.total_sen=r.total_sen AND o.total_sen=p.total_sen AND p.checkout_id=o.checkout_id
      AND s.opened_at<=p.created_at AND (s.closed_at IS NULL OR p.created_at<s.closed_at)
      AND (SELECT count(*)=1 AND bool_and(a.order_id=o.id AND a.amount_sen=p.total_sen)
           FROM payment_allocations a WHERE a.payment_id=p.id);
DO $$
BEGIN
  IF (SELECT count(*) FROM table_lab.ledger WHERE channel='counter')<>(SELECT count(*) FROM payments)
    OR (SELECT count(*) FROM receipts)<>(SELECT count(*) FROM orders)
    OR (SELECT count(*) FROM orders)<>(SELECT count(*) FROM payments)
    THEN RAISE EXCEPTION 'Incomplete counter history'; END IF;
END $$;
CREATE FUNCTION table_lab.post_payment() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
DECLARE counter payments%ROWTYPE; sid text; dest text;
BEGIN
  IF TG_TABLE_SCHEMA='table_lab' THEN
    INSERT INTO table_lab.ledger(site,shift_id,channel,payment_id,amount_sen)
      VALUES(NEW.site,NEW.shift_id,'web',NEW.payment,NEW.amount);
  ELSE
    SELECT * INTO STRICT counter FROM payments WHERE id=NEW.payment_id AND sale_id=(SELECT sale_id FROM orders WHERE id=NEW.order_id);
    SELECT o.shift_id,k.installation_id INTO STRICT sid,dest FROM orders o
      JOIN kitchen_tickets k ON k.order_id=o.id WHERE o.id=NEW.order_id;
    IF counter.total_sen<>NEW.total_sen THEN RAISE EXCEPTION 'Payment mismatch'; END IF;
    INSERT INTO table_lab.ledger(site,shift_id,channel,payment_id,amount_sen)
      VALUES(dest,sid,'counter',counter.id,counter.total_sen);
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER post_table AFTER INSERT ON table_lab.payments
FOR EACH ROW EXECUTE FUNCTION table_lab.post_payment();
CREATE TRIGGER post_counter AFTER INSERT ON receipts
FOR EACH ROW EXECUTE FUNCTION table_lab.post_payment();

-- The strict profile has one installation per database. Serialize against
-- closing counts, including attempts to open a replacement shift.
CREATE TABLE table_lab.resolutions(
  count_id uuid PRIMARY KEY REFERENCES drawer_events, id uuid UNIQUE NOT NULL,
  manager text NOT NULL REFERENCES staff, reason text NOT NULL,
  resolved_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
-- Prepared cashier readback and strict settlement both consult this gate
-- before allocating order numbers. Paid replay remains lookup-only.
ALTER FUNCTION public.current_register_quote() RENAME TO register_quote_before_lab;
CREATE FUNCTION public.current_register_quote() RETURNS boolean LANGUAGE plpgsql VOLATILE
SET search_path=pg_catalog,public AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(51001,1);
  IF EXISTS (SELECT FROM drawer_events d WHERE d.kind='count' AND d.snapshot->>'state'='hold'
    AND NOT EXISTS (SELECT FROM table_lab.resolutions r WHERE r.count_id=d.event_id))
    THEN RETURN false; END IF;
  RETURN public.register_quote_before_lab();
END $$;
REVOKE ALL ON FUNCTION public.current_register_quote() FROM PUBLIC,taukei_app;

CREATE FUNCTION table_lab.guard_hold() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(51001,1);
  IF TG_TABLE_NAME='drawer_events' THEN
    IF EXISTS(SELECT FROM table_lab.resolutions WHERE id=NEW.event_id) THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
    END IF;
    RETURN NEW;
  ELSIF TG_TABLE_NAME='shifts' THEN
    IF NEW.closed_at IS NOT NULL THEN RETURN NEW; END IF;
    IF EXISTS(SELECT FROM drawer_events WHERE shift_id=NEW.id AND kind='count') THEN
      RAISE EXCEPTION 'DRAWER_HOLD';
    END IF;
  END IF;
  IF EXISTS
    (SELECT FROM drawer_events WHERE kind='count' AND snapshot->>'state'='hold' AND NOT EXISTS (SELECT FROM table_lab.resolutions WHERE count_id=event_id))
    THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER serialize_count BEFORE INSERT ON drawer_events
FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold();
CREATE TRIGGER no_shift_on_hold BEFORE INSERT OR UPDATE OF closed_at ON shifts
FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold();
CREATE TRIGGER no_service_on_hold BEFORE UPDATE ON table_lab.service
FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold();
CREATE TRIGGER no_table_on_hold BEFORE INSERT ON table_lab.payments
FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold();
CREATE TRIGGER no_intent_on_hold BEFORE INSERT ON cash_intents
FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold();
CREATE TRIGGER no_sale_on_hold BEFORE INSERT ON payments
FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold();

CREATE OR REPLACE FUNCTION api_drawer(inst text, hostname text, who text, ver integer, sess text,
  at_time timestamptz, sid text, operation text, eid uuid, amount integer, evidence text, observed text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
  ctx jsonb;
  sh shifts%ROWTYPE;
  prior drawer_events%ROWTYPE;
  decision table_lab.resolutions%ROWTYPE;
  sales bigint;
  web bigint;
  moved bigint;
  expected bigint;
  result jsonb;
  revision text;
BEGIN
  ctx := taukei_auth_context(inst,hostname,who,ver,sess,at_time);
  IF coalesce(ctx->>'role','') NOT IN ('manager','owner') THEN RETURN NULL; END IF;
  SELECT * INTO sh FROM shifts WHERE id=sid AND outlet_id=ctx->>'outletId'
    AND opened_at<=at_time AND staff_id<>who FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF EXISTS (SELECT FROM drawer_events WHERE shift_id=sid AND installation_id<>inst)
    OR EXISTS (SELECT FROM cash_intents WHERE shift_id=sid AND installation_id<>inst)
    THEN RETURN NULL; END IF;
  IF operation<>'read' THEN PERFORM pg_advisory_xact_lock(51001,1); END IF;
  IF EXISTS (SELECT FROM drawer_events d WHERE d.shift_id=sid AND d.kind='count' AND
    (sh.closed_at IS NULL OR d.snapshot->>'observed' IS DISTINCT FROM
      ((SELECT count(*) FROM table_lab.ledger WHERE shift_id=sid)::text || ':' ||
       (SELECT count(*) FROM drawer_events WHERE shift_id=sid AND kind='movement')::text)))
    THEN RETURN NULL; END IF;
  IF operation IN ('read','resolve') THEN
    SELECT * INTO prior FROM drawer_events WHERE shift_id=sid AND kind='count';
    IF operation='resolve' THEN
      IF NOT FOUND OR sh.closed_at IS NULL OR prior.snapshot->>'state' IS DISTINCT FROM 'hold'
        OR observed IS DISTINCT FROM prior.snapshot->>'observed'
        OR amount IS DISTINCT FROM (prior.snapshot->>'varianceSen')::integer
        OR eid IS NULL OR evidence IS NULL OR length(btrim(evidence)) NOT BETWEEN 8 AND 240
        OR EXISTS(SELECT FROM drawer_events WHERE event_id=eid) THEN RETURN NULL; END IF;
      PERFORM pg_advisory_xact_lock(51001,1);
      INSERT INTO table_lab.resolutions(count_id,id,manager,reason)
        VALUES(prior.event_id,eid,who,evidence) ON CONFLICT DO NOTHING;
    END IF;
    IF prior.event_id IS NOT NULL THEN
      SELECT * INTO decision FROM table_lab.resolutions WHERE count_id=prior.event_id;
      IF operation='resolve' AND (decision.id,decision.manager,decision.reason)
        IS DISTINCT FROM (eid,who,evidence) THEN RETURN NULL; END IF;
      IF FOUND THEN RETURN prior.snapshot || jsonb_build_object('state','resolved','resolution',to_jsonb(decision)); END IF;
      RETURN prior.snapshot;
    END IF;
  ELSE
    IF operation IS NULL OR operation NOT IN ('count','movement') OR eid IS NULL
      OR amount IS NULL OR evidence IS NULL OR length(btrim(evidence)) NOT BETWEEN 8 AND 240
      OR (operation='movement' AND amount=0) OR (operation='count' AND amount<0)
      THEN RETURN NULL; END IF;
    SELECT * INTO prior FROM drawer_events WHERE event_id=eid;
    IF FOUND THEN
      IF prior.snapshot->>'observed' IS DISTINCT FROM observed OR (prior.shift_id,prior.actor,prior.kind,prior.amount_sen,prior.note)
        IS DISTINCT FROM (sid,who,operation,amount,evidence) THEN RETURN NULL; END IF;
      RETURN prior.snapshot;
    END IF;
  END IF;
  IF sh.closed_at IS NOT NULL THEN RETURN NULL; END IF;
  IF EXISTS (SELECT FROM table_lab.ledger WHERE shift_id=sid AND site<>inst) THEN RETURN NULL; END IF;
  SELECT coalesce(sum(l.amount_sen) FILTER (WHERE channel='counter'),0),
         coalesce(sum(l.amount_sen) FILTER (WHERE channel='web'),0),
         count(*)::text || ':' || (SELECT count(*) FROM drawer_events WHERE shift_id=sid)
    INTO sales,web,revision FROM table_lab.ledger l WHERE l.site=inst AND l.shift_id=sid;
  SELECT coalesce(sum(amount_sen),0) INTO moved FROM drawer_events WHERE shift_id=sid AND kind='movement';
  IF operation<>'read' AND observed IS DISTINCT FROM revision THEN RETURN NULL; END IF;
  IF operation='movement' THEN moved:=moved+amount; END IF;
  expected:=sh.opening_float_sen+sales+web+moved;
  IF expected<0 OR expected>2147483647 THEN RETURN NULL; END IF;
  result:=jsonb_build_object('observed',revision,'shiftId',sid,'installationId',inst,'openingSen',sh.opening_float_sen,
    'cashSalesSen',sales+web,'webSen',web,'counterSen',sales,'movementSen',moved,'expectedSen',expected,'state','open');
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
COMMIT;
