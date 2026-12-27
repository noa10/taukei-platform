-- Supply expected_owner independently from the installation record.
-- Run in a dedicated psql -X session before opening the strict drawer.
\set ON_ERROR_STOP on
BEGIN READ ONLY;
SET LOCAL search_path = pg_catalog;
SELECT EXISTS (
  SELECT FROM pg_roles r
  WHERE r.rolname::text = :'expected_owner'
    AND current_database()::text = :'expected_db'
    AND EXISTS (
      SELECT FROM public.installations
      WHERE installation_id = :'expected_site' AND active
        AND merchant_id = :'expected_merchant' AND outlet_id = :'expected_outlet'
    )
    AND r.oid <> 'taukei_app'::regrole
    AND (SELECT count(*) FROM pg_class c
         WHERE c.oid IN ('public.installations'::regclass,
                         'public.payments'::regclass,
                         'public.drawer_events'::regclass)
           AND c.relkind IN ('r','p') AND c.relowner = r.oid) = 3
    AND EXISTS (
      SELECT FROM pg_proc p
      WHERE p.oid = 'public.api_drawer(text,text,text,integer,text,timestamptz,text,text,uuid,integer,text,text)'::regprocedure
        AND p.prokind = 'f' AND p.proowner = r.oid
    )
) AS owner_matches \gset
\if :owner_matches
COMMIT;
\echo Drawer migration owner verified
\else
DO $$ BEGIN RAISE EXCEPTION 'Drawer migration owner mismatch'; END $$;
\endif
