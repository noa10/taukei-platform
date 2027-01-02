-- C03 witness-only overlay on one newly seeded, stopped disposable C02 fixture.
-- Scratch provenance is established by the isolated harness, not by SQL shape
-- alone. No generic populated migration or claim against a trusted DBA.
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF to_regnamespace('strict_drawer_witness') IS NOT NULL OR to_regprocedure('public.strict_drawer_witness_ready()') IS NOT NULL
 OR to_regprocedure('public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb)') IS NOT NULL
 OR to_regnamespace('strict_drawer_count') IS NULL OR to_regprocedure('public.strict_drawer_count_ready()') IS NULL
 THEN RAISE EXCEPTION 'Expected newly seeded stopped C02 fixture for C03'; END IF;
 IF public.strict_drawer_count_ready() IS NULL OR strict_drawer_count.valid_state() IS NOT TRUE
 OR (SELECT count(*) FROM strict_drawer_count.counts)<>1 OR (SELECT count(*) FROM strict_drawer_count.permits)<>1
 OR (SELECT count(*) FROM public.shifts WHERE closed_at IS NULL)<>1
 OR EXISTS(SELECT FROM strict_post.active_claims) OR EXISTS(SELECT FROM public.retired_idempotency_keys)
 THEN RAISE EXCEPTION 'Expected one frozen count on newly seeded stopped C02 fixture for C03'; END IF;
END $$;
CREATE SCHEMA strict_drawer_witness;
REVOKE ALL ON SCHEMA strict_drawer_witness FROM PUBLIC,taukei_app;

CREATE FUNCTION strict_drawer_witness.proposal(c strict_drawer_count.counts) RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_drawer_count,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT encode(sha256(convert_to(jsonb_build_array('strict-drawer-witness-c03-v1',to_jsonb(c),
   (SELECT to_jsonb(p) FROM strict_drawer_count.permits p WHERE p.tx=c.tx))::text,'UTF8')),'hex')
$$;
CREATE TABLE strict_drawer_witness.marker (
 site_id text PRIMARY KEY REFERENCES strict_drawer_count.marker(site_id),
 merchant_id text NOT NULL REFERENCES public.merchants(id), outlet_id text NOT NULL,
 count_id uuid NOT NULL, shift_id text NOT NULL REFERENCES public.shifts(id),
 proposal_fingerprint text NOT NULL CHECK(proposal_fingerprint ~ '^[a-f0-9]{64}$'),
 revision jsonb NOT NULL, prior_permit_set_digest text NOT NULL CHECK(prior_permit_set_digest ~ '^[a-f0-9]{64}$'),
 stage text NOT NULL CHECK(stage='balanced-witness-c03-v1'),
 FOREIGN KEY(site_id,count_id) REFERENCES strict_drawer_count.counts(site_id,count_id),
 FOREIGN KEY(outlet_id,merchant_id) REFERENCES public.outlets(id,merchant_id),
 CHECK(site_id='bakaris-synthetic' AND merchant_id='merchant-bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic')
);
INSERT INTO strict_drawer_witness.marker
SELECT c.site_id,c.merchant_id,c.outlet_id,c.count_id,c.shift_id,strict_drawer_witness.proposal(c),c.revision,c.permit_set_digest,'balanced-witness-c03-v1'
FROM strict_drawer_count.counts c;
CREATE TRIGGER marker_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_drawer_witness.marker
 FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();

