-- Optional synthetic table lab, after 0016 with writers stopped.
BEGIN;
LOCK TABLE drawer_events,table_lab.proposals,table_lab.resolutions IN ACCESS EXCLUSIVE MODE;
CREATE TABLE table_lab.count_basis(
  count_id uuid PRIMARY KEY REFERENCES drawer_events,
  basis jsonb NOT NULL
);
CREATE TABLE table_lab.retired_proposals(
  id uuid PRIMARY KEY,
  count_id uuid NOT NULL REFERENCES drawer_events,
  original jsonb NOT NULL,
  retired_by text NOT NULL REFERENCES staff,
  actor_version integer NOT NULL,
  reason text NOT NULL,
  retired_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON table_lab.count_basis,table_lab.retired_proposals FROM PUBLIC,taukei_app;

CREATE FUNCTION table_lab.basis(sid text, snap jsonb) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog,public SET timezone='UTC' AS $$
  SELECT jsonb_build_object('count',snap-'resolution'-'state',
    'ledger',(SELECT jsonb_agg(to_jsonb(l) ORDER BY l.channel,l.payment_id)
      FROM table_lab.ledger l WHERE l.shift_id=sid),
    'tablePayments',(SELECT jsonb_agg(to_jsonb(t) ORDER BY t.site,t.payment)
      FROM table_lab.payments t WHERE t.shift_id=sid),
    'tableAllocations',(SELECT jsonb_agg(to_jsonb(a) ORDER BY a.site,a.ticket)
      FROM table_lab.allocations a JOIN table_lab.payments t USING(site,payment) WHERE t.shift_id=sid),
    'counterPayments',(SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id)
      FROM payments p JOIN checkouts c ON c.id=p.checkout_id WHERE c.shift_id=sid),
    'counterAllocations',(SELECT jsonb_agg(to_jsonb(a) ORDER BY a.payment_id,a.order_id)
      FROM payment_allocations a JOIN payments p ON p.id=a.payment_id
      JOIN checkouts c ON c.id=p.checkout_id WHERE c.shift_id=sid),
    'movements',(SELECT jsonb_agg(to_jsonb(d) ORDER BY d.event_id)
      FROM drawer_events d WHERE d.shift_id=sid AND d.kind='movement'))
$$;
CREATE FUNCTION table_lab.capture_count() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,public AS $$
BEGIN
  IF NEW.kind<>'count' THEN RETURN NEW; END IF;
  INSERT INTO table_lab.count_basis VALUES(NEW.event_id,table_lab.basis(NEW.shift_id,NEW.snapshot));
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION table_lab.basis,table_lab.capture_count FROM PUBLIC,taukei_app;
CREATE TRIGGER capture_count AFTER INSERT ON drawer_events
  FOR EACH ROW EXECUTE FUNCTION table_lab.capture_count();

ALTER FUNCTION public.api_drawer RENAME TO drawer_v16;
ALTER FUNCTION public.drawer_v16 SET SCHEMA table_lab;
REVOKE ALL ON FUNCTION table_lab.drawer_v16 FROM PUBLIC,taukei_app;

CREATE FUNCTION public.api_drawer(inst text, hostname text, who text, ver integer, sess text,
  at_time timestamptz, sid text, operation text, eid uuid, amount integer, evidence text, observed text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
  snap jsonb;
  cid uuid;
  p table_lab.proposals%ROWTYPE;
  old table_lab.retired_proposals%ROWTYPE;
  role_name text;
BEGIN
  -- The private read authenticates the caller and locks this shift.
  snap:=table_lab.drawer_v16(inst,hostname,who,ver,sess,at_time,sid,'read',NULL,NULL,NULL,NULL);
  IF snap IS NULL OR operation='read' THEN RETURN snap; END IF;
  PERFORM pg_advisory_xact_lock(51001,1);
  SELECT * INTO old FROM table_lab.retired_proposals WHERE id=eid;
  IF old.id IS NOT NULL AND operation<>'retire' THEN RETURN NULL; END IF;
  IF operation IN ('propose','witness','retire') THEN
    cid:=(snap->>'eventId')::uuid;
    -- Never manufacture evidence for a count taken before this migration.
    IF NOT EXISTS (SELECT FROM table_lab.count_basis WHERE count_id=cid
      AND basis=table_lab.basis(sid,snap-'proposal')) THEN RETURN NULL; END IF;
  END IF;
  IF operation='retire' THEN
    role_name:=taukei_auth_context(inst,hostname,who,ver,sess,at_time)->>'role';
    IF role_name IS DISTINCT FROM 'owner' OR snap->>'state' IS DISTINCT FROM 'hold'
      OR who=snap->>'manager' OR observed IS DISTINCT FROM snap->>'observed'
      OR amount IS DISTINCT FROM (snap->>'varianceSen')::integer
      OR evidence IS NULL OR length(btrim(evidence)) NOT BETWEEN 8 AND 240 THEN RETURN NULL; END IF;
    IF old.id IS NOT NULL THEN
      IF (old.count_id,old.retired_by,old.actor_version,old.reason)
        IS DISTINCT FROM (cid,who,ver,evidence) THEN RETURN NULL; END IF;
    ELSE
      SELECT * INTO p FROM table_lab.proposals WHERE count_id=cid AND id=eid FOR UPDATE;
      IF NOT FOUND OR p.proposer=who THEN RETURN NULL; END IF;
      BEGIN
        PERFORM taukei_auth_context(inst,hostname,p.proposer,p.version,NULL,at_time);
        RETURN NULL;
      EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT IN ('SESSION_REVOKED','STAFF_FORBIDDEN') THEN RAISE; END IF;
      END;
      INSERT INTO table_lab.retired_proposals(id,count_id,original,retired_by,actor_version,reason)
        VALUES(eid,cid,to_jsonb(p),who,ver,evidence);
      DELETE FROM table_lab.proposals WHERE id=eid;
      snap:=snap-'proposal';
    END IF;
    RETURN snap||jsonb_build_object('retiredProposalId',eid);
  END IF;
  RETURN table_lab.drawer_v16(inst,hostname,who,ver,sess,at_time,sid,operation,eid,amount,evidence,observed);
END $$;
REVOKE ALL ON FUNCTION public.api_drawer FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.api_drawer TO taukei_app;
COMMIT;
