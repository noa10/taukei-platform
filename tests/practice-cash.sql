-- Install only on the disposable Central cluster in tests/enroll.sh.
BEGIN;
CREATE TABLE practice_receipts (
  site_id text, request_id uuid, result jsonb NOT NULL,
  PRIMARY KEY(site_id,request_id),
  FOREIGN KEY(site_id,request_id) REFERENCES station_quotes
);
REVOKE ALL ON practice_receipts FROM PUBLIC,taukei_app;
CREATE TABLE practice_abandonments (
  site_id text, request_id uuid, abandoned_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(site_id,request_id),
  FOREIGN KEY(site_id,request_id) REFERENCES station_quotes
);
REVOKE ALL ON practice_abandonments FROM PUBLIC,taukei_app;
CREATE TABLE practice_attempts (
  site_id text, request_id uuid, kind text CHECK(kind IN ('receipt','kitchen')),
  attempt uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  consumed_at timestamptz,
  UNIQUE(site_id,request_id,kind,attempt),
  PRIMARY KEY(site_id,request_id,kind),
  FOREIGN KEY(site_id,request_id) REFERENCES station_print_pairs
);
REVOKE ALL ON practice_attempts FROM PUBLIC,taukei_app;
-- Administrator assigns a distinct, inspection-only enrollment.
CREATE TABLE practice_witnesses (
  site_id text, fingerprint text, PRIMARY KEY(site_id,fingerprint),
  FOREIGN KEY(site_id,fingerprint) REFERENCES station_devices
);
REVOKE ALL ON practice_witnesses FROM PUBLIC,taukei_app;
CREATE TABLE practice_inspections (
  attempt uuid NOT NULL UNIQUE,
  site_id text, request_id uuid, kind text CHECK(kind IN ('receipt','kitchen')),
  target uuid NOT NULL, reviewer text NOT NULL REFERENCES staff, fingerprint text NOT NULL,
  observed text NOT NULL CHECK(observed IN ('complete','missing','partial','duplicate','uncertain')),
  checked_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(site_id,request_id,kind),
  FOREIGN KEY(site_id,request_id) REFERENCES station_print_pairs,
  FOREIGN KEY(site_id,request_id,kind,attempt) REFERENCES practice_attempts(site_id,request_id,kind,attempt),
  FOREIGN KEY(site_id,fingerprint) REFERENCES station_devices
);
REVOKE ALL ON practice_inspections FROM PUBLIC,taukei_app;

