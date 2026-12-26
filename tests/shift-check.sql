DO $$
BEGIN
  IF (SELECT count(*) FROM table_lab.ledger)<>2 OR
     (SELECT sum(amount_sen) FROM table_lab.ledger)<>10000 OR
     (SELECT count(*) FROM payments WHERE total_sen=1500 AND tendered_sen=2000 AND change_sen=500)<>1 OR
     (SELECT count(*) FROM table_lab.print_jobs WHERE original IS NULL)<>4 THEN
    RAISE EXCEPTION 'Invalid rehearsal';
  END IF;
  IF EXISTS (SELECT FROM drawer_events WHERE snapshot->>'state'='hold') THEN
    BEGIN
      UPDATE table_lab.service SET document=document;
      RAISE EXCEPTION 'Table writes allowed';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM<>'DRAWER_HOLD' THEN RAISE; END IF;
    END;
    IF current_register_quote() THEN RAISE EXCEPTION 'Handover allowed during shortage'; END IF;
    BEGIN
      UPDATE shifts SET closed_at=NULL WHERE id='shift-synthetic-001';
      RAISE EXCEPTION 'Reopened despite variance';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM<>'DRAWER_HOLD' THEN RAISE; END IF;
    END;
  ELSIF EXISTS (SELECT FROM drawer_events WHERE kind='movement') THEN
    RAISE EXCEPTION 'Expected a clean shift';
  END IF;
END $$;
