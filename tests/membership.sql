-- Run against the disposable synthetic stack after 0011.
BEGIN;
DO $$
DECLARE
  site text;
  host text;
  sv int;
  digest text:=repeat('a',64);
  member outlet_memberships%ROWTYPE;
BEGIN
  SELECT installation_id,allowed_host INTO STRICT site,host FROM installations WHERE active;
  SELECT session_version INTO STRICT sv FROM staff WHERE id='staff-cashier-a';
  PERFORM api_create_web_session(site,host,'staff-cashier-a',sv,digest,now()+interval '1 hour',now());
  PERFORM api_resolve_web_session(site,host,digest,now());
  DELETE FROM outlet_memberships WHERE staff_id='staff-cashier-a' RETURNING * INTO STRICT member;
  INSERT INTO outlet_memberships SELECT member.*;
  BEGIN
    PERFORM api_resolve_web_session(site,host,digest,now());
    RAISE EXCEPTION 'Old cookie survived rebind';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'SESSION_REVOKED' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM api_authorize_bearer(site,host,'staff-cashier-a',sv,now());
    RAISE EXCEPTION 'Old bearer survived rebind';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'SESSION_REVOKED' THEN RAISE; END IF;
  END;
END $$;
ROLLBACK;
