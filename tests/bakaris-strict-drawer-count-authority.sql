-- C02 adds an immutable synthetic count hold to a NEW pristine C01 disposable fixture.
-- No earlier fixture migration, closure, release, movement or witness authority.
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF to_regnamespace('strict_drawer_count') IS NOT NULL OR to_regprocedure('public.strict_drawer_count_ready()') IS NOT NULL
 OR to_regprocedure('public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb)') IS NOT NULL
 OR to_regnamespace('strict_drawer_read') IS NULL OR to_regprocedure('public.strict_drawer_read_ready()') IS NULL
 THEN RAISE EXCEPTION 'Expected pristine stopped C01 disposable fixture for C02'; END IF;
 IF public.strict_drawer_read_ready() IS NULL
 OR EXISTS(SELECT FROM strict_post.permits) OR EXISTS(SELECT FROM strict_post.terminals)
 OR EXISTS(SELECT FROM strict_post.identities) OR EXISTS(SELECT FROM strict_post.openings)
 OR EXISTS(SELECT FROM strict_post.quotes) OR EXISTS(SELECT FROM strict_post.intents)
 OR EXISTS(SELECT FROM strict_post.active_claims) OR EXISTS(SELECT FROM strict_post.ledger)
 OR EXISTS(SELECT FROM strict_post.write_marks)
 OR EXISTS(SELECT FROM public.shifts) OR EXISTS(SELECT FROM public.practice_opening_intents)
 OR EXISTS(SELECT FROM public.station_quotes) OR EXISTS(SELECT FROM public.checkouts)
 OR EXISTS(SELECT FROM public.orders) OR EXISTS(SELECT FROM public.order_items)
 OR EXISTS(SELECT FROM public.payments) OR EXISTS(SELECT FROM public.payment_allocations)
 OR EXISTS(SELECT FROM public.receipts) OR EXISTS(SELECT FROM public.checkout_requests)
 OR EXISTS(SELECT FROM public.practice_receipts) OR EXISTS(SELECT FROM public.outbox_events)
 OR EXISTS(SELECT FROM public.kitchen_tickets) OR EXISTS(SELECT FROM public.station_print_pairs)
 OR EXISTS(SELECT FROM public.retired_idempotency_keys)
 THEN RAISE EXCEPTION 'Expected pristine stopped C01 disposable fixture for C02'; END IF;
END $$;

CREATE SCHEMA strict_drawer_count;
REVOKE ALL ON SCHEMA strict_drawer_count FROM PUBLIC,taukei_app;
CREATE TABLE strict_drawer_count.marker (
 site_id text PRIMARY KEY REFERENCES strict_drawer_read.marker(site_id),
 merchant_id text NOT NULL REFERENCES public.merchants(id),
 outlet_id text NOT NULL,
 stage text NOT NULL CHECK(stage='immutable-count-c02-v1'),
 FOREIGN KEY(outlet_id,merchant_id) REFERENCES public.outlets(id,merchant_id),
 CHECK(site_id='bakaris-synthetic' AND merchant_id='merchant-bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic')
);
INSERT INTO strict_drawer_count.marker VALUES('bakaris-synthetic','merchant-bakaris-synthetic','outlet-bakaris-synthetic','immutable-count-c02-v1');
CREATE TRIGGER marker_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_drawer_count.marker
 FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();

