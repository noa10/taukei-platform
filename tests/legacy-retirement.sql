-- Model one pre-0018 persisted archive on the disposable history clone.
-- This checks data migration, not the authorization path exercised by witness-hold.sql.
\set ON_ERROR_STOP on
DO $$
DECLARE
  d drawer_events%ROWTYPE;
  bridge_id constant uuid:='00000000-0000-4000-8000-000000000018';
BEGIN
  SELECT * INTO STRICT d FROM drawer_events
    WHERE kind='count' AND snapshot->>'state'='hold';
  INSERT INTO table_lab.retired_proposals
    (id,count_id,original,retired_by,actor_version,reason,retired_at)
  VALUES(bridge_id,d.event_id,
    jsonb_build_object('id',bridge_id,'proposer','staff-manager-a','version',2,
      'reason','Legacy proposal','evidence',jsonb_build_object('private','preserved')),
    'staff-manager-a',2,'Legacy replacement reason',clock_timestamp());
END $$;
