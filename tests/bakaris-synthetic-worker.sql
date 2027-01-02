\set ON_ERROR_STOP on
-- This function exists only in the psql session of the disposable cluster.
-- The table lock keeps the dedicated binding stable through publication.
CREATE FUNCTION pg_temp.publish_synthetic(site text, host text) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE event record; published integer := 0;
BEGIN
  LOCK TABLE installations IN SHARE MODE;
  IF site IS DISTINCT FROM 'bakaris-synthetic' OR host IS DISTINCT FROM 'pos.bakaris-synthetic.test'
     OR (SELECT count(*) FROM installations) <> 1 OR NOT EXISTS (
       SELECT FROM installations WHERE installation_id='bakaris-synthetic'
         AND allowed_host='pos.bakaris-synthetic.test' AND outlet_id='outlet-bakaris-synthetic'
         AND merchant_id='merchant-bakaris-synthetic' AND active
     ) THEN RAISE EXCEPTION 'Expected dedicated Bakaris synthetic installation'; END IF;
  FOR event IN SELECT * FROM worker_claim_events('bakaris-synthetic','synthetic-test',20) LOOP
    IF event.payload->'schemaVersion' IS DISTINCT FROM '1'::jsonb
       OR event.payload->>'eventId' IS DISTINCT FROM event.id::text
       OR event.job_id IS DISTINCT FROM 'order.updated:'||event.order_id::text||':'||event.revision::text
       OR event.payload->>'type' IS DISTINCT FROM 'order.updated'
       OR event.payload->>'orderId' IS DISTINCT FROM event.order_id::text
       OR event.payload->'revision' IS DISTINCT FROM to_jsonb(event.revision) THEN
      RAISE EXCEPTION 'Outbox payload does not match immutable event metadata';
    END IF;
    IF worker_complete_event(event.id,'synthetic-test') IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'Worker lost its claim';
    END IF;
    published := published + 1;
  END LOOP;
  RETURN published;
END $$;

UPDATE installations SET active=true;
INSERT INTO menu_items VALUES ('rice','Rice',500,true);
INSERT INTO outlet_products VALUES ('outlet-bakaris-synthetic','rice');
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id)
VALUES ('test-shift','owner-bakaris-synthetic',now()-interval '1 minute',0,'outlet-bakaris-synthetic');
INSERT INTO kitchen_access VALUES ('bakaris-synthetic','merchant-bakaris-synthetic','outlet-bakaris-synthetic','owner-bakaris-synthetic');

DO $$
DECLARE sale jsonb; retry jsonb; ticket jsonb; v integer; n integer; v_event_id uuid;
BEGIN
  SELECT session_version INTO STRICT v FROM staff WHERE id='owner-bakaris-synthetic';
  sale := api_create_sale_scoped('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',v,NULL,
    'synthetic-checkout','test-shift','synthetic-request-0001',repeat('a',64),
    '[{"productId":"rice","quantity":2,"modifierIds":[]}]','cash',1000,now());
  retry := api_create_sale_scoped('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',v,NULL,
    'synthetic-checkout','test-shift','synthetic-request-0001',repeat('a',64),
    '[{"productId":"rice","quantity":2,"modifierIds":[]}]','cash',1000,now());
  IF sale IS DISTINCT FROM retry OR (SELECT count(*) FROM outbox_events) <> 1 THEN
    RAISE EXCEPTION 'sale retry created a different result or event'; END IF;
  SELECT e.id INTO STRICT v_event_id FROM outbox_events e;
  -- Wrong site, host, nulls, a changed database binding and an additional inactive
  -- installation must fail before claiming even a single event.
  FOR n IN 1..5 LOOP
    IF n=5 THEN UPDATE installations SET allowed_host='other.example.org'; END IF;
    BEGIN
      PERFORM pg_temp.publish_synthetic(CASE WHEN n=1 THEN 'central' WHEN n=3 THEN NULL ELSE 'bakaris-synthetic' END,
        CASE WHEN n=2 THEN 'pos.example.org' WHEN n=4 THEN NULL ELSE 'pos.bakaris-synthetic.test' END);
      RAISE EXCEPTION 'guard accepted invalid binding' USING ERRCODE='XX000';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM <> 'Expected dedicated Bakaris synthetic installation' THEN RAISE; END IF;
    END;
    IF EXISTS (SELECT FROM outbox_events WHERE status<>'pending' OR attempts<>0) THEN
      RAISE EXCEPTION 'guard changed an event'; END IF;
  END LOOP;
  UPDATE installations SET allowed_host='pos.bakaris-synthetic.test';
  -- Roll back the extra identity because installation identity is immutable.
  BEGIN
    INSERT INTO installations(installation_id,merchant_id,outlet_id,allowed_host,active)
      VALUES ('foreign','merchant-bakaris-synthetic','outlet-bakaris-synthetic','foreign.example.org',false);
    BEGIN
      PERFORM pg_temp.publish_synthetic('bakaris-synthetic','pos.bakaris-synthetic.test');
      RAISE EXCEPTION 'guard accepted extra installation' USING ERRCODE='XX000';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM <> 'Expected dedicated Bakaris synthetic installation' THEN RAISE; END IF;
    END;
    IF EXISTS (SELECT FROM outbox_events WHERE status<>'pending' OR attempts<>0) THEN
      RAISE EXCEPTION 'guard changed an event'; END IF;
    RAISE EXCEPTION 'rollback foreign fixture' USING ERRCODE='ZX001';
  EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;
  END;
  n := pg_temp.publish_synthetic('bakaris-synthetic','pos.bakaris-synthetic.test');
  IF n <> 1 THEN RAISE EXCEPTION 'first publication count %',n; END IF;
  n := pg_temp.publish_synthetic('bakaris-synthetic','pos.bakaris-synthetic.test');
  IF n <> 0 THEN RAISE EXCEPTION 'repeat publication count %',n; END IF;
  IF worker_complete_event(v_event_id,'synthetic-test') IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'repeat completion succeeded'; END IF;
  IF NOT EXISTS (SELECT FROM outbox_events e JOIN kitchen_tickets k ON k.order_id=e.order_id AND k.event_id=e.id
    WHERE e.id=v_event_id AND e.status='published' AND e.attempts=1 AND k.installation_id='bakaris-synthetic'
      AND k.stage='queued' AND k.order_id::text=sale->>'orderId') THEN
    RAISE EXCEPTION 'published sale did not match queued kitchen ticket'; END IF;
  SELECT session_version INTO STRICT v FROM staff WHERE id='owner-bakaris-synthetic';
  SELECT t INTO STRICT ticket FROM api_kitchen_tickets('bakaris-synthetic','pos.bakaris-synthetic.test',
    'owner-bakaris-synthetic',v,NULL,clock_timestamp()) t;
  IF ticket->>'orderId' IS DISTINCT FROM sale->>'orderId' OR ticket->>'stage' IS DISTINCT FROM 'queued' THEN
    RAISE EXCEPTION 'kitchen did not return sale'; END IF;
END $$;
