-- Stage A: disposable-only, read-only strict catalog compatibility boundary.
-- Stop the baseline API after three real mTLS enrollments, before this cutover.
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
  IF (SELECT count(*) FROM public.installations) <> 1 OR NOT EXISTS (
    SELECT FROM public.installations WHERE installation_id='bakaris-synthetic'
      AND allowed_host='pos.bakaris-synthetic.test' AND active
      AND outlet_id='outlet-bakaris-synthetic' AND merchant_id='merchant-bakaris-synthetic'
  ) OR to_regnamespace('table_lab') IS NOT NULL OR to_regclass('public.drawer_events') IS NOT NULL
     OR to_regclass('public.synthetic_shift_counts') IS NOT NULL
     OR to_regprocedure('public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)') IS NOT NULL
     OR to_regprocedure('public.require_register_quote()') IS NOT NULL
     OR NOT public.synthetic_site_ready()
     OR EXISTS (SELECT FROM public.shifts) OR EXISTS (SELECT FROM public.station_quotes)
     OR EXISTS (SELECT FROM public.practice_opening_intents)
     OR EXISTS (SELECT FROM public.cash_intents) OR EXISTS (SELECT FROM public.checkouts)
     OR EXISTS (SELECT FROM public.orders) OR EXISTS (SELECT FROM public.order_items)
     OR EXISTS (SELECT FROM public.payments) OR EXISTS (SELECT FROM public.payment_allocations)
     OR EXISTS (SELECT FROM public.receipts) OR EXISTS (SELECT FROM public.checkout_requests)
     OR EXISTS (SELECT FROM public.practice_receipts) OR EXISTS (SELECT FROM public.practice_abandonments)
     OR EXISTS (SELECT FROM public.station_print_pairs) OR EXISTS (SELECT FROM public.outbox_events)
  THEN RAISE EXCEPTION 'Expected fresh enrolled dedicated strict fixture'; END IF;
END $$;

CREATE SCHEMA strict_catalog;
REVOKE ALL ON SCHEMA strict_catalog FROM PUBLIC,taukei_app;
CREATE TABLE strict_catalog.marker (
  site_id text PRIMARY KEY REFERENCES public.installations(installation_id)
    CHECK(site_id='bakaris-synthetic'),
  outlet_id text NOT NULL REFERENCES public.outlets(id)
    CHECK(outlet_id='outlet-bakaris-synthetic'),
  stage text NOT NULL CHECK(stage='read-only-stage-a-v1')
);
INSERT INTO strict_catalog.marker VALUES ('bakaris-synthetic','outlet-bakaris-synthetic','read-only-stage-a-v1');

CREATE TABLE strict_catalog.actor_devices (
  site_id text NOT NULL REFERENCES strict_catalog.marker(site_id),
  outlet_id text NOT NULL REFERENCES public.outlets(id) CHECK(outlet_id='outlet-bakaris-synthetic'),
  staff_id text NOT NULL REFERENCES public.staff(id),
  role text NOT NULL CHECK(role IN ('cashier','manager','owner')),
  fingerprint text NOT NULL CHECK(fingerprint ~ '^([A-F0-9]{2}:){31}[A-F0-9]{2}$'),
  PRIMARY KEY(site_id,staff_id), UNIQUE(site_id,role), UNIQUE(site_id,fingerprint),
  FOREIGN KEY(site_id,fingerprint) REFERENCES public.station_devices(site_id,fingerprint),
  CHECK((role,staff_id) IN (('cashier','clerk-bakaris-synthetic'),
    ('manager','manager-bakaris-synthetic'),('owner','owner-bakaris-synthetic')))
);
INSERT INTO strict_catalog.actor_devices VALUES
 ('bakaris-synthetic','outlet-bakaris-synthetic','clerk-bakaris-synthetic','cashier',:'cashier_pin'),
 ('bakaris-synthetic','outlet-bakaris-synthetic','manager-bakaris-synthetic','manager',:'manager_pin'),
 ('bakaris-synthetic','outlet-bakaris-synthetic','owner-bakaris-synthetic','owner',:'owner_pin');
