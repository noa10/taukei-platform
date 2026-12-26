-- Synthetic outbox claim ownership drill. Caller passes -v phase=abandon|check -v site=a|b.
-- abandon runs on the source before fencing; check runs on the restored target before the worker.
\set ON_ERROR_STOP on
BEGIN;
\if :{?phase}
\else
  \echo 'ALERT phase is required'
  SELECT 1/0;
\endif
SELECT (:'phase' = 'abandon')::int AS phase_abandon,
       (:'phase' = 'check')::int AS phase_check,
       (:'phase' IN ('abandon','check'))::int AS phase_known \gset
\if :phase_known
\else
  \echo 'ALERT phase must be abandon or check'
  SELECT 1/0;
\endif
SELECT (:'site' IN ('a','b'))::int AS site_known \gset
\if :site_known
\else
  \echo 'ALERT site must be a or b'
  SELECT 1/0;
\endif
SELECT set_config('taukei.drill_site', :'site', true);
\if :phase_abandon
DO $$
DECLARE
  claimed integer;
  held integer;
BEGIN
  IF NOT EXISTS (SELECT FROM outbox_events WHERE status='pending') THEN
    RAISE EXCEPTION 'ALERT no pending event to abandon';
  END IF;
  PERFORM worker_claim_events(current_setting('taukei.drill_site'),'abandoned-worker',1);
  GET DIAGNOSTICS claimed = ROW_COUNT;
  SELECT count(*) INTO held FROM outbox_events WHERE status='publishing' AND claimed_by='abandoned-worker' AND attempts=1;
  IF claimed < 1 OR held <> claimed THEN
    RAISE EXCEPTION 'ALERT abandon claimed % held %', claimed, held;
  END IF;
  RAISE NOTICE 'abandoned % pending event(s)', claimed;
END $$;
\endif
\if :phase_check
DO $$
DECLARE
  abandoned uuid;
  check_target uuid;
BEGIN
  SELECT id INTO abandoned FROM outbox_events
    WHERE status='publishing' AND claimed_by='abandoned-worker' AND attempts=1 LIMIT 1;
  IF abandoned IS NULL THEN
    RAISE EXCEPTION 'ALERT restored target lost the abandoned claim';
  END IF;
  BEGIN
    IF EXISTS (SELECT FROM worker_claim_events(current_setting('taukei.drill_site'),'fresh-worker',20) WHERE id=abandoned) THEN
      RAISE EXCEPTION 'ALERT fresh claim stole a live publishing row';
    END IF;
    RAISE EXCEPTION 'rollback competing claim' USING ERRCODE='P0001';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'rollback competing claim' THEN RAISE; END IF;
  END;
  IF (SELECT claimed_by FROM outbox_events WHERE id=abandoned) <> 'abandoned-worker' THEN
    RAISE EXCEPTION 'ALERT fresh claim changed the live owner';
  END IF;
  UPDATE outbox_events SET claimed_at = now() - interval '6 minutes' WHERE id=abandoned;
  SELECT id INTO check_target FROM worker_claim_events(current_setting('taukei.drill_site'),'replacement-worker',1);
  IF check_target IS DISTINCT FROM abandoned THEN
    RAISE EXCEPTION 'ALERT replacement did not reclaim the abandoned row';
  END IF;
  IF (SELECT claimed_by FROM outbox_events WHERE id=abandoned) IS DISTINCT FROM 'replacement-worker'
      OR (SELECT attempts FROM outbox_events WHERE id=abandoned) IS DISTINCT FROM 2 THEN
    RAISE EXCEPTION 'ALERT replacement claim not recorded';
  END IF;
  IF worker_complete_event(abandoned,'abandoned-worker')
      OR worker_fail_event(abandoned,'abandoned-worker','ALERT stale fail accepted') THEN
    RAISE EXCEPTION 'ALERT abandoned claimant changed a row another worker owns';
  END IF;
  -- Put the row back in the worker's path so the real worker proves recovery.
  -- Do not complete it here: publication also projects the kitchen ticket, and
  -- a stream opened after that projection would rightly treat it as baseline.
  UPDATE outbox_events SET claimed_at=now() - interval '6 minutes'
    WHERE id=abandoned;
  IF (SELECT status FROM outbox_events WHERE id=abandoned) <> 'publishing' THEN
    RAISE EXCEPTION 'ALERT could not stage the abandoned row for the worker';
  END IF;
  IF EXISTS (SELECT FROM kitchen_tickets WHERE event_id=abandoned) THEN
    RAISE EXCEPTION 'ALERT ownership check projected the abandoned ticket';
  END IF;
  RAISE NOTICE 'stale claimant refused; replacement claim staged for recovery';
END $$;
\endif
COMMIT;
