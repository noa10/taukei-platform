-- Install only on the disposable Central cluster in tests/enroll.sh.
BEGIN;
CREATE TABLE practice_receipts (
  site_id text, request_id uuid, result jsonb NOT NULL,
  PRIMARY KEY(site_id,request_id),
  FOREIGN KEY(site_id,request_id) REFERENCES station_quotes
);
REVOKE ALL ON practice_receipts FROM PUBLIC,taukei_app;
CREATE FUNCTION practice_cash(site text, hostname text, actor text, ver integer, pin text, op text, args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
  rid uuid:=(args->>'requestId')::uuid;
  tender integer:=(args->>'tenderedSen')::integer;
  q station_quotes%ROWTYPE;
  basket jsonb; sale jsonb; expected jsonb; fp text;
BEGIN
  IF site IS DISTINCT FROM 'central' OR hostname IS DISTINCT FROM 'pos.example.org'
     OR actor IS DISTINCT FROM 'clerk' OR op IS NULL OR op NOT IN ('practice','receipt') THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN';
  END IF;
  PERFORM station_command(site,hostname,actor,ver,pin,'catalog','{}');
  PERFORM pg_advisory_xact_lock(hashtextextended(site||rid::text,0));
  SELECT * INTO q FROM station_quotes WHERE site_id=site AND request_id=rid
    AND actor_id=actor AND fingerprint=pin AND shift_key=args->>'shiftId' FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  SELECT result INTO sale FROM practice_receipts WHERE site_id=site AND request_id=rid;
  IF FOUND THEN
    IF op='practice' AND tender IS DISTINCT FROM (sale->>'tenderedSen')::integer THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
    END IF;
    RETURN sale;
  END IF;
  IF op='receipt' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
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
  RETURN sale;
END $$;
REVOKE ALL ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) TO taukei_app;
COMMIT;
