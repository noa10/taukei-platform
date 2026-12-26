-- Verify 0018 preserves a retirement recorded before the immutable receipt.
\set ON_ERROR_STOP on
DO $$
DECLARE
  r table_lab.retired_proposals%ROWTYPE;
  d drawer_events%ROWTYPE;
  bridge_id constant uuid:='00000000-0000-4000-8000-000000000018';
BEGIN
  SELECT * INTO STRICT r FROM table_lab.retired_proposals WHERE id=bridge_id;
  SELECT * INTO STRICT d FROM drawer_events WHERE event_id=r.count_id;
  IF r.receipt IS DISTINCT FROM d.snapshot||jsonb_build_object(
      'retiredProposalId',r.id,'retiredProposal',r.original-'evidence')
    OR r.receipt ? 'evidence'
    OR r.original->'evidence' IS DISTINCT FROM '{"private":"preserved"}'::jsonb
    THEN RAISE EXCEPTION '0018 did not preserve the legacy retirement'; END IF;
  BEGIN
    UPDATE table_lab.retired_proposals SET receipt='{}' WHERE id=bridge_id;
    RAISE EXCEPTION 'Migrated retirement remained mutable';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
  BEGIN
    DELETE FROM table_lab.retired_proposals WHERE id=bridge_id;
    RAISE EXCEPTION 'Migrated retirement was deleted';
  EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
  END;
END $$;