CREATE TABLE strict_drawer_witness.permits (
 tx xid8 PRIMARY KEY, site_id text NOT NULL REFERENCES strict_drawer_witness.marker(site_id),
 merchant_id text NOT NULL REFERENCES public.merchants(id), outlet_id text NOT NULL,
 count_id uuid NOT NULL, scope jsonb NOT NULL, body jsonb NOT NULL,
 proposal_fingerprint text NOT NULL CHECK(proposal_fingerprint ~ '^[a-f0-9]{64}$'),
 bearer_exp bigint NOT NULL CHECK(bearer_exp BETWEEN 1 AND 9007199254740991),
 authorized_at timestamptz NOT NULL,
 FOREIGN KEY(site_id,count_id) REFERENCES strict_drawer_count.counts(site_id,count_id),
 FOREIGN KEY(outlet_id,merchant_id) REFERENCES public.outlets(id,merchant_id)
);
CREATE TABLE strict_drawer_witness.attestations (
 tx xid8 NOT NULL UNIQUE REFERENCES strict_drawer_witness.permits(tx),
 site_id text NOT NULL REFERENCES strict_drawer_witness.marker(site_id),
 merchant_id text NOT NULL REFERENCES public.merchants(id), outlet_id text NOT NULL,
 witness_id uuid NOT NULL, count_id uuid NOT NULL, shift_id text NOT NULL REFERENCES public.shifts(id),
 scope jsonb NOT NULL, manager_scope jsonb NOT NULL, cashier_scope jsonb NOT NULL, body jsonb NOT NULL,
 proposal_fingerprint text NOT NULL CHECK(proposal_fingerprint ~ '^[a-f0-9]{64}$'),
 revision jsonb NOT NULL, prior_permit_set_digest text NOT NULL CHECK(prior_permit_set_digest ~ '^[a-f0-9]{64}$'),
 outcome text NOT NULL CHECK(outcome='BALANCED_WITNESSED'), decided_at timestamptz NOT NULL, receipt jsonb NOT NULL,
 PRIMARY KEY(site_id,witness_id), UNIQUE(site_id,outlet_id), UNIQUE(site_id,count_id),
 FOREIGN KEY(site_id,count_id) REFERENCES strict_drawer_count.counts(site_id,count_id),
 FOREIGN KEY(outlet_id,merchant_id) REFERENCES public.outlets(id,merchant_id)
);
CREATE FUNCTION strict_drawer_witness.prior_pins(runtime_granted boolean) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT NOT EXISTS(
  SELECT FROM (VALUES
   ('public.strict_drawer_count_ready()','text[]',true,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, pg_temp','165394d0a4bcc3c3eef43d928fa87a7afd1ef0c5aa0ab1d22494fe121a38c2e7',runtime_granted),
   ('public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb)','jsonb',true,'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, pg_temp','50654565fd227aabc6da317980d506afb5ecb9dc75ac4d1aa49e8b66a07ad0ac',runtime_granted),
   ('strict_drawer_count.contract_digest()','text',false,'s','sql','search_path=pg_catalog, public, strict_drawer_count, pg_temp','3d38daf7a9e90cafebf9b19cab9c37837c62177015ce3f59245f371710ad052d',false)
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
 ) AND strict_drawer_count.contract_digest()='06a64b3f95b0fac82d70cf093517a213cfe7edb872023525cc6e7091bcc94d9d'
 AND strict_drawer_count.prior_pins(false)
 AND (SELECT count(*) FROM strict_drawer_count.marker)=1
 AND EXISTS(SELECT FROM strict_drawer_count.marker WHERE site_id='bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic' AND merchant_id='merchant-bakaris-synthetic' AND stage='immutable-count-c02-v1')
 AND (SELECT nspowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass) FROM pg_namespace WHERE nspname='strict_drawer_count')
 AND NOT has_schema_privilege('taukei_app','strict_drawer_count','USAGE,CREATE')
 AND NOT EXISTS(SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a WHERE n.nspname='strict_drawer_count' AND a.grantee<>n.nspowner)
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a WHERE c.relnamespace='strict_drawer_count'::regnamespace AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid CROSS JOIN LATERAL aclexplode(a.attacl) x WHERE c.relnamespace='strict_drawer_count'::regnamespace AND x.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a WHERE p.pronamespace='strict_drawer_count'::regnamespace AND a.grantee<>p.proowner)
$$;



DO $$ BEGIN
 IF strict_drawer_witness.prior_pins(true) IS NOT TRUE THEN RAISE EXCEPTION 'Expected exact C02 functions and grants'; END IF;
END $$;
REVOKE ALL ON FUNCTION public.strict_drawer_count_ready(),public.strict_drawer_count_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;

