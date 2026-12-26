-- Disposable fixture after rotation, before the drawer closes.
BEGIN;
DO $$
DECLARE
  inst text; host text; cid text:=gen_random_uuid()::text; k text:=gen_random_uuid()::text;
  fp text:=repeat('a',64); result jsonb; seq_before bigint;
BEGIN
  SELECT installation_id,allowed_host INTO STRICT inst,host FROM installations WHERE active;
  SELECT api_cash_intent(inst,host,'staff-cashier-a',6,NULL,clock_timestamp(),'prepare',cid,
    'shift-synthetic-001',k,fp,2000,NULL,NULL) INTO result;
  IF result->>'state' IS DISTINCT FROM 'prepared' THEN RAISE EXCEPTION 'Missing preparation'; END IF;
  INSERT INTO shifts(id,staff_id,opened_at,closed_at,opening_float_sen,outlet_id)
    VALUES('other-drawer','staff-cashier-a',now()-interval '1 day',now(),0,'outlet-synthetic');
  INSERT INTO drawer_events(event_id,installation_id,shift_id,actor,kind,amount_sen,note,snapshot)
    VALUES(gen_random_uuid(),inst,'other-drawer','staff-manager-a','count',1,'Test overage','{"state":"hold"}');
  SELECT last_value INTO seq_before FROM order_number_seq;
  BEGIN
    PERFORM api_cash_intent(inst,host,'staff-cashier-a',6,NULL,clock_timestamp(),'read',cid,
      'shift-synthetic-001',k,fp,2000,NULL,NULL);
    RAISE EXCEPTION 'Unexpected handover';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM<>'IDEMPOTENCY_CONFLICT' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM api_create_sale(cid,'shift-synthetic-001','staff-cashier-a',k,fp,
      '[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}]','cash',2000,clock_timestamp());
    RAISE EXCEPTION 'Unexpected sale';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM<>'IDEMPOTENCY_CONFLICT' THEN RAISE; END IF;
  END;
  IF seq_before<>(SELECT last_value FROM order_number_seq) THEN RAISE EXCEPTION 'Sequence advanced'; END IF;
END $$;
ROLLBACK;
