BEGIN;
DO $$
DECLARE d drawer_events%ROWTYPE; r table_lab.resolutions%ROWTYPE; host text;
BEGIN
  SELECT * INTO STRICT d FROM drawer_events WHERE kind='count' AND shift_id='shift-synthetic-001';
  SELECT allowed_host INTO STRICT host FROM installations WHERE installation_id=d.installation_id;
  SELECT * INTO r FROM table_lab.resolutions WHERE count_id=d.event_id;
  IF FOUND THEN
    BEGIN
      INSERT INTO drawer_events(event_id,installation_id,shift_id,actor,kind,amount_sen,note,snapshot)
        VALUES(r.id,d.installation_id,d.shift_id,d.actor,'movement',1,'Collision probe','{}');
      RAISE EXCEPTION 'Accepted reused resolution ID';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM<>'IDEMPOTENCY_CONFLICT' THEN RAISE; END IF;
    END;
  END IF;
  BEGIN
    UPDATE shifts SET closed_at=NULL WHERE id=d.shift_id;
    RAISE EXCEPTION 'Counted shift reopened';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM<>'DRAWER_HOLD' THEN RAISE; END IF;
  END;
  UPDATE drawer_events SET snapshot=jsonb_set(snapshot,'{observed}','"999:999"') WHERE event_id=d.event_id;
  IF api_drawer(d.installation_id,host,d.actor,2,NULL,clock_timestamp(),d.shift_id,'read',NULL,NULL,NULL,NULL)
     IS NOT NULL THEN RAISE EXCEPTION 'Stale snapshot exposed'; END IF;
END $$;
ROLLBACK;
