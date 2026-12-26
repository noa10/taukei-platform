-- Disposable fixture after rotation, before the drawer closes.
BEGIN;
DO $$
DECLARE
  inst text; host text; cid text:=gen_random_uuid()::text; k text:=gen_random_uuid()::text;
  fp text:=repeat('a',64); result jsonb;
BEGIN
  SELECT installation_id,allowed_host INTO STRICT inst,host FROM installations WHERE active;
  SELECT api_cash_intent(inst,host,'staff-cashier-a',6,NULL,clock_timestamp(),'prepare',cid,
    'shift-synthetic-001',k,fp,2000,NULL,NULL) INTO result;
  IF result->>'state' IS DISTINCT FROM 'prepared' THEN RAISE EXCEPTION 'Missing preparation'; END IF;
END $$;
COMMIT;
