-- Opt-in synthetic lab. Stop writers and upgrade the API before resuming.
BEGIN;
LOCK TABLE drawer_events, table_lab.resolutions IN ACCESS EXCLUSIVE MODE;
CREATE TABLE table_lab.proposals(
  count_id uuid PRIMARY KEY REFERENCES drawer_events,
  id uuid UNIQUE NOT NULL,
  proposer text NOT NULL REFERENCES staff,
  version integer NOT NULL,
  reason text NOT NULL,
  evidence jsonb NOT NULL,
  proposed_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
REVOKE ALL ON table_lab.proposals FROM PUBLIC,taukei_app;

-- Keep the old count, movement and resolution checks private. A proposal
-- reserves the event ID until an independent witness completes that event.
ALTER FUNCTION public.api_drawer SET SCHEMA table_lab;
REVOKE ALL ON FUNCTION table_lab.api_drawer FROM PUBLIC,taukei_app;
CREATE FUNCTION public.api_drawer(inst text, hostname text, who text, ver integer, sess text,
  at_time timestamptz, sid text, operation text, eid uuid, amount integer, evidence text, observed text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
  ctx jsonb;
  snapshot jsonb;
  proposal table_lab.proposals%ROWTYPE;
  basis jsonb;
  cid uuid;
BEGIN
  IF operation IS NULL OR operation NOT IN ('read','count','movement','propose','witness') THEN RETURN NULL; END IF;
  ctx:=taukei_auth_context(inst,hostname,who,ver,sess,at_time);
  IF coalesce(ctx->>'role','') NOT IN ('owner','manager') THEN RETURN NULL; END IF;
  snapshot:=table_lab.api_drawer(inst,hostname,who,ver,sess,at_time,sid,'read',NULL,NULL,NULL,NULL);
  IF snapshot IS NULL THEN RETURN NULL; END IF;
  IF operation<>'read' THEN PERFORM pg_advisory_xact_lock(51001,1); END IF;
  IF operation IN ('count','movement') THEN
    IF EXISTS (SELECT FROM table_lab.proposals WHERE id=eid) THEN RETURN NULL; END IF;
    RETURN table_lab.api_drawer(inst,hostname,who,ver,sess,at_time,sid,operation,eid,amount,evidence,observed);
  END IF;
  cid:=(snapshot->>'eventId')::uuid;
  SELECT * INTO proposal FROM table_lab.proposals WHERE count_id=cid;
  IF operation='read' THEN
    IF proposal.id IS NULL THEN RETURN snapshot; END IF;
    RETURN snapshot||jsonb_build_object('proposal',to_jsonb(proposal)-'evidence');
  END IF;
  IF cid IS NULL OR snapshot->>'state' NOT IN ('hold','resolved')
    OR observed IS DISTINCT FROM snapshot->>'observed'
    OR amount IS DISTINCT FROM (snapshot->>'varianceSen')::integer
    OR eid IS NULL OR evidence IS NULL OR length(btrim(evidence)) NOT BETWEEN 8 AND 240
    OR EXISTS(SELECT FROM drawer_events WHERE event_id=eid) THEN RETURN NULL; END IF;
  SELECT jsonb_build_object('count',snapshot-'resolution'-'state',
    'ledger',(SELECT jsonb_agg(to_jsonb(l) ORDER BY l.channel,l.payment_id)
      FROM table_lab.ledger l WHERE l.shift_id=sid),
    'movements',(SELECT jsonb_agg(to_jsonb(d) ORDER BY d.event_id)
      FROM drawer_events d WHERE d.shift_id=sid AND d.kind='movement'))
    INTO basis;
  IF operation='propose' THEN
    IF ctx->>'role'<>'manager' THEN RETURN NULL; END IF;
    IF proposal.id IS NULL THEN
      IF snapshot->>'state'<>'hold' OR EXISTS(SELECT FROM table_lab.resolutions WHERE id=eid)
        THEN RETURN NULL; END IF;
      INSERT INTO table_lab.proposals(count_id,id,proposer,version,reason,evidence)
        VALUES(cid,eid,who,ver,evidence,basis) ON CONFLICT DO NOTHING RETURNING * INTO proposal;
    END IF;
    IF (proposal.proposer,proposal.version) IS DISTINCT FROM (who,ver) THEN RETURN NULL; END IF;
  END IF;
  IF (proposal.id,proposal.reason,proposal.evidence) IS DISTINCT FROM (eid,evidence,basis)
    THEN RETURN NULL; END IF;
  IF operation='witness' THEN
    IF ctx->>'role'<>'owner' OR who IN (proposal.proposer,snapshot->>'manager') THEN RETURN NULL; END IF;
    IF snapshot->>'state'='hold' THEN
      PERFORM taukei_auth_context(inst,hostname,proposal.proposer,proposal.version,NULL,at_time);
    END IF;
    snapshot:=table_lab.api_drawer(inst,hostname,who,ver,sess,at_time,sid,'resolve',eid,amount,evidence,observed);
    IF snapshot IS NULL THEN RETURN NULL; END IF;
  END IF;
  RETURN snapshot||jsonb_build_object('proposal',to_jsonb(proposal)-'evidence');
END $$;
REVOKE ALL ON FUNCTION public.api_drawer FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.api_drawer TO taukei_app;
COMMIT;