CREATE FUNCTION strict_drawer_witness.valid_body(b jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT strict_post.exact_keys(b,ARRAY['witnessId','countId','shiftId','observedRevision','countProposalFingerprint','priorPermitSetDigest','expectedScope'])
 AND strict_post.valid_id(b->'witnessId',true) AND strict_post.valid_id(b->'countId',true) AND b->'witnessId'<>b->'countId'
 AND strict_post.valid_id(b->'shiftId',false)
 AND strict_post.exact_keys(b->'observedRevision',ARRAY['schemaVersion','ledgerCount','basisFingerprint'])
 AND (b->'observedRevision'->'schemaVersion')='1'::jsonb
 AND strict_post.valid_sen(b->'observedRevision'->'ledgerCount',0,2147483647)
 AND jsonb_typeof(b->'observedRevision'->'basisFingerprint')='string' AND b->'observedRevision'->>'basisFingerprint' ~ '^[a-f0-9]{64}$'
 AND jsonb_typeof(b->'countProposalFingerprint')='string' AND b->>'countProposalFingerprint' ~ '^[a-f0-9]{64}$'
 AND jsonb_typeof(b->'priorPermitSetDigest')='string' AND b->>'priorPermitSetDigest' ~ '^[a-f0-9]{64}$'
$$;
CREATE FUNCTION strict_drawer_witness.marker_matches() RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT (SELECT count(*) FROM strict_drawer_witness.marker)=1
 AND (SELECT count(*) FROM strict_drawer_count.counts)=1 AND (SELECT count(*) FROM strict_drawer_count.permits)=1
 AND EXISTS(SELECT FROM strict_drawer_witness.marker m JOIN strict_drawer_count.counts c USING(site_id,count_id)
 WHERE (m.merchant_id,m.outlet_id,m.shift_id,m.revision,m.prior_permit_set_digest)
       IS NOT DISTINCT FROM (c.merchant_id,c.outlet_id,c.shift_id,c.revision,c.permit_set_digest)
 AND m.proposal_fingerprint=strict_drawer_witness.proposal(c))
$$;
CREATE FUNCTION strict_drawer_witness.cashier_scope(c strict_drawer_count.counts) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT strict_post.opening_scope(o) FROM public.practice_opening_intents o
 WHERE o.site_id=c.site_id AND o.committed_shift_id=c.shift_id AND o.decision='COMMITTED' AND to_jsonb(o)=c.basis->'opening'
$$;
-- Historical separation is a frozen identity mapping, not current login.
CREATE FUNCTION strict_drawer_witness.separate(c strict_drawer_count.counts,owner_scope jsonb) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_catalog,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT (SELECT count(DISTINCT a.staff_id)=3 AND count(DISTINCT a.fingerprint)=3 FROM strict_catalog.actor_devices a
 JOIN (VALUES ('owner',owner_scope),('manager',c.scope),('cashier',strict_drawer_witness.cashier_scope(c))) x(role,s)
 ON a.role=x.role AND a.staff_id=x.s->>'staffId' AND a.fingerprint=x.s->>'deviceFingerprint'
 AND a.site_id=x.s->>'installationId' AND a.outlet_id=x.s->>'outletId'
 WHERE a.site_id=c.site_id AND a.outlet_id=c.outlet_id)
$$;
-- Manager continuity is current DB authorization of the recorded identity and
-- mapped device. No historical manager bearer is replayed or fabricated.
CREATE FUNCTION strict_drawer_witness.manager_current(c strict_drawer_count.counts) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_catalog,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb; pin text:=c.scope->>'deviceFingerprint';
BEGIN
 ctx:=public.taukei_auth_context(c.site_id,'pos.bakaris-synthetic.test',c.scope->>'staffId',(c.scope->>'sessionVersion')::int,NULL,clock_timestamp());
 IF ctx->>'role' IS DISTINCT FROM 'manager' OR ctx->>'merchantId' IS DISTINCT FROM c.merchant_id
 OR strict_post.new_scope(ctx,pin) IS DISTINCT FROM c.scope THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM FROM strict_catalog.actor_devices a JOIN public.station_devices d USING(site_id,fingerprint)
 WHERE a.site_id=c.site_id AND a.outlet_id=c.outlet_id AND a.staff_id=c.scope->>'staffId' AND a.role='manager'
 AND a.fingerprint=pin AND d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL
 AND d.enrolled_by=d.authorized_owner AND NOT d.revoked FOR SHARE OF d;
 IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
END $$;
CREATE FUNCTION strict_drawer_witness.authorize_owner(c strict_drawer_count.counts,scope jsonb,exp bigint) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,strict_post,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb;
BEGIN
 ctx:=strict_drawer_count.authorize(c.site_id,scope->>'staffId',(scope->>'sessionVersion')::int,scope->>'deviceFingerprint',exp,scope,c.shift_id,false);
 IF ctx->>'role' IS DISTINCT FROM 'owner' OR strict_drawer_witness.separate(c,scope) IS NOT TRUE
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM strict_post.check_expiry(exp);
END $$;
CREATE FUNCTION strict_drawer_witness.exact_count(c strict_drawer_count.counts,b jsonb) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT c.count_id::text=b->>'countId' AND c.shift_id=b->>'shiftId'
 AND c.revision=b->'observedRevision' AND c.permit_set_digest=b->>'priorPermitSetDigest'
 AND strict_drawer_witness.proposal(c)=b->>'countProposalFingerprint'
$$;
CREATE FUNCTION strict_drawer_witness.receipt(a strict_drawer_witness.attestations) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_build_object('schemaVersion',1,'practice',true,'installationId',a.site_id,'merchantId',a.merchant_id,'outletId',a.outlet_id,
  'witnessId',a.witness_id,'countId',a.count_id,'shiftId',a.shift_id,'scope',a.scope,'managerScope',a.manager_scope,'cashierScope',a.cashier_scope,
  'countProposalFingerprint',a.proposal_fingerprint,'observedRevision',a.revision,'priorPermitSetDigest',a.prior_permit_set_digest,
  'countEvidence',(SELECT c.receipt FROM strict_drawer_count.counts c WHERE c.site_id=a.site_id AND c.count_id=a.count_id),
  'decision',a.outcome,'decidedAt',a.decided_at,'drawerHold',true,'witnessAttemptEligible',false,'witnessAvailable',false,
  'closeAvailable',false,'releaseAvailable',false,'cashAcceptanceAvailable',false,'settlementAvailable',false)
$$;
CREATE FUNCTION strict_drawer_witness.valid_transition(t xid8) RETURNS boolean
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public,strict_post,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_drawer_witness.permits%ROWTYPE; a strict_drawer_witness.attestations%ROWTYPE; c strict_drawer_count.counts%ROWTYPE;
BEGIN
 SELECT * INTO p FROM strict_drawer_witness.permits WHERE tx=t;
 IF NOT FOUND OR strict_drawer_witness.valid_body(p.body) IS NOT TRUE THEN RETURN false; END IF;
 SELECT * INTO a FROM strict_drawer_witness.attestations WHERE tx=t;
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT * INTO c FROM strict_drawer_count.counts WHERE site_id=p.site_id AND count_id=p.count_id;
 IF NOT FOUND OR c.outcome<>'BALANCED_PENDING_WITNESS' OR c.variance_sen<>0
 OR strict_drawer_witness.exact_count(c,p.body) IS NOT TRUE
 OR (a.site_id,a.merchant_id,a.outlet_id,a.count_id,a.scope,a.body,a.proposal_fingerprint)
    IS DISTINCT FROM (p.site_id,p.merchant_id,p.outlet_id,p.count_id,p.scope,p.body,p.proposal_fingerprint)
 OR (a.merchant_id,a.outlet_id,a.shift_id,a.manager_scope,a.cashier_scope,a.revision,a.prior_permit_set_digest)
    IS DISTINCT FROM (c.merchant_id,c.outlet_id,c.shift_id,c.scope,strict_drawer_witness.cashier_scope(c),c.revision,c.permit_set_digest)
 OR a.scope IS DISTINCT FROM a.body->'expectedScope' OR a.witness_id::text IS DISTINCT FROM a.body->>'witnessId'
 OR a.proposal_fingerprint IS DISTINCT FROM strict_drawer_witness.proposal(c)
 OR a.decided_at<p.authorized_at OR extract(epoch FROM a.decided_at)>=p.bearer_exp OR a.decided_at<c.decided_at
 OR strict_drawer_witness.separate(c,a.scope) IS NOT TRUE
 OR EXISTS(SELECT FROM strict_post.identities i WHERE i.site_id=c.site_id AND i.canonical=a.witness_id::text)
 OR EXISTS(SELECT FROM strict_post.permits WHERE tx=t) OR EXISTS(SELECT FROM strict_drawer_count.permits WHERE tx=t)
 OR a.receipt IS DISTINCT FROM strict_drawer_witness.receipt(a)
 THEN RETURN false; END IF;
 RETURN true;
END $$;
CREATE FUNCTION strict_drawer_witness.valid_state() RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT strict_drawer_witness.marker_matches()
 AND (SELECT count(*) FROM strict_drawer_witness.permits)=(SELECT count(*) FROM strict_drawer_witness.attestations)
 AND NOT EXISTS(SELECT FROM strict_drawer_witness.permits p WHERE strict_drawer_witness.valid_transition(p.tx) IS NOT TRUE)
$$;
CREATE FUNCTION strict_drawer_witness.guard_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_post,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_drawer_witness.permits%ROWTYPE; c strict_drawer_count.counts%ROWTYPE; t xid8:=pg_current_xact_id();
BEGIN
 IF current_setting('transaction_isolation')<>'read committed' OR NEW.tx<>t THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
 LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
 IF EXISTS(SELECT FROM public.retired_idempotency_keys) OR EXISTS(SELECT FROM strict_post.permits WHERE tx=t)
 OR EXISTS(SELECT FROM strict_drawer_count.permits WHERE tx=t) OR EXISTS(SELECT FROM strict_drawer_witness.attestations)
 OR EXISTS(SELECT FROM strict_post.active_claims) THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
 IF TG_TABLE_NAME='permits' THEN
  p:=NEW;
  IF public.strict_drawer_witness_ready() IS NULL OR strict_drawer_witness.valid_body(p.body) IS NOT TRUE
   OR p.scope IS DISTINCT FROM p.body->'expectedScope' OR p.authorized_at>clock_timestamp() OR extract(epoch FROM p.authorized_at)>=p.bearer_exp
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 ELSE
  SELECT * INTO p FROM strict_drawer_witness.permits WHERE tx=t;
  IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 END IF;
 SELECT * INTO c FROM strict_drawer_count.counts WHERE site_id=p.site_id AND count_id=p.count_id;
 IF NOT FOUND OR c.outcome<>'BALANCED_PENDING_WITNESS' OR c.variance_sen<>0 THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
 IF strict_drawer_count.valid_state() IS NOT TRUE OR strict_drawer_witness.marker_matches() IS NOT TRUE
 OR (c.merchant_id,c.outlet_id) IS DISTINCT FROM (p.merchant_id,p.outlet_id)
 OR strict_drawer_witness.exact_count(c,p.body) IS NOT TRUE OR p.proposal_fingerprint IS DISTINCT FROM strict_drawer_witness.proposal(c)
 THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 IF EXISTS(SELECT FROM strict_post.identities WHERE site_id=p.site_id AND canonical=p.body->>'witnessId') THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
 PERFORM strict_drawer_witness.authorize_owner(c,p.scope,p.bearer_exp);
 PERFORM strict_drawer_witness.manager_current(c);
 IF TG_TABLE_NAME='attestations' THEN
  IF (NEW.site_id,NEW.merchant_id,NEW.outlet_id,NEW.count_id,NEW.scope,NEW.body,NEW.proposal_fingerprint)
      IS DISTINCT FROM (p.site_id,p.merchant_id,p.outlet_id,p.count_id,p.scope,p.body,p.proposal_fingerprint)
   OR (NEW.shift_id,NEW.manager_scope,NEW.cashier_scope,NEW.revision,NEW.prior_permit_set_digest)
      IS DISTINCT FROM (c.shift_id,c.scope,strict_drawer_witness.cashier_scope(c),c.revision,c.permit_set_digest)
   OR NEW.witness_id::text IS DISTINCT FROM p.body->>'witnessId'
   OR NEW.decided_at<p.authorized_at OR NEW.decided_at>clock_timestamp() OR extract(epoch FROM NEW.decided_at)>=p.bearer_exp
   OR NEW.receipt IS DISTINCT FROM strict_drawer_witness.receipt(NEW)
  THEN RAISE EXCEPTION 'STRICT_DRAWER_WITNESS_INTEGRITY'; END IF;
 END IF;
 PERFORM strict_post.check_expiry(p.bearer_exp);
 RETURN NEW;
END $$;
CREATE FUNCTION strict_drawer_witness.guard_commit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,strict_post,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_drawer_witness.permits%ROWTYPE; c strict_drawer_count.counts%ROWTYPE; t xid8:=pg_current_xact_id();
BEGIN
 SELECT * INTO p FROM strict_drawer_witness.permits WHERE tx=t;
 IF NOT FOUND OR strict_drawer_witness.valid_state() IS NOT TRUE OR public.strict_drawer_witness_ready() IS NULL
 THEN RAISE EXCEPTION 'STRICT_DRAWER_WITNESS_INTEGRITY'; END IF;
 SELECT * INTO c FROM strict_drawer_count.counts WHERE site_id=p.site_id AND count_id=p.count_id;
 PERFORM strict_drawer_witness.authorize_owner(c,p.scope,p.bearer_exp);
 PERFORM strict_drawer_witness.manager_current(c);
 PERFORM strict_post.check_expiry(p.bearer_exp);
 RETURN NULL;
END $$;
DO $$ DECLARE tbl regclass;
BEGIN
 FOREACH tbl IN ARRAY ARRAY['strict_drawer_witness.permits','strict_drawer_witness.attestations']::regclass[] LOOP
  EXECUTE format('CREATE TRIGGER witness_insert BEFORE INSERT ON %s FOR EACH ROW EXECUTE FUNCTION strict_drawer_witness.guard_insert()',tbl);
  EXECUTE format('CREATE TRIGGER witness_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON %s FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping()',tbl);
  EXECUTE format('CREATE CONSTRAINT TRIGGER witness_commit AFTER INSERT ON %s DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION strict_drawer_witness.guard_commit()',tbl);
 END LOOP;
END $$;

CREATE FUNCTION strict_drawer_witness.contract_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='strict_drawer_witness'::regnamespace),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='strict_drawer_witness'::regnamespace AND c.relkind='r'),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid WHERE c.relnamespace='strict_drawer_witness'::regnamespace),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname,i.indexrelid::regclass::text)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid WHERE c.relnamespace='strict_drawer_witness'::regnamespace),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,t.tgdeferrable,t.tginitdeferred,pg_get_triggerdef(t.oid)) ORDER BY c.relname,t.tgname)
   FROM pg_class c JOIN pg_trigger t ON t.tgrelid=c.oid AND NOT t.tgisinternal WHERE c.relnamespace='strict_drawer_witness'::regnamespace),
 'functions',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),p.prorettype::regtype::text,
   p.prosecdef,p.provolatile,l.lanname,p.proconfig,p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang WHERE p.pronamespace='strict_drawer_witness'::regnamespace)
)::text,'UTF8')),'hex')
$$;