CREATE FUNCTION practice_cash(site text, hostname text, actor text, ver integer, pin text, op text, args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
  rid uuid:=(args->>'requestId')::uuid;
  tender integer:=(args->>'tenderedSen')::integer;
  q station_quotes%ROWTYPE;
  ticket jsonb; basket jsonb; sale jsonb; expected jsonb; fp text;
BEGIN
  IF site IS DISTINCT FROM 'central' OR hostname IS DISTINCT FROM 'pos.example.org'
     OR op IS NULL OR op NOT IN ('open','practice','receipt','reconcile','dispatch','inspection','consume')
     OR (op<>'inspection' AND actor IS DISTINCT FROM 'clerk') THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN';
  END IF;
  PERFORM station_command(site,hostname,actor,ver,pin,'catalog','{}');
  PERFORM pg_advisory_xact_lock(hashtextextended(site||rid::text,0));
  IF op <> 'inspection' AND EXISTS (
    SELECT FROM practice_witnesses WHERE site_id=site AND fingerprint=pin
  ) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  IF op='open' THEN
    IF taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp())->>'role'
         IS DISTINCT FROM 'cashier' OR jsonb_typeof(args) IS DISTINCT FROM 'object'
       OR jsonb_typeof(args->'shiftId') IS DISTINCT FROM 'string'
       OR args->>'shiftId' !~ '^[a-zA-Z0-9_-]{1,100}$'
       OR jsonb_typeof(args->'openingSen') IS DISTINCT FROM 'number'
       OR args->>'openingSen' !~ '^[0-9]{1,8}$' THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    -- Serialize different IDs too. An exact retry never edits or reopens a shift.
    PERFORM pg_advisory_xact_lock(hashtextextended(site||':open:'||actor,0));
    IF EXISTS (SELECT FROM shifts WHERE staff_id=actor AND outlet_id='outlet-central'
               AND closed_at IS NULL AND id<>args->>'shiftId') THEN
      RAISE EXCEPTION 'REQUEST_INCOMPLETE';
    END IF;
    INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id)
      VALUES(args->>'shiftId',actor,clock_timestamp(),(args->>'openingSen')::integer,'outlet-central')
      ON CONFLICT (id) DO NOTHING;
    PERFORM FROM shifts WHERE id=args->>'shiftId' AND staff_id=actor AND outlet_id='outlet-central'
      AND opening_float_sen=(args->>'openingSen')::integer AND closed_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    RETURN jsonb_build_object('installationId',site,'outletId','outlet-central',
                              'shiftId',args->>'shiftId','openingSen',(args->>'openingSen')::integer,
                              'practice',true,'status','open');
  END IF;
  IF op='consume' THEN
    -- Single-use external fence. A lost response permanently holds this attempt.
    PERFORM FROM station_quotes sq JOIN station_devices d USING(site_id,fingerprint)
      JOIN shifts sh ON sh.id=sq.shift_key AND sh.staff_id=sq.actor_id AND sh.outlet_id=d.outlet_id
      WHERE sq.site_id=site AND sq.request_id=rid AND sq.actor_id=actor
        AND sq.shift_key=args->>'shiftId' AND sh.closed_at IS NULL AND d.fingerprint=pin
        AND d.print_enabled AND d.enrolled_by=d.authorized_owner AND NOT d.revoked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    UPDATE practice_attempts a SET consumed_at=clock_timestamp()
      FROM station_print_pairs j,practice_receipts r
      WHERE j.site_id=site AND j.request_id=rid AND j.claimed_at IS NOT NULL
        AND r.site_id=site AND r.request_id=rid AND r.result->>'orderNumber'=args->>'orderNumber'
        AND a.site_id=site AND a.request_id=rid AND a.kind=args->>'kind'
        AND a.attempt::text=args->>'attempt' AND a.consumed_at IS NULL
        AND args->>'target'=CASE a.kind WHEN 'receipt' THEN j.receipt_id::text ELSE j.order_id::text END;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    RETURN jsonb_build_object('attempt',args->>'attempt','target',args->>'target','kind',args->>'kind');
  END IF;
  IF op='inspection' THEN
    -- An observation never unlocks the printer or changes a financial record.
    IF taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp())->>'role'
        IS DISTINCT FROM 'owner' THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    PERFORM FROM station_quotes sq
      JOIN station_devices d USING(site_id,fingerprint)
      JOIN shifts sh ON sh.id=sq.shift_key AND sh.staff_id=sq.actor_id AND sh.outlet_id=d.outlet_id
      WHERE sq.site_id=site AND sq.request_id=rid AND sq.actor_id<>actor
        AND sq.shift_key=args->>'shiftId' AND sh.closed_at IS NULL
        AND d.fingerprint<>pin AND d.authorized_owner=actor AND d.enrolled_by=actor
        AND d.print_enabled AND NOT d.revoked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    PERFORM FROM practice_witnesses w JOIN station_devices d USING(site_id,fingerprint)
      WHERE w.site_id=site AND w.fingerprint=pin AND d.enrolled_by=actor AND d.authorized_owner=actor
        AND NOT d.print_enabled AND NOT d.price_editor AND NOT d.revoked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    PERFORM FROM station_print_pairs j WHERE j.site_id=site AND j.request_id=rid
      AND j.claimed_at IS NOT NULL
      AND EXISTS (SELECT FROM practice_receipts r WHERE r.site_id=site AND r.request_id=rid
        AND r.result->>'orderNumber'=args->>'orderNumber')
      AND EXISTS (SELECT FROM practice_attempts a WHERE a.site_id=site AND a.request_id=rid
        AND a.consumed_at IS NOT NULL AND a.kind=args->>'kind' AND a.attempt::text=args->>'attempt')
      AND args->>'target'=CASE args->>'kind'
        WHEN 'receipt' THEN j.receipt_id::text WHEN 'kitchen' THEN j.order_id::text END
      FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    INSERT INTO practice_inspections(attempt,site_id,request_id,kind,target,reviewer,fingerprint,observed)
      VALUES((args->>'attempt')::uuid,site,rid,args->>'kind',(args->>'target')::uuid,actor,pin,args->>'observed')
      ON CONFLICT DO NOTHING;
    SELECT jsonb_build_object('attempt',i.attempt,'kind',i.kind,'target',i.target,'observed',i.observed,
      'checkedAt',i.checked_at,'reviewer',i.reviewer) INTO expected
      FROM practice_inspections i WHERE i.site_id=site AND i.request_id=rid
        AND i.attempt::text=args->>'attempt' AND i.kind=args->>'kind' AND i.target::text=args->>'target' AND i.reviewer=actor
        AND i.fingerprint=pin AND i.observed=args->>'observed';
    IF NOT FOUND THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
    RETURN expected;
  END IF;
  SELECT * INTO q FROM station_quotes WHERE site_id=site AND request_id=rid
    AND actor_id=actor AND fingerprint=pin AND shift_key=args->>'shiftId' FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  SELECT result INTO sale FROM practice_receipts WHERE site_id=site AND request_id=rid;
  IF op='dispatch' THEN
    IF NOT EXISTS (SELECT FROM station_devices WHERE site_id=site AND fingerprint=pin
        AND print_enabled AND enrolled_by=authorized_owner AND NOT revoked FOR SHARE) THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    PERFORM FROM shifts WHERE id=q.shift_key AND staff_id=actor
      AND outlet_id=sale->>'outletId' AND closed_at IS NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    -- The pair owns the original queued event even after the kitchen advances
    -- the live ticket. Claim the immutable initial print snapshot, not the
    -- ticket's current preparing or ready state.
    PERFORM FROM kitchen_tickets k
      JOIN station_print_pairs j ON j.order_id=k.order_id
      JOIN outbox_events e ON e.id=j.event_id
      WHERE j.site_id=site AND j.request_id=rid AND j.claimed_at IS NULL
        AND j.receipt_id::text=args->>'receiptId'
        AND j.receipt_id::text=sale->>'receiptId' AND k.order_id::text=sale->>'orderId'
        AND k.installation_id=site AND k.outlet_id=sale->>'outletId'
        AND e.status='published' AND e.revision=1 AND e.topic='order.updated'
        AND e.order_id=k.order_id AND e.sale_id::text=sale->>'saleId'
      FOR SHARE OF k,e FOR UPDATE OF j;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    PERFORM FROM api_kitchen_tickets(site,hostname,actor,ver,NULL,clock_timestamp()) t
      WHERE t->>'orderId'=sale->>'orderId';
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    SELECT jsonb_build_object(
      'schemaVersion',1,'type','order.updated','eventId',e.id,'orderId',k.order_id,
      'revision',e.revision,'orderNumber',o.order_number::text,'stage','queued',
      'createdAt',e.payload->>'createdAt',
      'items',(SELECT jsonb_agg(jsonb_build_object(
          'name',item.product_name,'quantity',item.quantity,
          'modifiers',ARRAY(SELECT m->>'name' FROM jsonb_array_elements(item.modifiers) m)
        ) ORDER BY item.line_number) FROM order_items item WHERE item.order_id=k.order_id)
    ) INTO ticket
      FROM station_print_pairs j JOIN outbox_events e ON e.id=j.event_id
        JOIN kitchen_tickets k ON k.order_id=j.order_id
        JOIN orders o ON o.id=k.order_id
      WHERE j.site_id=site AND j.request_id=rid AND j.claimed_at IS NULL
        AND j.receipt_id::text=args->>'receiptId'
        AND k.installation_id=site AND k.outlet_id=sale->>'outletId'
        AND e.status='published' AND e.revision=1 AND e.topic='order.updated'
        AND e.order_id=k.order_id AND e.sale_id::text=sale->>'saleId'
        AND o.sale_id=e.sale_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    UPDATE station_print_pairs SET claimed_at=clock_timestamp()
      WHERE site_id=site AND request_id=rid AND claimed_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    INSERT INTO practice_attempts(site_id,request_id,kind)
      VALUES(site,rid,'receipt'),(site,rid,'kitchen');
    RETURN jsonb_build_object('installationId',site,'sale',sale,'ticket',ticket,
      'attempts',(SELECT jsonb_object_agg(kind,attempt) FROM practice_attempts
        WHERE site_id=site AND request_id=rid));
  ELSIF FOUND THEN
    IF op='practice' AND tender IS DISTINCT FROM (sale->>'tenderedSen')::integer THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
    END IF;
    RETURN sale;
  END IF;
  -- The same request lock serializes this decision against delayed sale writes.
  -- A committed receipt wins. Otherwise persist an irreversible fence for this ticket.
  IF op='reconcile' THEN
    INSERT INTO practice_abandonments(site_id,request_id) VALUES(site,rid)
      ON CONFLICT DO NOTHING;
  END IF;
  IF op IN ('receipt','reconcile') AND EXISTS(SELECT FROM practice_abandonments a
    WHERE a.site_id=site AND a.request_id=rid) THEN
    RETURN jsonb_build_object('installationId',site,'outletId',q.snapshot->>'outletId',
      'requestId',rid,'shiftId',q.shift_key,'practice',true,'status','abandoned');
  END IF;
  IF op='receipt' OR EXISTS(SELECT FROM practice_abandonments a
    WHERE a.site_id=site AND a.request_id=rid) THEN
    RAISE EXCEPTION 'REQUEST_INCOMPLETE';
  END IF;
  PERFORM station_command(site,hostname,actor,ver,pin,'recover',args);
  IF EXISTS(SELECT FROM jsonb_array_elements(q.cart->'items') item
    WHERE NOT EXISTS(SELECT FROM outlet_products WHERE outlet_id=q.snapshot->>'outletId'
      AND product_id=item->>'productId' FOR SHARE)) THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('productId',i->'productId','quantity',i->'quantity',
      'modifierIds',i->'modifiers') ORDER BY n)
    INTO basket FROM jsonb_array_elements(q.cart->'items') WITH ORDINALITY a(i,n);
  SELECT jsonb_agg(jsonb_build_object('productId',i->'id','name',i->'name',
      'quantity',i->'quantity','modifiers',i->'modifiers','lineNumber',n,
      'lineTotalSen',i->'lineSen','unitPriceSen',(i->>'lineSen')::int/(i->>'quantity')::int) ORDER BY n)
    INTO expected FROM jsonb_array_elements(q.snapshot->'items') WITH ORDINALITY a(i,n);
  fp:=encode(sha256(convert_to(jsonb_build_array(rid,basket,tender)::text,'UTF8')),'hex');
  sale:=api_create_sale_scoped(site,hostname,actor,ver,NULL,
    rid::text,q.shift_key,rid::text,fp,basket,'cash',tender,clock_timestamp());
  IF sale->'totalSen' IS DISTINCT FROM q.snapshot->'totalSen' OR
     sale->'lines' IS DISTINCT FROM expected THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  sale:=sale||jsonb_build_object('installationId',site,'outletId',q.snapshot->'outletId',
    'requestId',rid,'shiftId',q.shift_key,'practice',true);
  INSERT INTO practice_receipts VALUES(site,rid,sale);
  INSERT INTO station_print_pairs(site_id,request_id,receipt_id,order_id,event_id)
    SELECT site,rid,r.id,o.id,e.id FROM orders o
    JOIN receipts r ON r.order_id=o.id AND r.id::text=sale->>'receiptId'
    JOIN outbox_events e ON e.order_id=o.id AND e.sale_id=o.sale_id AND e.revision=1
    WHERE o.id::text=sale->>'orderId' AND o.checkout_id=rid::text
      AND o.sale_id::text=sale->>'saleId' AND o.shift_id=q.shift_key AND o.staff_id=actor;
  IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  RETURN sale;
END $$;
REVOKE ALL ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) TO taukei_app;
COMMIT;