DO $$ BEGIN
  IF (SELECT count(*) FROM public.station_devices) <> 3 OR
     (SELECT count(*) FROM strict_catalog.actor_devices a
       JOIN public.station_devices d USING(site_id,fingerprint)
       JOIN public.staff s ON s.id=a.staff_id
       JOIN public.outlet_memberships m ON m.staff_id=s.id AND m.outlet_id=a.outlet_id
       WHERE d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL AND NOT d.revoked
         AND d.enrolled_by='owner-bakaris-synthetic' AND d.authorized_owner=d.enrolled_by
         AND s.active AND s.role=a.role AND m.active AND m.role=a.role) <> 3
  THEN RAISE EXCEPTION 'Expected three distinct currently enrolled role/device pairs'; END IF;
END $$;
REVOKE ALL ON ALL TABLES IN SCHEMA strict_catalog FROM PUBLIC,taukei_app;
CREATE FUNCTION strict_catalog.freeze_mapping() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN RAISE EXCEPTION 'IMMUTABLE_STRICT_MAPPING'; END $$;
CREATE TRIGGER marker_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_catalog.marker
  FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();
CREATE TRIGGER actor_devices_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_catalog.actor_devices
  FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();
REVOKE ALL ON FUNCTION strict_catalog.freeze_mapping() FROM PUBLIC,taukei_app;

-- Plain catalog reads only: no auth locks, advisory locks, writes or function
-- execution on target rows. All definitions are in the signed-off fixture,
-- and the expected digest is a literal derived on PG18.7 from that DDL.
CREATE FUNCTION strict_catalog.contract_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_catalog,pg_temp AS $$
SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='strict_catalog'::regnamespace),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='strict_catalog'::regnamespace AND c.relkind='r'),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid
   WHERE c.relnamespace='strict_catalog'::regnamespace),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE c.relnamespace='strict_catalog'::regnamespace),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,pg_get_triggerdef(t.oid)) ORDER BY c.relname,t.tgname)
   FROM pg_class c JOIN pg_trigger t ON t.tgrelid=c.oid AND NOT t.tgisinternal
   WHERE c.relnamespace='strict_catalog'::regnamespace),
 'functions',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),p.prosecdef,
   p.provolatile,l.lanname,p.proconfig,p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
   WHERE p.pronamespace='strict_catalog'::regnamespace)
)::text,'UTF8')),'hex')
$$;
REVOKE ALL ON FUNCTION strict_catalog.contract_digest() FROM PUBLIC,taukei_app;

-- Return the exact sorted provisioned pins, or NULL on any contract mismatch.
-- A revoked actor is denied by the command, not a global readiness outage.
CREATE FUNCTION public.strict_catalog_ready() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,pg_temp AS $$
SELECT CASE WHEN
 strict_catalog.contract_digest() = 'ebc5139735469226d39d7d32078fb73ad86dd44893f5e878915bfe5f05fffa9c'
 AND (SELECT nspowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
   FROM pg_namespace WHERE nspname='strict_catalog')
 AND NOT has_schema_privilege('taukei_app','strict_catalog','USAGE,CREATE')
 AND NOT EXISTS (SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
   WHERE n.nspname='strict_catalog' AND a.grantee<>n.nspowner)
 AND NOT EXISTS (SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace='strict_catalog'::regnamespace AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.pronamespace='strict_catalog'::regnamespace AND a.grantee<>p.proowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_catalog_ready()'),
     to_regprocedure('public.strict_catalog_command(text,text,text,integer,text,text,jsonb)'))
   AND a.grantee<>p.proowner AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 AND public.synthetic_site_ready()
 AND (SELECT count(*) FROM strict_catalog.marker)=1
 AND EXISTS (SELECT FROM strict_catalog.marker WHERE site_id='bakaris-synthetic'
   AND outlet_id='outlet-bakaris-synthetic' AND stage='read-only-stage-a-v1')
 AND (SELECT count(*) FROM strict_catalog.actor_devices)=3
 AND (SELECT count(*) FROM public.station_devices)=3
 AND (SELECT count(*) FROM strict_catalog.actor_devices a JOIN public.station_devices d USING(site_id,fingerprint)
    WHERE d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL
       AND d.enrolled_by='owner-bakaris-synthetic' AND d.authorized_owner=d.enrolled_by)=3
 AND to_regnamespace('table_lab') IS NULL AND to_regclass('public.drawer_events') IS NULL
 AND to_regclass('public.synthetic_shift_counts') IS NULL
 AND to_regprocedure('public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)') IS NULL
 AND to_regprocedure('public.require_register_quote()') IS NULL
 AND NOT EXISTS (SELECT FROM public.shifts) AND NOT EXISTS (SELECT FROM public.station_quotes)
 AND NOT EXISTS (SELECT FROM public.practice_opening_intents)
 AND NOT EXISTS (SELECT FROM public.cash_intents) AND NOT EXISTS (SELECT FROM public.checkouts)
 AND NOT EXISTS (SELECT FROM public.orders) AND NOT EXISTS (SELECT FROM public.order_items)
 AND NOT EXISTS (SELECT FROM public.payments) AND NOT EXISTS (SELECT FROM public.payment_allocations)
 AND NOT EXISTS (SELECT FROM public.receipts) AND NOT EXISTS (SELECT FROM public.checkout_requests)
 AND NOT EXISTS (SELECT FROM public.practice_receipts) AND NOT EXISTS (SELECT FROM public.practice_abandonments)
 AND NOT EXISTS (SELECT FROM public.station_print_pairs) AND NOT EXISTS (SELECT FROM public.outbox_events)
 THEN (SELECT array_agg(fingerprint ORDER BY fingerprint) FROM strict_catalog.actor_devices)
 ELSE NULL END
