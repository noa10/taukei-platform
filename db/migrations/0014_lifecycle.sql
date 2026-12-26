BEGIN;
-- Retire identities in place. Reusing a key must never revive old credentials.
CREATE FUNCTION protect_scope_identity() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  IF TG_OP='DELETE' OR to_jsonb(OLD)->TG_ARGV[0] IS DISTINCT FROM to_jsonb(NEW)->TG_ARGV[0] THEN
    RAISE EXCEPTION 'RETIRE_IDENTITY_IN_PLACE';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION protect_scope_identity FROM PUBLIC;
CREATE TRIGGER immutable_staff BEFORE DELETE OR UPDATE OF id ON staff
FOR EACH ROW EXECUTE FUNCTION protect_scope_identity('id');
CREATE TRIGGER immutable_site BEFORE DELETE OR UPDATE OF installation_id ON installations
FOR EACH ROW EXECUTE FUNCTION protect_scope_identity('installation_id');
CREATE TRIGGER immutable_outlet BEFORE DELETE OR UPDATE OF id ON outlets
FOR EACH ROW EXECUTE FUNCTION protect_scope_identity('id');
CREATE TRIGGER immutable_merchant BEFORE DELETE OR UPDATE OF id ON merchants
FOR EACH ROW EXECUTE FUNCTION protect_scope_identity('id');

CREATE FUNCTION rotate_scope_staff() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  IF NEW IS NOT DISTINCT FROM OLD THEN RETURN NULL; END IF;
  IF TG_TABLE_NAME='installations' THEN
    UPDATE staff SET session_version=session_version+1 WHERE id IN
      (SELECT staff_id FROM outlet_memberships WHERE outlet_id IN (OLD.outlet_id,NEW.outlet_id));
  ELSIF TG_TABLE_NAME='outlets' THEN
    UPDATE staff SET session_version=session_version+1 WHERE id IN
      (SELECT staff_id FROM outlet_memberships WHERE outlet_id=OLD.id);
  ELSE
    UPDATE staff SET session_version=session_version+1 WHERE id IN
      (SELECT m.staff_id FROM outlet_memberships m JOIN outlets o ON m.outlet_id=o.id WHERE o.merchant_id=OLD.id);
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION rotate_scope_staff FROM PUBLIC;
CREATE TRIGGER site_rotation AFTER UPDATE OF active,allowed_host,outlet_id,merchant_id ON installations
FOR EACH ROW EXECUTE FUNCTION rotate_scope_staff();
CREATE TRIGGER outlet_rotation AFTER UPDATE OF active,merchant_id ON outlets
FOR EACH ROW EXECUTE FUNCTION rotate_scope_staff();
CREATE TRIGGER merchant_rotation AFTER UPDATE OF active ON merchants
FOR EACH ROW EXECUTE FUNCTION rotate_scope_staff();

CREATE UNIQUE INDEX one_live_site_per_outlet ON installations(merchant_id,outlet_id) WHERE active;

CREATE OR REPLACE FUNCTION taukei_route_ticket()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
  INSERT INTO kitchen_tickets(order_id, installation_id, merchant_id, outlet_id)
  SELECT NEW.id, installation_id, NEW.merchant_id, NEW.outlet_id
  FROM installations
  WHERE merchant_id=NEW.merchant_id AND outlet_id=NEW.outlet_id AND active FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'INSTALLATION_UNAVAILABLE'; END IF;
  RETURN NEW;
END;
$$;
CREATE OR REPLACE FUNCTION worker_claim_events(p_site text, p_worker_id text, p_limit integer)
RETURNS TABLE (
  id uuid,
  job_id text,
  order_id uuid,
  revision integer,
  attempts integer,
  payload jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF p_worker_id IS NULL OR length(p_worker_id) < 1 OR p_limit NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'INVALID_WORKER_CLAIM' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  WITH candidates AS (
    SELECT e.id
    FROM outbox_events e
    JOIN orders o ON o.id=e.order_id
    JOIN kitchen_tickets k ON k.order_id=o.id AND k.installation_id=p_site
      AND (k.merchant_id,k.outlet_id)=(o.merchant_id,o.outlet_id)
    JOIN installations i ON (i.merchant_id,i.outlet_id)=(o.merchant_id,o.outlet_id)
    WHERE i.active AND i.installation_id=p_site
      AND NOT EXISTS (SELECT FROM installations j WHERE j.active AND j.outlet_id=i.outlet_id AND j.installation_id<>p_site)
      AND ((e.status IN ('pending', 'failed') AND e.available_at <= now())
       OR (e.status = 'publishing' AND e.claimed_at < now() - interval '5 minutes'))
    ORDER BY e.created_at, e.id
    FOR UPDATE OF e SKIP LOCKED
    LIMIT p_limit
  )
  UPDATE outbox_events e
  SET status = 'publishing', claimed_at = now(), claimed_by = p_worker_id,
      attempts = e.attempts + 1, last_error = NULL
  FROM candidates c
  WHERE e.id = c.id
  RETURNING e.id, e.job_id, e.order_id, e.revision, e.attempts, e.payload;
END;
$$;

-- Recheck the destination under a lock for claims and both terminal transitions.
-- Skip a retired destination without notifying or consuming its event.
CREATE FUNCTION guard_event_destination() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  PERFORM 1 FROM kitchen_tickets k JOIN installations i
    USING(installation_id,merchant_id,outlet_id)
    WHERE k.order_id=OLD.order_id AND i.active FOR SHARE OF i;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION guard_event_destination FROM PUBLIC;
CREATE TRIGGER event_destination BEFORE UPDATE OF status ON outbox_events
FOR EACH ROW EXECUTE FUNCTION guard_event_destination();
COMMIT;