CREATE FUNCTION public.strict_drawer_witness_ready() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,strict_drawer_read,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT CASE WHEN
 strict_drawer_witness.contract_digest()='74a61c304c3dfe378be96dfb877c6226d66fb5bc35dc84a11545f04e4217d440'
 AND strict_drawer_witness.prior_pins(false)
 AND (SELECT nspowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    FROM pg_namespace WHERE nspname='strict_drawer_witness')
 AND NOT has_schema_privilege('taukei_app','strict_drawer_witness','USAGE,CREATE')
 AND NOT EXISTS(SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
   WHERE n.nspname='strict_drawer_witness' AND a.grantee<>n.nspowner)
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace='strict_drawer_witness'::regnamespace AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
   CROSS JOIN LATERAL aclexplode(a.attacl) x WHERE c.relnamespace='strict_drawer_witness'::regnamespace AND x.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.pronamespace='strict_drawer_witness'::regnamespace AND a.grantee<>p.proowner)
 AND (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.strict_drawer_witness_ready()'),
    to_regprocedure('public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb)'))
    AND p.proconfig=ARRAY['search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, strict_drawer_count, strict_drawer_witness, pg_temp','TimeZone=UTC','DateStyle=ISO, YMD']
    AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=2
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_drawer_witness_ready()'),
      to_regprocedure('public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 AND (SELECT count(*) FROM pg_proc p WHERE p.pronamespace NOT IN ('pg_catalog'::regnamespace,'information_schema'::regnamespace)
   AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=5
 AND (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.synthetic_site_ready()'),
     to_regprocedure('public.api_installation_ready(text,text[])'),to_regprocedure('public.api_authorize_bearer(text,text,text,integer,timestamptz)'),
     to_regprocedure('public.strict_drawer_witness_ready()'),to_regprocedure('public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb)'))
     AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=5
 AND (SELECT count(*) FROM strict_drawer_witness.marker)=1
 AND EXISTS(SELECT FROM strict_drawer_witness.marker WHERE site_id='bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic'
   AND merchant_id='merchant-bakaris-synthetic' AND stage='balanced-witness-c03-v1')
 AND strict_drawer_count.valid_state()
 AND strict_drawer_witness.valid_state()
 THEN public.strict_post_ready() ELSE NULL END
$$;

CREATE FUNCTION public.strict_drawer_witness_command(site text,hostname text,actor text,ver integer,pin text,bearer_exp bigint,op text,args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,strict_drawer_read,strict_drawer_count,strict_drawer_witness,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb; sc jsonb; c strict_drawer_count.counts%ROWTYPE; a strict_drawer_witness.attestations%ROWTYPE;
 p strict_drawer_witness.permits%ROWTYPE; result jsonb; witnessed boolean; eligible boolean:=false;
BEGIN
 PERFORM strict_post.check_expiry(bearer_exp);
 IF current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
 OR site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
 OR op IS NULL OR op NOT IN ('scope','opening-lookup','lookup','drawer-read','drawer-count-lookup','drawer-witness','drawer-witness-lookup')
 OR public.strict_drawer_witness_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
 IF public.strict_drawer_witness_ready() IS NULL OR EXISTS(SELECT FROM public.retired_idempotency_keys)
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 SELECT * INTO c FROM strict_drawer_count.counts WHERE site_id=site AND outlet_id='outlet-bakaris-synthetic';
 IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 IF op IN ('scope','opening-lookup','lookup') THEN
  -- These exact old routines cannot create a new opening, intent or sale.
  result:=public.strict_post_command(site,hostname,actor,ver,pin,bearer_exp,op,args);
  IF public.strict_drawer_witness_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  PERFORM strict_post.check_expiry(bearer_exp);
  RETURN result;
 END IF;
 LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
 IF public.strict_drawer_witness_ready() IS NULL OR EXISTS(SELECT FROM public.retired_idempotency_keys)
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 sc:=args->'expectedScope';
 IF op='drawer-read' THEN
  IF NOT strict_post.exact_keys(args,ARRAY['shiftId','expectedScope']) OR NOT strict_post.valid_id(args->'shiftId',false)
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 ELSIF op='drawer-count-lookup' THEN
  IF strict_drawer_count.valid_body(args) IS NOT TRUE THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 ELSE
  IF strict_drawer_witness.valid_body(args) IS NOT TRUE THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 END IF;
 IF c.shift_id IS DISTINCT FROM args->>'shiftId' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 ctx:=strict_drawer_count.authorize(site,actor,ver,pin,bearer_exp,sc,c.shift_id,op='drawer-count-lookup');
 IF op='drawer-count-lookup' THEN
  IF c.scope IS DISTINCT FROM sc OR c.body IS DISTINCT FROM args THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  RETURN c.receipt;
 END IF;
 SELECT * INTO a FROM strict_drawer_witness.attestations WHERE site_id=site AND count_id=c.count_id;
 witnessed:=FOUND;
 IF op='drawer-read' THEN
  IF NOT witnessed AND c.outcome='BALANCED_PENDING_WITNESS' AND ctx->>'role'='owner' AND strict_drawer_witness.separate(c,sc) THEN
   BEGIN
    PERFORM strict_drawer_witness.manager_current(c);
    eligible:=true;
   EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT IN ('SESSION_REVOKED','STAFF_FORBIDDEN') THEN RAISE; END IF;
    eligible:=false;
   END;
  END IF;
  PERFORM strict_post.check_expiry(bearer_exp);
  RETURN jsonb_build_object('schemaVersion',1,'practice',true,'installationId',site,'merchantId',c.merchant_id,'outletId',c.outlet_id,
   'shiftId',c.shift_id,'countId',c.count_id,'expectedSen',c.expected_sen,'countedSen',c.counted_sen,'varianceSen',c.variance_sen,
   'basis',c.basis,'observedRevision',c.revision,'priorPermitSetDigest',c.permit_set_digest,'countProposalFingerprint',strict_drawer_witness.proposal(c),
   'countEvidence',c.receipt,'countDecision',c.outcome,'witnessDecision',CASE WHEN witnessed THEN a.outcome ELSE NULL END,
   'drawerHold',true,'countAttemptEligible',false,'witnessAttemptEligible',eligible,'witnessAvailable',false,
   'closeAvailable',false,'releaseAvailable',false,'cashAcceptanceAvailable',false,'settlementAvailable',false);
 END IF;
 -- Exact current original owner scope before any historical replay. Later
 -- manager revocation does not change the historical witness receipt.
 PERFORM strict_drawer_witness.authorize_owner(c,sc,bearer_exp);
 IF strict_drawer_witness.exact_count(c,args) IS NOT TRUE THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 IF witnessed THEN
  IF a.scope IS DISTINCT FROM sc OR a.body IS DISTINCT FROM args THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
  PERFORM strict_post.check_expiry(bearer_exp);
  RETURN a.receipt;
 END IF;
 IF op='drawer-witness-lookup' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 IF c.outcome<>'BALANCED_PENDING_WITNESS' OR c.variance_sen<>0 OR EXISTS(SELECT FROM strict_post.active_claims)
 OR EXISTS(SELECT FROM strict_post.permits WHERE tx=pg_current_xact_id_if_assigned())
 OR EXISTS(SELECT FROM strict_drawer_count.permits WHERE tx=pg_current_xact_id_if_assigned())
 THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
 IF EXISTS(SELECT FROM strict_post.identities WHERE site_id=site AND canonical=args->>'witnessId') THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
 PERFORM strict_drawer_witness.manager_current(c);
 PERFORM strict_post.check_expiry(bearer_exp);
 p:=ROW(pg_current_xact_id(),site,c.merchant_id,c.outlet_id,c.count_id,sc,args,strict_drawer_witness.proposal(c),bearer_exp,clock_timestamp())::strict_drawer_witness.permits;
 INSERT INTO strict_drawer_witness.permits SELECT p.*;
 a.tx:=p.tx; a.site_id:=site; a.merchant_id:=c.merchant_id; a.outlet_id:=c.outlet_id; a.witness_id:=(args->>'witnessId')::uuid;
 a.count_id:=c.count_id; a.shift_id:=c.shift_id; a.scope:=sc; a.manager_scope:=c.scope; a.cashier_scope:=strict_drawer_witness.cashier_scope(c); a.body:=args;
 a.proposal_fingerprint:=p.proposal_fingerprint; a.revision:=c.revision; a.prior_permit_set_digest:=c.permit_set_digest;
 a.outcome:='BALANCED_WITNESSED'; a.decided_at:=clock_timestamp(); a.receipt:=strict_drawer_witness.receipt(a);
 INSERT INTO strict_drawer_witness.attestations SELECT a.*;
 IF strict_drawer_witness.valid_transition(p.tx) IS NOT TRUE THEN RAISE EXCEPTION 'STRICT_DRAWER_WITNESS_INTEGRITY'; END IF;
 PERFORM strict_post.check_expiry(bearer_exp);
 RETURN a.receipt;
END $$;
REVOKE ALL ON ALL TABLES IN SCHEMA strict_drawer_witness FROM PUBLIC,taukei_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA strict_drawer_witness FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_drawer_witness_ready(),public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION public.strict_drawer_witness_ready(),public.strict_drawer_witness_command(text,text,text,integer,text,bigint,text,jsonb) TO taukei_app;
COMMIT;