$$;

CREATE FUNCTION public.strict_catalog_command(site text, hostname text, actor text, ver integer, pin text, op text, args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,pg_temp AS $$
DECLARE ctx jsonb;
BEGIN
  IF site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
     OR op IS NULL OR op NOT IN ('scope','catalog') OR args IS DISTINCT FROM '{}'::jsonb
     OR public.strict_catalog_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  ctx:=public.taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
  PERFORM FROM strict_catalog.actor_devices a JOIN public.station_devices d USING(site_id,fingerprint)
    WHERE a.site_id=site AND a.outlet_id=ctx->>'outletId' AND a.staff_id=actor AND a.role=ctx->>'role'
      AND a.fingerprint=pin AND d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL
      AND d.enrolled_by=d.authorized_owner AND NOT d.revoked FOR SHARE OF d;
  IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  IF op='catalog' THEN RETURN public.station_command(site,hostname,actor,ver,pin,'catalog','{}'); END IF;
  RETURN jsonb_build_object('schemaVersion',1,'installationId',ctx->>'installationId',
    'outletId',ctx->>'outletId','staffId',ctx->>'staffId','sessionVersion',(ctx->>'sessionVersion')::integer,
    'deviceFingerprint',pin,'role',ctx->>'role');
END $$;
REVOKE ALL ON FUNCTION public.strict_catalog_ready(),public.strict_catalog_command(text,text,text,integer,text,text,jsonb) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION public.strict_catalog_ready(),public.strict_catalog_command(text,text,text,integer,text,text,jsonb) TO taukei_app;

-- Stage A exposes only the two narrow reads and baseline health/auth context.
-- The old functions (including the settlement and register guards) remain
-- installed verbatim but are no longer executable by this profile's runtime.
REVOKE ALL ON FUNCTION
 public.practice_cash(text,text,text,integer,text,text,jsonb),
 public.station_command(text,text,text,integer,text,text,jsonb),
 public.api_create_web_session(text,text,text,integer,text,timestamptz,timestamptz),
 public.api_resolve_web_session(text,text,text,timestamptz),
 public.api_revoke_web_session(text,text,text,timestamptz),
 public.api_get_checkout_scoped(text,text,text,text,integer,text,timestamptz),
 public.api_export_sales(text,text,text,integer,text,timestamptz),
 public.api_cash_shift(text,text,text,integer,text,timestamptz,text),
 public.api_confirm_cash(text,text,text,integer,text,timestamptz,text,text,text),
 public.api_kitchen_tickets(text,text,text,integer,text,timestamptz),
 public.api_advance_kitchen(text,text,text,integer,text,timestamptz,uuid,integer),
 public.worker_claim_events(text,text,integer),
 public.worker_complete_event(uuid,text),
 public.worker_fail_event(uuid,text,text),
 public.api_cash_intent(text,text,text,integer,text,timestamptz,text,text,text,text,text,integer,text,text),
 public.api_paid_review(text,text,text,integer,text,timestamptz,text),
 public.api_create_sale_scoped(text,text,text,integer,text,text,text,text,text,jsonb,text,integer,timestamptz)
 FROM PUBLIC,taukei_app;
COMMIT;
