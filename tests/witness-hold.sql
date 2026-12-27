-- Disposable shortage fixture. All fault injection is rolled back.
BEGIN;
DO $$
DECLARE
  d drawer_events%ROWTYPE;
  p table_lab.proposals%ROWTYPE;
  host text;
  fresh uuid:=gen_random_uuid();
  why text:='Replace revoked manager proposal';
  result jsonb;
  retired_result jsonb;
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
  DELETE FROM table_lab.proposals WHERE id=p.id;
  IF api_drawer(d.installation_id,host,p.proposer,p.version,NULL,clock_timestamp(),d.shift_id,
    'propose',fresh,-1,p.reason,d.snapshot->>'observed') IS NOT NULL
    OR EXISTS(SELECT FROM table_lab.proposals WHERE count_id=d.event_id)
    THEN RAISE EXCEPTION 'Changed ledger accepted before proposal'; END IF;

  UPDATE table_lab.ledger SET amount_sen=amount_sen-1 WHERE shift_id=d.shift_id AND channel='web';
  UPDATE table_lab.allocations SET amount=amount+1;
  IF NOT FOUND OR api_drawer(d.installation_id,host,p.proposer,p.version,NULL,clock_timestamp(),d.shift_id,
    'propose',fresh,-1,p.reason,d.snapshot->>'observed') IS NOT NULL
    THEN RAISE EXCEPTION 'Changed allocations accepted'; END IF;
  UPDATE table_lab.allocations SET amount=amount-1;
  INSERT INTO table_lab.proposals SELECT p.*;
  IF api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
    'retire',p.id,-1,why,d.snapshot->>'observed') IS NOT NULL
    THEN RAISE EXCEPTION 'Active proposal retired'; END IF;
  UPDATE staff SET active=false WHERE id=p.proposer;
  BEGIN
    PERFORM api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
      'witness',p.id,-1,p.reason,d.snapshot->>'observed');
    RAISE EXCEPTION 'Accepted revoked proposer';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM<>'SESSION_REVOKED' THEN RAISE; END IF;
  END;
  IF current_register_quote() THEN RAISE EXCEPTION 'Hold lost'; END IF;
  result:=api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
    'retire',p.id,-1,why,d.snapshot->>'observed');
  IF result->>'state' IS DISTINCT FROM 'hold' OR result ? 'proposal' OR current_register_quote()
    OR result->'retiredProposal'->>'proposer' IS DISTINCT FROM p.proposer
    OR result->'retiredProposal' ? 'evidence'
    OR NOT EXISTS(SELECT FROM table_lab.retired_proposals WHERE id=p.id AND original=to_jsonb(p))
    THEN RAISE EXCEPTION 'Retirement lost evidence or hold'; END IF;
  retired_result:=result;
  IF api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
    'retire',p.id,-1,why,d.snapshot->>'observed') IS DISTINCT FROM result
    THEN RAISE EXCEPTION 'Retirement retry changed'; END IF;
  INSERT INTO staff(id,display_name,role,active) VALUES('replacement','Replacement','manager',true);
  INSERT INTO outlet_memberships(staff_id,outlet_id,role,active)
    VALUES('replacement','outlet-synthetic','manager',true);
  IF api_drawer(d.installation_id,host,'replacement',1,NULL,clock_timestamp(),d.shift_id,
    'propose',p.id,-1,p.reason,d.snapshot->>'observed') IS NOT NULL
    THEN RAISE EXCEPTION 'Retired ID reused'; END IF;
  result:=api_drawer(d.installation_id,host,'replacement',1,NULL,clock_timestamp(),d.shift_id,
    'propose',fresh,-1,p.reason,d.snapshot->>'observed');
  IF result->>'state' IS DISTINCT FROM 'hold' OR current_register_quote()
    THEN RAISE EXCEPTION 'Replacement released hold'; END IF;
  result:=api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
    'witness',fresh,-1,p.reason,d.snapshot->>'observed');
  IF result->'resolution'->>'id' IS DISTINCT FROM fresh::text
    THEN RAISE EXCEPTION 'Replacement witness failed'; END IF;
  -- A lost retirement reply remains readable after the replacement is approved.
  IF api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
    'retire',p.id,-1,why,d.snapshot->>'observed') IS DISTINCT FROM retired_result
    THEN RAISE EXCEPTION 'Approved replacement changed the retirement receipt'; END IF;
  IF api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
      'read',p.id,-1,why,d.snapshot->>'observed') IS NOT NULL
    OR api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
      'retire',p.id,-2,why,d.snapshot->>'observed') IS NOT NULL
    OR api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
      'retire',p.id,-1,why||' changed',d.snapshot->>'observed') IS NOT NULL
    OR api_drawer(d.installation_id,host,'staff-witness-a',1,NULL,clock_timestamp(),d.shift_id,
      'retire',p.id,-1,why,'different observed') IS NOT NULL
    OR api_drawer(d.installation_id,host,'replacement',1,NULL,clock_timestamp(),d.shift_id,
      'retire',p.id,-1,why,d.snapshot->>'observed') IS NOT NULL
    THEN RAISE EXCEPTION 'Retirement receipt accepted a changed or unauthorized readback'; END IF;
  BEGIN
    UPDATE table_lab.retired_proposals SET reason='Rewritten audit evidence' WHERE id=p.id;
    RAISE EXCEPTION 'Retired proposal changed';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    DELETE FROM table_lab.retired_proposals WHERE id=p.id;
    RAISE EXCEPTION 'Retired proposal deleted';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    UPDATE table_lab.count_basis SET basis='{}' WHERE count_id=d.event_id;
    RAISE EXCEPTION 'Captured count basis changed';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    DELETE FROM table_lab.count_basis WHERE count_id=d.event_id;
    RAISE EXCEPTION 'Captured count basis deleted';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
END $$;
ROLLBACK;
