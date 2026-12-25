BEGIN;
CREATE OR REPLACE FUNCTION advance_staff_version() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public AS $$
BEGIN
  IF NEW.session_version < OLD.session_version THEN RAISE EXCEPTION 'SESSION_REVOKED'; END IF;
  IF NEW.role<>OLD.role OR NEW.active<>OLD.active THEN
    NEW.session_version:=greatest(NEW.session_version,OLD.session_version+1);
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION advance_staff_version FROM PUBLIC;
DROP TRIGGER IF EXISTS staff_rotation ON staff;
CREATE TRIGGER staff_rotation BEFORE UPDATE ON staff FOR EACH ROW EXECUTE FUNCTION advance_staff_version();

-- Lock membership before staff, like the revocation trigger.
CREATE OR REPLACE FUNCTION public.taukei_auth_context(
  p_installation_id text,
  p_host text,
  p_staff_id text,
  p_session_version integer,
  p_session_hash text,
  p_now timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_installation installations%ROWTYPE;
  v_outlet outlets%ROWTYPE;
  v_merchant merchants%ROWTYPE;
  v_staff staff%ROWTYPE;
  v_membership outlet_memberships%ROWTYPE;
  v_session web_sessions%ROWTYPE;
BEGIN
  IF p_now IS NULL OR p_host IS NULL OR btrim(p_host) = '' THEN
    RAISE EXCEPTION 'INVALID_AUTH_CONTEXT' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_installation FROM installations
  WHERE installation_id = p_installation_id FOR SHARE;
  IF NOT FOUND OR NOT v_installation.active THEN
    RAISE EXCEPTION 'INSTALLATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_outlet FROM outlets
  WHERE id = v_installation.outlet_id AND merchant_id = v_installation.merchant_id FOR SHARE;
  SELECT * INTO v_merchant FROM merchants WHERE id = v_installation.merchant_id FOR SHARE;
  IF v_outlet.id IS NULL OR v_merchant.id IS NULL OR NOT v_outlet.active OR NOT v_merchant.active THEN
    RAISE EXCEPTION 'INSTALLATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF lower(btrim(p_host)) IS DISTINCT FROM v_installation.allowed_host THEN
    RAISE EXCEPTION 'HOST_NOT_ALLOWED' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_membership FROM outlet_memberships
  WHERE staff_id = p_staff_id AND outlet_id = v_installation.outlet_id FOR SHARE;
  SELECT * INTO v_staff FROM staff WHERE id = p_staff_id FOR SHARE;
  IF NOT FOUND OR NOT v_staff.active OR v_staff.session_version IS DISTINCT FROM p_session_version THEN
    RAISE EXCEPTION 'SESSION_REVOKED' USING ERRCODE = 'P0001';
  END IF;
  IF v_staff.role NOT IN ('cashier', 'manager', 'owner') THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN' USING ERRCODE = 'P0001';
  END IF;
  IF v_membership.staff_id IS NULL OR NOT v_membership.active OR v_membership.role IS DISTINCT FROM v_staff.role THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN' USING ERRCODE = 'P0001';
  END IF;
  IF p_session_hash IS NOT NULL THEN
    SELECT * INTO v_session FROM web_sessions
    WHERE token_hash = p_session_hash FOR SHARE;
    IF NOT FOUND
      OR v_session.staff_id IS DISTINCT FROM p_staff_id
      OR v_session.installation_id IS DISTINCT FROM p_installation_id
      OR v_session.session_version IS DISTINCT FROM p_session_version
      OR v_session.revoked_at IS NOT NULL
      OR v_session.expires_at <= p_now THEN
      RAISE EXCEPTION 'SESSION_REVOKED' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  RETURN jsonb_build_object(
    'staffId', v_staff.id,
    'role', v_staff.role,
    'merchantId', v_installation.merchant_id,
    'outletId', v_installation.outlet_id,
    'installationId', v_installation.installation_id,
    'sessionVersion', v_staff.session_version,
    'sessionExpiresAt', CASE WHEN p_session_hash IS NULL THEN NULL ELSE to_char(
      v_session.expires_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'
    ) END
  );
END;
$$;


-- Removing and restoring a grant must never restore a previous bearer or cookie.
CREATE FUNCTION public.revoke_membership_sessions() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
  IF TG_OP='UPDATE' THEN
    IF NEW IS NOT DISTINCT FROM OLD THEN RETURN NEW; END IF;
    UPDATE public.staff SET session_version=session_version+1 WHERE id IN (OLD.staff_id,NEW.staff_id);
  ELSE
    UPDATE public.staff SET session_version=session_version+1 WHERE id=OLD.staff_id;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.revoke_membership_sessions FROM PUBLIC;
CREATE TRIGGER membership_rotation AFTER UPDATE OR DELETE ON public.outlet_memberships
FOR EACH ROW EXECUTE FUNCTION public.revoke_membership_sessions();
-- Existing installations may already have restored a membership without rotation.
UPDATE public.staff SET session_version=session_version+1;
COMMIT;
