-- Disposable enrollment fixture only. No deployed function or execution grant.
BEGIN;
CREATE FUNCTION pg_temp.try_sale(rid uuid, tender integer) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
  q station_quotes%ROWTYPE;
  basket jsonb;
  sale jsonb;
  expected jsonb;
  fp text;
BEGIN
  SELECT * INTO STRICT q FROM station_quotes WHERE request_id=rid AND site_id='central' FOR SHARE;
  IF (q.snapshot->>'expiresAt')::timestamptz<=clock_timestamp() THEN RAISE EXCEPTION 'EXPIRED'; END IF;
  PERFORM station_command('central','pos.example.org','clerk',1,q.fingerprint,'quote',q.cart);
  SELECT jsonb_agg(jsonb_build_object('productId',i->'productId','quantity',i->'quantity',
      'modifierIds',i->'modifiers') ORDER BY n)
    INTO basket FROM jsonb_array_elements(q.cart->'items') WITH ORDINALITY a(i,n);
  SELECT jsonb_agg(jsonb_build_object('productId',i->'id','name',i->'name',
      'quantity',i->'quantity','modifiers',i->'modifiers','lineNumber',n,
      'lineTotalSen',i->'lineSen','unitPriceSen',(i->>'lineSen')::int/(i->>'quantity')::int) ORDER BY n)
    INTO expected FROM jsonb_array_elements(q.snapshot->'items') WITH ORDINALITY a(i,n);
  fp:=encode(sha256(convert_to(jsonb_build_array(rid,basket,tender)::text,'UTF8')),'hex');
  sale:=api_create_sale_scoped('central','pos.example.org','clerk',1,NULL,
    rid::text,q.shift_key,rid::text,fp,basket,'cash',tender,clock_timestamp());
  IF sale->'totalSen' IS DISTINCT FROM q.snapshot->'totalSen' OR
     sale->'lines' IS DISTINCT FROM expected THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  RETURN sale;
END $$;

DO $$
DECLARE
  rid uuid:='00000000-0000-4000-8000-000000000001';
  sale jsonb;
BEGIN
  -- Menu has been repriced since the RM13 quote.
  BEGIN
    PERFORM pg_temp.try_sale(rid,2000);
    RAISE EXCEPTION 'Accepted stale price';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'QUOTE_CHANGED' THEN RAISE; END IF;
  END;
  IF EXISTS(SELECT FROM orders) OR EXISTS(SELECT FROM receipts) OR EXISTS(SELECT FROM payments)
     OR EXISTS(SELECT FROM outbox_events) THEN RAISE EXCEPTION 'Partial settlement'; END IF;
  UPDATE menu_items SET price_sen=500;
  sale:=pg_temp.try_sale(rid,2000);
  IF sale->>'changeSen' IS DISTINCT FROM '700' OR sale IS DISTINCT FROM pg_temp.try_sale(rid,2000)
     OR (SELECT count(*) FROM payments)<>1 OR (SELECT count(*) FROM receipts)<>1
     OR (SELECT count(*) FROM orders)<>1 OR (SELECT count(*) FROM outbox_events)<>1
     OR (SELECT count(*) FROM kitchen_tickets)<>1 THEN RAISE EXCEPTION 'Unexpected sale or replay'; END IF;
  BEGIN
    PERFORM pg_temp.try_sale(rid,3000);
    RAISE EXCEPTION 'Accepted changed tender';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'IDEMPOTENCY_CONFLICT' THEN RAISE; END IF;
  END;
END $$;
ROLLBACK;