CREATE TABLE strict_drawer_count.permits (
 tx xid8 PRIMARY KEY, site_id text NOT NULL REFERENCES strict_drawer_count.marker(site_id),
 merchant_id text NOT NULL REFERENCES public.merchants(id), outlet_id text NOT NULL,
 scope jsonb NOT NULL, body jsonb NOT NULL,
 bearer_exp bigint NOT NULL CHECK(bearer_exp BETWEEN 1 AND 9007199254740991),
 authorized_at timestamptz NOT NULL,
 FOREIGN KEY(outlet_id,merchant_id) REFERENCES public.outlets(id,merchant_id)
);
CREATE TABLE strict_drawer_count.counts (
 tx xid8 NOT NULL UNIQUE REFERENCES strict_drawer_count.permits(tx),
 site_id text NOT NULL REFERENCES strict_drawer_count.marker(site_id),
 merchant_id text NOT NULL REFERENCES public.merchants(id), outlet_id text NOT NULL,
 count_id uuid NOT NULL, shift_id text NOT NULL REFERENCES public.shifts(id), scope jsonb NOT NULL, body jsonb NOT NULL,
 basis jsonb NOT NULL, revision jsonb NOT NULL, permit_set_digest text NOT NULL CHECK(permit_set_digest ~ '^[a-f0-9]{64}$'),
 expected_sen integer NOT NULL CHECK(expected_sen>=0), counted_sen integer NOT NULL CHECK(counted_sen>=0),
 variance_sen integer NOT NULL CHECK(variance_sen=counted_sen::bigint-expected_sen::bigint),
 outcome text NOT NULL CHECK(outcome=CASE WHEN variance_sen=0 THEN 'BALANCED_PENDING_WITNESS' ELSE 'VARIANCE_HOLD' END),
 decided_at timestamptz NOT NULL, receipt jsonb NOT NULL,
 PRIMARY KEY(site_id,count_id), UNIQUE(site_id,outlet_id), UNIQUE(site_id,shift_id),
 FOREIGN KEY(outlet_id,merchant_id) REFERENCES public.outlets(id,merchant_id)
);
CREATE FUNCTION strict_drawer_count.prior_pins(runtime_granted boolean) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_drawer_read,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT NOT EXISTS(
  SELECT FROM (VALUES
   ('public.strict_drawer_read_ready()','text[]',true,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, pg_temp','60857da7afcd9a23c353c42519b7d1519e39231aaa835b8ba6013abe8614796c',runtime_granted),
   ('public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb)','jsonb',true,'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, pg_temp','e5e04134d7a44e13c18b094f83b707fad8d85b81b12d928b38a3dec16991d685',runtime_granted),
   ('strict_drawer_read.contract_digest()','text',false,'s','sql','search_path=pg_catalog, public, strict_drawer_read, pg_temp','4c4ff520a6b0bd420bb567f9a87610385692711ca8e7f015f5abcdd8e6c4fcce',false)
  ) x(sig,ret,definer,vol,lang,path,digest,granted)
  LEFT JOIN pg_proc p ON p.oid=to_regprocedure(x.sig)
  LEFT JOIN pg_language l ON l.oid=p.prolang
  WHERE p.oid IS NULL OR p.prorettype<>x.ret::regtype OR p.prosecdef<>x.definer OR p.provolatile::text<>x.vol
   OR l.lanname<>x.lang OR p.proconfig IS DISTINCT FROM ARRAY[x.path,'TimeZone=UTC','DateStyle=ISO, YMD']
   OR p.proowner<>(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
   OR p.proowner<>(SELECT relowner FROM pg_class WHERE oid='public.payments'::regclass)
   OR encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex')<>x.digest
   OR has_function_privilege('taukei_app',p.oid,'EXECUTE')<>x.granted
   OR EXISTS(SELECT FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE a.grantee<>p.proowner
      AND (NOT x.granted OR a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 ) AND strict_drawer_read.contract_digest()='a23c7986494109bf1c69773fb072cfe57a318ca0fb220b6078376d1a1cacf176'
 AND strict_drawer_read.prior_pins(false)
 AND (SELECT count(*) FROM strict_drawer_read.marker)=1
 AND EXISTS(SELECT FROM strict_drawer_read.marker WHERE site_id='bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic' AND merchant_id='merchant-bakaris-synthetic' AND stage='whole-shift-basis-read-c01-v1')
 AND (SELECT nspowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass) FROM pg_namespace WHERE nspname='strict_drawer_read')
 AND NOT has_schema_privilege('taukei_app','strict_drawer_read','USAGE,CREATE')
 AND NOT EXISTS(SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a WHERE n.nspname='strict_drawer_read' AND a.grantee<>n.nspowner)
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a WHERE c.relnamespace='strict_drawer_read'::regnamespace AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid CROSS JOIN LATERAL aclexplode(a.attacl) x WHERE c.relnamespace='strict_drawer_read'::regnamespace AND x.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE p.pronamespace='strict_drawer_read'::regnamespace AND a.grantee<>p.proowner)
$$;


DO $$ BEGIN
 IF strict_drawer_count.prior_pins(true) IS NOT TRUE THEN RAISE EXCEPTION 'Expected exact C01 functions and grants'; END IF;
END $$;
REVOKE ALL ON FUNCTION public.strict_drawer_read_ready(),public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;

CREATE FUNCTION strict_drawer_count.valid_body(b jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT strict_post.exact_keys(b,ARRAY['countId','shiftId','countedSen','observedRevision','expectedScope'])
 AND strict_post.valid_id(b->'countId',true) AND strict_post.valid_id(b->'shiftId',false)
 AND strict_post.valid_sen(b->'countedSen',0,2147483647)
 AND strict_post.exact_keys(b->'observedRevision',ARRAY['schemaVersion','ledgerCount','basisFingerprint'])
 AND (b->'observedRevision'->'schemaVersion')='1'::jsonb
 AND strict_post.valid_sen(b->'observedRevision'->'ledgerCount',0,2147483647)
 AND jsonb_typeof(b->'observedRevision'->'basisFingerprint')='string'
 AND b->'observedRevision'->>'basisFingerprint' ~ '^[a-f0-9]{64}$'
$$;
CREATE FUNCTION strict_drawer_count.revision(b jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT b->'observedRevision'||jsonb_build_object('basisFingerprint',
  encode(sha256(convert_to(jsonb_build_array('strict-drawer-basis-c01-v1',b)::text,'UTF8')),'hex'))
$$;
-- Exact append-only B2br permit-set fingerprint; no clock-order assumption.
CREATE FUNCTION strict_drawer_count.permit_set_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT encode(sha256(convert_to(jsonb_build_array('strict-drawer-count-permits-c02-v1',
  coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.tx::text),'[]'::jsonb))::text,'UTF8')),'hex') FROM strict_post.permits p
$$;
CREATE FUNCTION strict_drawer_count.receipt(c strict_drawer_count.counts) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_build_object('schemaVersion',1,'practice',true,'installationId',c.site_id,'merchantId',c.merchant_id,'outletId',c.outlet_id,
  'countId',c.count_id,'shiftId',c.shift_id,'scope',c.scope,'basis',c.basis,'observedRevision',c.revision,
  'priorPermitSetDigest',c.permit_set_digest,'expectedSen',c.expected_sen,'countedSen',c.counted_sen,'varianceSen',c.variance_sen,
  'decision',c.outcome,'decidedAt',c.decided_at,'drawerHold',true,'countAttemptEligible',false,
  'witnessAvailable',false,'closeAvailable',false,'cashAcceptanceAvailable',false,'settlementAvailable',false)
$$;
CREATE FUNCTION strict_drawer_count.valid_transition(t xid8) RETURNS boolean
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public,strict_post,strict_drawer_read,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_drawer_count.permits%ROWTYPE; c strict_drawer_count.counts%ROWTYPE; b jsonb;
BEGIN
 SELECT * INTO p FROM strict_drawer_count.permits WHERE tx=t;
 IF NOT FOUND OR strict_drawer_count.valid_body(p.body) IS NOT TRUE THEN RETURN false; END IF;
 SELECT * INTO c FROM strict_drawer_count.counts WHERE tx=t;
 IF NOT FOUND THEN RETURN false; END IF;
 IF (c.site_id,c.merchant_id,c.outlet_id,c.scope,c.body) IS DISTINCT FROM (p.site_id,p.merchant_id,p.outlet_id,p.scope,p.body)
 OR c.count_id::text IS DISTINCT FROM p.body->>'countId' OR c.shift_id IS DISTINCT FROM p.body->>'shiftId'
 OR c.counted_sen IS DISTINCT FROM (p.body->>'countedSen')::int
 OR c.scope IS DISTINCT FROM c.body->'expectedScope'
 OR c.site_id IS DISTINCT FROM c.scope->>'installationId' OR c.outlet_id IS DISTINCT FROM c.scope->>'outletId'
 OR c.revision IS DISTINCT FROM c.body->'observedRevision'
 OR c.decided_at<p.authorized_at OR extract(epoch FROM c.decided_at)>=p.bearer_exp
 OR EXISTS(SELECT FROM strict_post.permits x WHERE x.tx=t)
 OR EXISTS(SELECT FROM strict_post.active_claims a WHERE a.site_id=c.site_id AND a.outlet_id=c.outlet_id)
 OR EXISTS(SELECT FROM strict_post.identities i WHERE i.site_id=c.site_id AND i.canonical=c.count_id::text)
 OR c.permit_set_digest IS DISTINCT FROM strict_drawer_count.permit_set_digest()
 THEN RETURN false; END IF;
 b:=strict_drawer_read.basis(c.site_id,c.merchant_id,c.outlet_id,c.shift_id);
 RETURN c.basis IS NOT DISTINCT FROM b AND c.revision IS NOT DISTINCT FROM strict_drawer_count.revision(b)
 AND c.expected_sen IS NOT DISTINCT FROM (b->>'expectedSen')::int
 AND c.receipt IS NOT DISTINCT FROM strict_drawer_count.receipt(c);
END $$;
CREATE FUNCTION strict_drawer_count.valid_state() RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT (SELECT count(*) FROM strict_drawer_count.permits)=(SELECT count(*) FROM strict_drawer_count.counts)
 AND NOT EXISTS(SELECT FROM strict_drawer_count.permits p WHERE strict_drawer_count.valid_transition(p.tx) IS NOT TRUE)
$$;

-- Authentication after the shared outlet gate; this also checks actual signed
-- expiration and live staff/device rows. Readiness is historical, not a replay of auth.
CREATE FUNCTION strict_drawer_count.authorize(site text,actor text,ver int,pin text,exp bigint,scope jsonb,sid text,manager_only boolean)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_post,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb; sh public.shifts%ROWTYPE;
BEGIN
 ctx:=strict_post.auth(site,'pos.bakaris-synthetic.test',actor,ver,pin,exp);
 IF ctx->>'merchantId' IS DISTINCT FROM 'merchant-bakaris-synthetic' OR ctx->>'outletId' IS DISTINCT FROM 'outlet-bakaris-synthetic'
 OR strict_post.new_scope(ctx,pin) IS DISTINCT FROM scope
 OR (manager_only AND ctx->>'role' IS DISTINCT FROM 'manager')
 OR (NOT manager_only AND coalesce(ctx->>'role','') NOT IN ('manager','owner'))
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 SELECT * INTO sh FROM public.shifts WHERE id=sid AND outlet_id=ctx->>'outletId' AND closed_at IS NULL AND staff_id<>actor FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 PERFORM strict_post.check_expiry(exp);
 RETURN ctx;
END $$;
CREATE FUNCTION strict_drawer_count.guard_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_post,strict_drawer_read,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_drawer_count.permits%ROWTYPE; b jsonb; ctx jsonb; t xid8:=pg_current_xact_id();
BEGIN
 IF current_setting('transaction_isolation')<>'read committed' OR NEW.tx<>t THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
 LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
 IF EXISTS(SELECT FROM public.retired_idempotency_keys) OR EXISTS(SELECT FROM strict_post.permits WHERE tx=t)
 OR EXISTS(SELECT FROM strict_drawer_count.counts) OR EXISTS(SELECT FROM strict_post.active_claims)
 THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
 IF TG_TABLE_NAME='permits' THEN
  p:=NEW;
  IF public.strict_drawer_count_ready() IS NULL OR p.site_id<>'bakaris-synthetic' OR p.merchant_id<>'merchant-bakaris-synthetic'
   OR p.outlet_id<>'outlet-bakaris-synthetic' OR strict_drawer_count.valid_body(p.body) IS NOT TRUE
   OR p.scope IS DISTINCT FROM p.body->'expectedScope'
   OR p.authorized_at>clock_timestamp() OR extract(epoch FROM p.authorized_at)>=p.bearer_exp
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 ELSE
  SELECT * INTO p FROM strict_drawer_count.permits WHERE tx=t;
  IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 END IF;
 ctx:=strict_drawer_count.authorize(p.site_id,p.scope->>'staffId',(p.scope->>'sessionVersion')::int,p.scope->>'deviceFingerprint',p.bearer_exp,p.scope,p.body->>'shiftId',true);
 IF EXISTS(SELECT FROM strict_post.identities WHERE site_id=p.site_id AND canonical=p.body->>'countId') THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
 b:=strict_drawer_read.basis(p.site_id,p.merchant_id,p.outlet_id,p.body->>'shiftId');
 IF strict_drawer_count.revision(b) IS DISTINCT FROM p.body->'observedRevision' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 IF TG_TABLE_NAME='counts' THEN
  IF (NEW.site_id,NEW.merchant_id,NEW.outlet_id,NEW.scope,NEW.body) IS DISTINCT FROM (p.site_id,p.merchant_id,p.outlet_id,p.scope,p.body)
   OR NEW.count_id::text IS DISTINCT FROM p.body->>'countId' OR NEW.shift_id IS DISTINCT FROM p.body->>'shiftId'
   OR NEW.counted_sen IS DISTINCT FROM (p.body->>'countedSen')::int
   OR NEW.revision IS DISTINCT FROM p.body->'observedRevision' OR NEW.basis IS DISTINCT FROM b
   OR NEW.expected_sen IS DISTINCT FROM (b->>'expectedSen')::int
   OR NEW.permit_set_digest IS DISTINCT FROM strict_drawer_count.permit_set_digest()
   OR NEW.decided_at<p.authorized_at OR NEW.decided_at>clock_timestamp() OR extract(epoch FROM NEW.decided_at)>=p.bearer_exp
   OR NEW.receipt IS DISTINCT FROM strict_drawer_count.receipt(NEW)
  THEN RAISE EXCEPTION 'STRICT_DRAWER_COUNT_INTEGRITY'; END IF;
 END IF;
 PERFORM strict_post.check_expiry(p.bearer_exp);
 RETURN NEW;
END $$;
CREATE FUNCTION strict_drawer_count.guard_commit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_post,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_drawer_count.permits%ROWTYPE; t xid8:=pg_current_xact_id(); ctx jsonb;
BEGIN
 SELECT * INTO p FROM strict_drawer_count.permits WHERE tx=t;
 IF NOT FOUND OR strict_drawer_count.valid_state() IS NOT TRUE OR public.strict_drawer_count_ready() IS NULL THEN
  RAISE EXCEPTION 'STRICT_DRAWER_COUNT_INTEGRITY';
 END IF;
 ctx:=strict_drawer_count.authorize(p.site_id,p.scope->>'staffId',(p.scope->>'sessionVersion')::int,p.scope->>'deviceFingerprint',p.bearer_exp,p.scope,p.body->>'shiftId',true);
 PERFORM strict_post.check_expiry(p.bearer_exp);
 RETURN NULL;
END $$;
DO $$ DECLARE tbl regclass;
BEGIN
 FOREACH tbl IN ARRAY ARRAY['strict_drawer_count.permits','strict_drawer_count.counts']::regclass[] LOOP
  EXECUTE format('CREATE TRIGGER count_insert BEFORE INSERT ON %s FOR EACH ROW EXECUTE FUNCTION strict_drawer_count.guard_insert()',tbl);
  EXECUTE format('CREATE TRIGGER count_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON %s FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping()',tbl);
  EXECUTE format('CREATE CONSTRAINT TRIGGER count_commit AFTER INSERT ON %s DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION strict_drawer_count.guard_commit()',tbl);
 END LOOP;
END $$;

CREATE FUNCTION strict_drawer_count.contract_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='strict_drawer_count'::regnamespace),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='strict_drawer_count'::regnamespace AND c.relkind='r'),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid WHERE c.relnamespace='strict_drawer_count'::regnamespace),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname,i.indexrelid::regclass::text)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid WHERE c.relnamespace='strict_drawer_count'::regnamespace),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,t.tgdeferrable,t.tginitdeferred,pg_get_triggerdef(t.oid)) ORDER BY c.relname,t.tgname)
   FROM pg_class c JOIN pg_trigger t ON t.tgrelid=c.oid AND NOT t.tgisinternal WHERE c.relnamespace='strict_drawer_count'::regnamespace),
 'functions',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),p.prorettype::regtype::text,
   p.prosecdef,p.provolatile,l.lanname,p.proconfig,p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang WHERE p.pronamespace='strict_drawer_count'::regnamespace)
)::text,'UTF8')),'hex')
$$;

