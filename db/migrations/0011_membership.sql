BEGIN;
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
