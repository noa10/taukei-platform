-- Disposable shortage fixture. All fault injection is rolled back.
BEGIN;
DO $$
DECLARE
  d drawer_events%ROWTYPE;
  p table_lab.proposals%ROWTYPE;
  host text;
  result jsonb;
BEGIN
  SELECT * INTO STRICT d FROM drawer_events WHERE kind='count' AND snapshot->>'state'='hold';
  SELECT * INTO STRICT p FROM table_lab.proposals WHERE count_id=d.event_id;
  SELECT allowed_host INTO STRICT host FROM installations WHERE installation_id=d.installation_id;
  DELETE FROM table_lab.resolutions WHERE count_id=d.event_id AND manager='staff-witness-a';
  IF NOT FOUND OR current_register_quote() THEN RAISE EXCEPTION 'Missing witnessed hold'; END IF;
  UPDATE table_lab.ledger SET amount_sen=amount_sen+1 WHERE shift_id=d.shift_id AND channel='web';
  result:=api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
    'witness',p.id,-1,p.reason,d.snapshot->>'observed');
  IF result IS NOT NULL THEN RAISE EXCEPTION 'Accepted changed ledger'; END IF;
  UPDATE table_lab.ledger SET amount_sen=amount_sen-1 WHERE shift_id=d.shift_id AND channel='web';
  UPDATE staff SET active=false WHERE id=p.proposer;
  BEGIN
    PERFORM api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
      'witness',p.id,-1,p.reason,d.snapshot->>'observed');
    RAISE EXCEPTION 'Accepted revoked proposer';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM<>'SESSION_REVOKED' THEN RAISE; END IF;
  END;
  IF current_register_quote() THEN RAISE EXCEPTION 'Hold lost'; END IF;
END $$;
ROLLBACK;