CREATE FUNCTION public.strict_drawer_count_ready() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,strict_drawer_read,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT CASE WHEN
 strict_drawer_count.contract_digest()='a33ba352fa3c672d714fc17fe96690925b91d4fc379b793ab0f0c3494cf03f68'
 AND strict_drawer_count.prior_pins(false)
 AND (SELECT nspowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    FROM pg_namespace WHERE nspname='strict_drawer_count')
 AND NOT has_schema_privilege('taukei_app','strict_drawer_count','USAGE,CREATE')
 AND NOT EXISTS(SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
   WHERE n.nspname='strict_drawer_count' AND a.grantee<>n.nspowner)
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace='strict_drawer_count'::regnamespace AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
   CROSS JOIN LATERAL aclexplode(a.attacl) x WHERE c.relnamespace='strict_drawer_count'::regnamespace AND x.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.pronamespace='strict_drawer_count'::regnamespace AND a.grantee<>p.proowner)
 AND (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.strict_drawer_count_ready()'),
    to_regprocedure('public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb)'))
    AND p.proconfig=ARRAY['search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, pg_temp','TimeZone=UTC','DateStyle=ISO, YMD']
    AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=2
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_drawer_count_ready()'),
      to_regprocedure('public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 AND (SELECT count(*) FROM pg_proc p WHERE p.pronamespace NOT IN ('pg_catalog'::regnamespace,'information_schema'::regnamespace)
   AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=5
 AND (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.synthetic_site_ready()'),
     to_regprocedure('public.api_installation_ready(text,text[])'),to_regprocedure('public.api_authorize_bearer(text,text,text,integer,timestamptz)'),
     to_regprocedure('public.strict_drawer_count_ready()'),to_regprocedure('public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb)'))
     AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=5
 AND (SELECT count(*) FROM strict_drawer_count.marker)=1
 AND EXISTS(SELECT FROM strict_drawer_count.marker WHERE site_id='bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic'
   AND merchant_id='merchant-bakaris-synthetic' AND stage='immutable-count-c02-v1')
 AND strict_drawer_count.valid_state()
 THEN public.strict_post_ready() ELSE NULL END
$$;

CREATE FUNCTION public.strict_drawer_count_command(site text,hostname text,actor text,ver integer,pin text,bearer_exp bigint,op text,args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,strict_drawer_read,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb; sc jsonb; merchant text; outlet text; sid text; b jsonb; rev jsonb; result jsonb; pending boolean; held boolean;
 c strict_drawer_count.counts%ROWTYPE; p strict_drawer_count.permits%ROWTYPE; old_digest text;
BEGIN
 PERFORM strict_post.check_expiry(bearer_exp);
 IF current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
 OR site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
 OR op IS NULL OR op NOT IN ('scope','catalog','opening-scope','opening','opening-lookup','opening-reconcile','quote','prepare','lookup','settle','drawer-read','drawer-count','drawer-count-lookup')
 OR public.strict_drawer_count_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
 IF public.strict_drawer_count_ready() IS NULL OR EXISTS(SELECT FROM public.retired_idempotency_keys)
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 SELECT * INTO c FROM strict_drawer_count.counts WHERE site_id=site AND outlet_id='outlet-bakaris-synthetic';
 held:=FOUND;
 IF op NOT IN ('drawer-read','drawer-count','drawer-count-lookup') THEN
  -- The unchanged B2br dispatcher owns exact typed historical checks. Never
  -- delegate a possibly new transition once the count freezes this outlet.
  IF held THEN
   old_digest:=c.permit_set_digest;
   IF op IN ('opening','opening-reconcile') AND NOT EXISTS(SELECT FROM strict_post.openings o WHERE o.site_id=site AND o.intent_id::text=args->>'intentId')
    OR op='quote' AND NOT EXISTS(SELECT FROM strict_post.quotes q WHERE q.site_id=site AND q.request_id::text=args->>'requestId')
    OR op IN ('prepare','settle') AND NOT EXISTS(SELECT FROM strict_post.ledger l WHERE l.site_id=site AND l.intent_id::text=args->>'intentId')
   THEN
    -- Even refusal is current authenticated; no existence oracle on foreign scope.
    ctx:=strict_post.auth(site,hostname,actor,ver,pin,bearer_exp);
    IF ctx->>'role' IS DISTINCT FROM 'cashier' OR strict_post.new_scope(ctx,pin) IS DISTINCT FROM args->'expectedScope'
    THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    RAISE EXCEPTION 'DRAWER_HOLD';
   END IF;
  END IF;
  result:=public.strict_post_command(site,hostname,actor,ver,pin,bearer_exp,op,args);
  IF held THEN
   IF old_digest IS DISTINCT FROM strict_drawer_count.permit_set_digest() THEN RAISE EXCEPTION 'STRICT_DRAWER_COUNT_INTEGRITY'; END IF;
   IF op='quote' THEN result:=result||jsonb_build_object('hold',true,'drawerHold',true,'cashAcceptanceAvailable',false,'settlementAvailable',false); END IF;
   IF op='opening-scope' THEN result:=result||jsonb_build_object('openingEvidenceEligible',false,'drawerHold',true); END IF;
   -- Immutable committed receipt and opening replays remain unchanged.
  END IF;
  PERFORM strict_post.check_expiry(bearer_exp);
  IF public.strict_drawer_count_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  RETURN result;
 END IF;
 LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
 IF public.strict_drawer_count_ready() IS NULL OR EXISTS(SELECT FROM public.retired_idempotency_keys) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 IF op='drawer-read' THEN
  IF NOT strict_post.exact_keys(args,ARRAY['shiftId','expectedScope']) OR NOT strict_post.valid_id(args->'shiftId',false)
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 ELSE
  IF strict_drawer_count.valid_body(args) IS NOT TRUE THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 END IF;
 sid:=args->>'shiftId'; sc:=args->'expectedScope';
 ctx:=strict_drawer_count.authorize(site,actor,ver,pin,bearer_exp,sc,sid,op<>'drawer-read');
 merchant:=ctx->>'merchantId'; outlet:=ctx->>'outletId';
 -- Current exact matching authority is required for both historical lookup and
 -- replay. The stored receipt is returned before consulting current revision.
 IF op<>'drawer-read' AND held THEN
  IF c.scope IS DISTINCT FROM sc THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  IF c.count_id::text IS DISTINCT FROM args->>'countId' OR c.body IS DISTINCT FROM args THEN
   RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
  PERFORM strict_post.check_expiry(bearer_exp);
  RETURN c.receipt;
 END IF;
 IF op='drawer-count-lookup' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 b:=strict_drawer_read.basis(site,merchant,outlet,sid);
 rev:=strict_drawer_count.revision(b);
 pending:=EXISTS(SELECT FROM strict_post.active_claims a WHERE a.site_id=site AND a.outlet_id=outlet);
 IF op='drawer-read' THEN
  ctx:=strict_drawer_count.authorize(site,actor,ver,pin,bearer_exp,sc,sid,false);
  RETURN jsonb_build_object('schemaVersion',1,'installationId',site,'merchantId',merchant,'outletId',outlet,'shiftId',sid,
   'openingSen',b->'openingSen','cashSalesSen',b->'cashSalesSen','movementSen',0,'expectedSen',b->'expectedSen',
   'basis',b,'basisFingerprint',rev->'basisFingerprint','observedRevision',rev,'unresolved',pending,'basisComplete',NOT pending,
   'provisional',true,'practice',true,'drawerHold',held,'countDecision',CASE WHEN held THEN c.outcome ELSE NULL END,
   'countAvailable',false,'countAttemptEligible',NOT held AND NOT pending AND ctx->>'role'='manager',
   'witnessAvailable',false,'closeAvailable',false,'cashAcceptanceAvailable',false,'settlementAvailable',false);
 END IF;
 IF pending OR EXISTS(SELECT FROM strict_post.permits x WHERE x.tx=pg_current_xact_id_if_assigned())
 THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
 IF rev IS DISTINCT FROM args->'observedRevision' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 IF EXISTS(SELECT FROM strict_post.identities x WHERE x.site_id=site AND x.canonical=args->>'countId')
 THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
 ctx:=strict_drawer_count.authorize(site,actor,ver,pin,bearer_exp,sc,sid,true);
 p:=ROW(pg_current_xact_id(),site,merchant,outlet,sc,args,bearer_exp,clock_timestamp())::strict_drawer_count.permits;
 INSERT INTO strict_drawer_count.permits SELECT p.*;
 c.tx:=p.tx; c.site_id:=site; c.merchant_id:=merchant; c.outlet_id:=outlet; c.count_id:=(args->>'countId')::uuid;
 c.shift_id:=sid; c.scope:=sc; c.body:=args; c.basis:=b; c.revision:=rev; c.permit_set_digest:=strict_drawer_count.permit_set_digest();
 c.expected_sen:=(b->>'expectedSen')::int; c.counted_sen:=(args->>'countedSen')::int;
 c.variance_sen:=c.counted_sen::bigint-c.expected_sen::bigint;
 c.outcome:=CASE WHEN c.variance_sen=0 THEN 'BALANCED_PENDING_WITNESS' ELSE 'VARIANCE_HOLD' END; c.decided_at:=clock_timestamp();
 c.receipt:=strict_drawer_count.receipt(c);
 INSERT INTO strict_drawer_count.counts SELECT c.*;
 IF strict_drawer_count.valid_transition(p.tx) IS NOT TRUE THEN RAISE EXCEPTION 'STRICT_DRAWER_COUNT_INTEGRITY'; END IF;
 PERFORM strict_post.check_expiry(bearer_exp);
 RETURN c.receipt;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA strict_drawer_count FROM PUBLIC,taukei_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA strict_drawer_count FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_drawer_count_ready(),public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION public.strict_drawer_count_ready(),public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb) TO taukei_app;
COMMIT;
