BEGIN;
DO $$
DECLARE d drawer_events%ROWTYPE; r table_lab.resolutions%ROWTYPE; host text;
BEGIN
  SELECT * INTO STRICT d FROM drawer_events WHERE kind='count' AND shift_id='shift-synthetic-001';
  SELECT allowed_host INTO STRICT host FROM installations WHERE installation_id=d.installation_id;
  IF api_drawer(d.installation_id,host,d.actor,2,NULL,clock_timestamp(),d.shift_id,'read',NULL,NULL,NULL,NULL)
     IS NULL THEN RAISE EXCEPTION 'Recorded count evidence unreadable'; END IF;
  -- Transfer value between rows without changing either payment source's total.
  -- The recorded count must not look intact merely because both totals match.
  UPDATE table_lab.allocations SET amount=amount+1
    WHERE site=d.installation_id AND ticket=(
      SELECT min(ticket) FROM table_lab.allocations WHERE site=d.installation_id);
  UPDATE table_lab.allocations SET amount=amount-1
    WHERE site=d.installation_id AND ticket=(
      SELECT max(ticket) FROM table_lab.allocations WHERE site=d.installation_id);
  IF NOT FOUND OR api_drawer(d.installation_id,host,d.actor,2,NULL,clock_timestamp(),d.shift_id,
    'read',NULL,NULL,NULL,NULL) IS NOT NULL THEN RAISE EXCEPTION 'Changed allocation evidence exposed'; END IF;
  UPDATE table_lab.allocations SET amount=amount-1
    WHERE site=d.installation_id AND ticket=(
      SELECT min(ticket) FROM table_lab.allocations WHERE site=d.installation_id);
  UPDATE table_lab.allocations SET amount=amount+1
    WHERE site=d.installation_id AND ticket=(
      SELECT max(ticket) FROM table_lab.allocations WHERE site=d.installation_id);
  UPDATE table_lab.ledger SET amount_sen=amount_sen+1
    WHERE shift_id=d.shift_id AND channel='counter' AND payment_id=(
      SELECT payment_id FROM table_lab.ledger WHERE shift_id=d.shift_id AND channel='counter'
        AND site=d.installation_id ORDER BY payment_id LIMIT 1);
  UPDATE table_lab.ledger SET amount_sen=amount_sen-1
    WHERE shift_id=d.shift_id AND channel='web' AND payment_id=(
      SELECT payment_id FROM table_lab.ledger WHERE shift_id=d.shift_id AND channel='web'
        AND site=d.installation_id ORDER BY payment_id LIMIT 1);
  IF api_drawer(d.installation_id,host,d.actor,2,NULL,clock_timestamp(),d.shift_id,
    'read',NULL,NULL,NULL,NULL) IS NOT NULL THEN RAISE EXCEPTION 'Changed ledger evidence exposed'; END IF;
  UPDATE table_lab.ledger SET amount_sen=amount_sen-1
    WHERE shift_id=d.shift_id AND channel='counter' AND payment_id=(
      SELECT payment_id FROM table_lab.ledger WHERE shift_id=d.shift_id AND channel='counter'
        AND site=d.installation_id ORDER BY payment_id LIMIT 1);
  UPDATE table_lab.ledger SET amount_sen=amount_sen+1
    WHERE shift_id=d.shift_id AND channel='web' AND payment_id=(
      SELECT payment_id FROM table_lab.ledger WHERE shift_id=d.shift_id AND channel='web'
        AND site=d.installation_id ORDER BY payment_id LIMIT 1);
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
