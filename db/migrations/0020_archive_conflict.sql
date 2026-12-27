BEGIN;
-- Serialize before reading the archive, including overlapping retries.
CREATE OR REPLACE FUNCTION public.api_drawer(inst text, hostname text, who text, ver integer, sess text,
  at_time timestamptz, sid text, operation text, eid uuid, amount integer, evidence text, observed text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE
  ctx jsonb;
  snap jsonb;
  cid uuid;
  stored jsonb;
  p table_lab.proposals%ROWTYPE;
  old table_lab.retired_proposals%ROWTYPE;
  receipt jsonb;
  role_name text;
BEGIN
  IF operation IS NULL OR operation NOT IN ('read','count','movement','propose','witness','retire')
    THEN RETURN NULL; END IF;
  ctx:=taukei_auth_context(inst,hostname,who,ver,sess,at_time);
  role_name:=ctx->>'role';
  IF coalesce(role_name,'') NOT IN ('owner','manager') THEN RETURN NULL; END IF;

  -- The private 0017 entry point performs authentication and locks the shift.
  snap:=table_lab.drawer_v17(inst,hostname,who,ver,sess,at_time,sid,'read',NULL,NULL,NULL,NULL);
  -- A retirement receipt is the durable, authorized readback of that event.
  -- Later replacement proposals and resolutions cannot rewrite it.
  SELECT * INTO old FROM table_lab.retired_proposals WHERE id=eid;
  IF old.id IS NOT NULL THEN
    IF operation<>'retire' OR role_name<>'owner'
      OR NOT EXISTS (SELECT FROM drawer_events d WHERE d.event_id=old.count_id
        AND d.shift_id=sid AND d.installation_id=inst)
      OR (old.retired_by,old.actor_version,old.reason) IS DISTINCT FROM (who,ver,evidence)
      OR amount IS DISTINCT FROM (old.receipt->>'varianceSen')::integer
      OR observed IS DISTINCT FROM old.receipt->>'observed' THEN RETURN NULL; END IF;
    RETURN old.receipt;
  END IF;

  IF snap IS NULL THEN RETURN NULL; END IF;
  IF operation='read' THEN
    -- Legacy counts without captured evidence remain readable. Once evidence
    -- exists it must still describe the same money, including for reads.
    IF snap->>'eventId' IS NOT NULL AND EXISTS
        (SELECT FROM table_lab.count_basis WHERE count_id=(snap->>'eventId')::uuid) THEN
      IF NOT EXISTS (SELECT FROM table_lab.count_basis
        WHERE count_id=(snap->>'eventId')::uuid
          AND basis=table_lab.basis(sid,snap-'proposal')) THEN RETURN NULL; END IF;
    END IF;
    RETURN snap;
  END IF;
  IF operation IN ('count','movement') THEN
    RETURN table_lab.drawer_v17(inst,hostname,who,ver,sess,at_time,sid,operation,eid,amount,evidence,observed);
  END IF;

  cid:=(snap->>'eventId')::uuid;
  SELECT basis INTO stored FROM table_lab.count_basis WHERE count_id=cid FOR SHARE;
  IF NOT FOUND OR stored IS DISTINCT FROM table_lab.basis(sid,snap-'proposal') THEN RETURN NULL; END IF;
  IF operation IN ('propose','witness') THEN
    RETURN table_lab.drawer_v17(inst,hostname,who,ver,sess,at_time,sid,operation,eid,amount,evidence,observed);
  END IF;

  -- operation='retire'. Validate and serialize exactly as 0017 did, then bind
  -- the original authorized receipt to the append-only archive.
  IF role_name<>'owner' OR snap->>'state' IS DISTINCT FROM 'hold'
    OR who=snap->>'manager' OR observed IS DISTINCT FROM snap->>'observed'
    OR amount IS DISTINCT FROM (snap->>'varianceSen')::integer
    OR evidence IS NULL OR length(btrim(evidence)) NOT BETWEEN 8 AND 240
    OR eid IS NULL THEN RETURN NULL; END IF;
  SELECT * INTO p FROM table_lab.proposals WHERE count_id=cid AND id=eid FOR UPDATE;
  IF NOT FOUND OR p.proposer=who THEN RETURN NULL; END IF;
  BEGIN
    PERFORM taukei_auth_context(inst,hostname,p.proposer,p.version,NULL,at_time);
    RETURN NULL;
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT IN ('SESSION_REVOKED','STAFF_FORBIDDEN') THEN RAISE; END IF;
  END;
  receipt:=snap-'proposal'||jsonb_build_object(
    'retiredProposalId',eid,'retiredProposal',to_jsonb(p)-'evidence');
  INSERT INTO table_lab.retired_proposals
    (id,count_id,original,retired_by,actor_version,reason,receipt)
  VALUES(eid,cid,to_jsonb(p),who,ver,evidence,receipt)
  ON CONFLICT (id) DO NOTHING;
  -- Same-shift retries already read their receipt under the shift lock.
  -- Never consume a proposal when another archive owns the key.
  IF NOT FOUND THEN RETURN NULL; END IF;
  DELETE FROM table_lab.proposals WHERE id=eid;
  RETURN receipt;
END $$;
REVOKE ALL ON FUNCTION public.api_drawer FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.api_drawer TO taukei_app;
COMMIT;
