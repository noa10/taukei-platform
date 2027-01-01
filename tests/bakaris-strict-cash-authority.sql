-- B0 overlay: expiry evidence on reads, no mutation authority.
-- Apply only to an empty, duly enrolled Stage A private disposable fixture
-- after the Stage A API has stopped. Its marker and mappings remain immutable.
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
  IF public.strict_catalog_ready() IS NULL OR EXISTS(SELECT FROM public.shifts)
     OR EXISTS(SELECT FROM public.station_quotes) OR EXISTS(SELECT FROM public.cash_intents)
     OR EXISTS(SELECT FROM public.orders) OR EXISTS(SELECT FROM public.payments)
     OR to_regnamespace('strict_cash') IS NOT NULL
  THEN RAISE EXCEPTION 'Expected clean enrolled Stage A read-only fixture'; END IF;
END $$;
CREATE SCHEMA strict_cash;
REVOKE ALL ON SCHEMA strict_cash FROM PUBLIC,taukei_app;
CREATE TABLE strict_cash.marker (
  site_id text PRIMARY KEY REFERENCES strict_catalog.marker(site_id),
  stage text NOT NULL CHECK(stage='read-only-expiry-b0-v1'),
  CHECK(site_id='bakaris-synthetic')
);
INSERT INTO strict_cash.marker VALUES('bakaris-synthetic','read-only-expiry-b0-v1');
REVOKE ALL ON TABLE strict_cash.marker FROM PUBLIC,taukei_app;
CREATE TRIGGER marker_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_cash.marker
 FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();

CREATE FUNCTION strict_cash.contract_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_catalog,strict_cash,pg_temp AS $$
SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='strict_cash'::regnamespace),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='strict_cash'::regnamespace AND c.relkind='r'),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid
   WHERE c.relnamespace='strict_cash'::regnamespace),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE c.relnamespace='strict_cash'::regnamespace),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,pg_get_triggerdef(t.oid)) ORDER BY c.relname,t.tgname)
   FROM pg_class c JOIN pg_trigger t ON t.tgrelid=c.oid AND NOT t.tgisinternal
   WHERE c.relnamespace='strict_cash'::regnamespace),
 'functions',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),p.prosecdef,
   p.provolatile,l.lanname,p.proconfig,p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
   WHERE p.pronamespace='strict_cash'::regnamespace)
)::text,'UTF8')),'hex')
$$;
REVOKE ALL ON FUNCTION strict_cash.contract_digest() FROM PUBLIC,taukei_app;

-- B0 remains empty and read-only, so reuse the pinned *owner-only* Stage A
-- pure readiness helper to attest its exact unchanged mapping/schema.
CREATE FUNCTION public.strict_cash_ready() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,pg_temp AS $$
SELECT CASE WHEN
 strict_cash.contract_digest()='88446d0fbda48ad25412d5f1a06b49a48403b6155c8949cc284bd1f37aea8914'
 AND (SELECT nspowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
   FROM pg_namespace WHERE nspname='strict_cash')
 AND NOT has_schema_privilege('taukei_app','strict_cash','USAGE,CREATE')
 AND NOT EXISTS (SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
   WHERE n.nspname='strict_cash' AND a.grantee<>n.nspowner)
 AND NOT EXISTS (SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace='strict_cash'::regnamespace AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.pronamespace='strict_cash'::regnamespace AND a.grantee<>p.proowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_cash_ready()'),
     to_regprocedure('public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 AND NOT has_function_privilege('taukei_app','public.strict_catalog_ready()','EXECUTE')
 AND NOT has_function_privilege('taukei_app','public.strict_catalog_command(text,text,text,integer,text,text,jsonb)','EXECUTE')
 AND (SELECT count(*) FROM strict_cash.marker)=1
 AND EXISTS (SELECT FROM strict_cash.marker WHERE site_id='bakaris-synthetic' AND stage='read-only-expiry-b0-v1')
 THEN public.strict_catalog_ready() ELSE NULL END
$$;

-- Runtime is the trusted bearer-verification boundary, not a compromised DB
-- connection. The epoch is a separate trusted API argument, never JSON input.
-- B0 reads call only the exact owner-only A read dispatcher; check the real
-- clock both before and after its authorization/device row-lock waits.
CREATE FUNCTION public.strict_cash_command(site text, hostname text, actor text, ver integer, pin text, bearer_exp bigint, op text, args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,pg_temp AS $$
DECLARE result jsonb;
BEGIN
  IF bearer_exp IS NULL OR bearer_exp NOT BETWEEN 1 AND 9007199254740991
    OR extract(epoch FROM clock_timestamp()) >= bearer_exp THEN RAISE EXCEPTION 'INVALID_SESSION'; END IF;
  IF site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
     OR op IS NULL OR op NOT IN ('scope','catalog') OR args IS DISTINCT FROM '{}'::jsonb
     OR public.strict_cash_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  result:=public.strict_catalog_command(site,hostname,actor,ver,pin,op,args);
  IF extract(epoch FROM clock_timestamp()) >= bearer_exp THEN RAISE EXCEPTION 'INVALID_SESSION'; END IF;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.strict_catalog_ready(),public.strict_catalog_command(text,text,text,integer,text,text,jsonb) FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_cash_ready(),public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION public.strict_cash_ready(),public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb) TO taukei_app;
COMMIT;
