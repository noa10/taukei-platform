-- C01 adds read-only drawer evidence to a NEW pristine B2br disposable fixture.
-- Do not modify/migrate any earlier fixture or expose additional mutation routes.
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF to_regnamespace('strict_drawer_read') IS NOT NULL OR to_regprocedure('public.strict_drawer_read_ready()') IS NOT NULL
 OR to_regprocedure('public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb)') IS NOT NULL
 OR to_regnamespace('strict_post') IS NULL OR to_regprocedure('public.strict_post_ready()') IS NULL
 THEN RAISE EXCEPTION 'Expected pristine stopped B2br disposable fixture for C01'; END IF;
 IF public.strict_post_ready() IS NULL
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
 THEN RAISE EXCEPTION 'Expected pristine stopped B2br disposable fixture for C01'; END IF;
END $$;

CREATE SCHEMA strict_drawer_read;
REVOKE ALL ON SCHEMA strict_drawer_read FROM PUBLIC,taukei_app;
CREATE TABLE strict_drawer_read.marker (
 site_id text PRIMARY KEY REFERENCES strict_post.marker(site_id),
 merchant_id text NOT NULL REFERENCES public.merchants(id),
 outlet_id text NOT NULL,
 stage text NOT NULL CHECK(stage='whole-shift-basis-read-c01-v1'),
 FOREIGN KEY(outlet_id,merchant_id) REFERENCES public.outlets(id,merchant_id),
 CHECK(site_id='bakaris-synthetic' AND merchant_id='merchant-bakaris-synthetic'
   AND outlet_id='outlet-bakaris-synthetic')
);
INSERT INTO strict_drawer_read.marker VALUES('bakaris-synthetic','merchant-bakaris-synthetic','outlet-bakaris-synthetic','whole-shift-basis-read-c01-v1');
CREATE TRIGGER marker_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_drawer_read.marker
 FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();

-- B2br source, protected tables and guards all remain unchanged. Only its
-- two former runtime EXECUTE grants are removed in this fresh fixture.
CREATE FUNCTION strict_drawer_read.prior_pins(runtime_granted boolean) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_drawer_read,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT NOT EXISTS(
  SELECT FROM (VALUES
   ('public.strict_post_ready()','text[]',true,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, pg_temp','ea8fde9f54c33f406b40eb21ff0f60fbe93a1cc115c9c8fe6694a8e2091ed7f7',runtime_granted),
   ('public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb)','jsonb',true,'v','plpgsql','search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, pg_temp','edda80dbdc89499451e75f2797d632c6d2486782024c678c2e8072e10ce1a22b',runtime_granted),
   ('strict_post.contract_digest()','text',false,'s','sql','search_path=pg_catalog, public, strict_catalog, strict_post, pg_temp','5ad9d44f9c21fb29afc0aa23f854d1c88bd80a25f12c00cefb70f12cd109a793',false)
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
 ) AND strict_post.contract_digest()='91b2df4ee6f22977328eea3f298f06f65c55a787baf60d184870acf7ec21ef4f'
$$;

DO $$ BEGIN
 IF strict_drawer_read.prior_pins(true) IS NOT TRUE
 OR (SELECT count(*) FROM pg_proc p WHERE p.pronamespace NOT IN ('pg_catalog'::regnamespace,'information_schema'::regnamespace)
     AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))<>5
 OR (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.synthetic_site_ready()'),
     to_regprocedure('public.api_installation_ready(text,text[])'),to_regprocedure('public.api_authorize_bearer(text,text,text,integer,timestamptz)'),
     to_regprocedure('public.strict_post_ready()'),to_regprocedure('public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb)'))
     AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))<>5
 THEN RAISE EXCEPTION 'Expected exact B2br functions and runtime grants for C01';
 END IF;
END $$;
REVOKE ALL ON FUNCTION public.strict_post_ready(),public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;

-- Pure canonical current basis. It does not persist a count or a snapshot.
-- Actual B2br invariants are independently cross-joined to whole-shift
-- public money rows; no business_date filter or current menu/actor lookup.
CREATE FUNCTION strict_drawer_read.basis(site text,merchant text,outlet text,sid text) RETURNS jsonb
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public,strict_post,strict_drawer_read,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE sh public.shifts%ROWTYPE; op public.practice_opening_intents%ROWTYPE;
 n bigint; sales bigint; joined bigint; paid bigint; expected bigint; j jsonb;
BEGIN
 SELECT * INTO sh FROM public.shifts WHERE id=sid AND outlet_id=outlet AND closed_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 SELECT a.* INTO op FROM strict_post.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
 WHERE x.site_id=site AND a.committed_shift_id=sid AND a.decision='COMMITTED';
 IF NOT FOUND OR op.outlet_id<>outlet OR op.staff_id<>sh.staff_id
 OR op.opening_sen<>sh.opening_float_sen OR op.opened_at<>sh.opened_at
 OR op.shift_id<>sid OR strict_post.valid_state() IS NOT TRUE
 THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 SELECT count(*),coalesce(sum(l.total_sen::bigint),0) INTO n,sales FROM strict_post.ledger l
 WHERE l.site_id=site AND l.merchant_id=merchant AND l.outlet_id=outlet AND l.shift_id=sid;
 SELECT count(*),coalesce(sum(p.total_sen::bigint),0) INTO joined,paid
 FROM strict_post.ledger l
 JOIN public.checkouts c ON c.id=l.checkout_id AND c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant
 JOIN public.orders o ON o.id=l.order_id AND o.checkout_id=c.id AND o.sale_id=l.sale_id AND o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant
 JOIN public.payments p ON p.id=l.payment_id AND p.checkout_id=c.id AND p.sale_id=o.sale_id
 JOIN public.payment_allocations a ON a.payment_id=p.id AND a.order_id=o.id
 JOIN public.receipts r ON r.id=l.receipt_id AND r.payment_id=p.id AND r.order_id=o.id
 JOIN public.checkout_requests req ON req.checkout_id=c.id AND req.idempotency_key=l.request_id::text
 JOIN public.practice_receipts pr ON pr.site_id=l.site_id AND pr.request_id=l.request_id
 WHERE l.site_id=site AND l.merchant_id=merchant AND l.outlet_id=outlet AND l.shift_id=sid
 AND c.status='paid' AND c.order_id=o.id AND o.status='paid' AND p.status='settled' AND p.method='cash'
 AND (p.total_sen,p.tendered_sen,p.change_sen)=(l.total_sen,l.tendered_sen,l.change_sen)
 AND p.tendered_sen::bigint-p.change_sen::bigint=p.total_sen::bigint
 AND o.total_sen=l.total_sen AND a.amount_sen=l.total_sen AND r.total_sen=l.total_sen
 AND r.receipt_number=l.receipt_number AND o.order_number=l.order_number
 AND req.payload_fingerprint=l.helper_fingerprint
 AND req.response=l.result-'installationId'-'outletId'-'requestId'-'shiftId'-'practice'
 AND pr.result=l.result;
 IF joined<>n OR paid<>sales THEN RAISE EXCEPTION 'STRICT_DRAWER_READ_INTEGRITY'; END IF;
 -- Exact scoped cardinality and anti-joins on public rows, not just a sum.
 IF (SELECT count(*) FROM public.checkouts c WHERE c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant)<>n
 OR (SELECT count(*) FROM public.orders o WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant)<>n
 OR (SELECT count(*) FROM public.payments p JOIN public.checkouts c ON c.id=p.checkout_id WHERE c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant)<>n
 OR (SELECT count(*) FROM public.payment_allocations a JOIN public.orders o ON o.id=a.order_id WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant)<>n
 OR (SELECT count(*) FROM public.receipts r JOIN public.orders o ON o.id=r.order_id WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant)<>n
 OR (SELECT count(*) FROM public.checkout_requests r JOIN public.checkouts c ON c.id=r.checkout_id WHERE c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant)<>n
 OR (SELECT count(*) FROM public.practice_receipts r JOIN public.station_quotes q USING(site_id,request_id) WHERE r.site_id=site AND q.shift_key=sid)<>n
 OR EXISTS(SELECT FROM public.checkouts c LEFT JOIN strict_post.ledger l ON l.checkout_id=c.id AND l.site_id=site AND l.shift_id=sid AND l.outlet_id=outlet AND l.merchant_id=merchant
   WHERE c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant AND l.tx IS NULL)
 OR EXISTS(SELECT FROM public.orders o LEFT JOIN strict_post.ledger l ON l.order_id=o.id AND l.site_id=site AND l.shift_id=sid AND l.outlet_id=outlet AND l.merchant_id=merchant
   WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant AND l.tx IS NULL)
 OR (SELECT count(*) FROM public.order_items i JOIN public.orders o ON o.id=i.order_id WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant)
   <>(SELECT coalesce(sum(jsonb_array_length(q.snapshot->'items')),0) FROM strict_post.ledger l JOIN strict_post.quotes q USING(site_id,request_id)
       WHERE l.site_id=site AND l.merchant_id=merchant AND l.outlet_id=outlet AND l.shift_id=sid)
 THEN RAISE EXCEPTION 'STRICT_DRAWER_READ_INTEGRITY'; END IF;
 -- B2br independently validates exact per-row marks, line sets, all
 -- financial/print anti-joins and no orphan worldwide in this single site.
 expected:=sh.opening_float_sen::bigint+sales;
 IF expected NOT BETWEEN 0 AND 2147483647 OR n NOT BETWEEN 0 AND 2147483647
 THEN RAISE EXCEPTION 'STRICT_DRAWER_READ_INTEGRITY'; END IF;
 j:=jsonb_build_object('schemaVersion',1,'installationId',site,'merchantId',merchant,'outletId',outlet,'shiftId',sid,
   'opening',to_jsonb(op),'openingSen',sh.opening_float_sen,'cashSalesSen',sales,'movementSen',0,'expectedSen',expected,
   'observedRevision',jsonb_build_object('schemaVersion',1,'ledgerCount',n),
   'ledger',coalesce((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.request_id) FROM strict_post.ledger l
       WHERE l.site_id=site AND l.merchant_id=merchant AND l.outlet_id=outlet AND l.shift_id=sid),'[]'::jsonb),
   'checkouts',coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.id) FROM public.checkouts c
       WHERE c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant),'[]'::jsonb),
   'orders',coalesce((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.id) FROM public.orders o
       WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant),'[]'::jsonb),
   'orderItems',coalesce((SELECT jsonb_agg(to_jsonb(i) ORDER BY i.order_id,i.line_number) FROM public.order_items i JOIN public.orders o ON o.id=i.order_id
       WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant),'[]'::jsonb),
   'payments',coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id) FROM public.payments p JOIN public.checkouts c ON c.id=p.checkout_id
       WHERE c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant),'[]'::jsonb),
   'allocations',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.payment_id,a.order_id) FROM public.payment_allocations a JOIN public.orders o ON o.id=a.order_id
       WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant),'[]'::jsonb),
   'receipts',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.id) FROM public.receipts r JOIN public.orders o ON o.id=r.order_id
       WHERE o.shift_id=sid AND o.outlet_id=outlet AND o.merchant_id=merchant),'[]'::jsonb),
   'checkoutRequests',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.idempotency_key) FROM public.checkout_requests r JOIN public.checkouts c ON c.id=r.checkout_id
       WHERE c.shift_id=sid AND c.outlet_id=outlet AND c.merchant_id=merchant),'[]'::jsonb),
   'practiceReceipts',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.site_id,r.request_id) FROM public.practice_receipts r JOIN public.station_quotes q USING(site_id,request_id)
       WHERE r.site_id=site AND q.shift_key=sid),'[]'::jsonb));
 RETURN j;
END $$;

CREATE FUNCTION strict_drawer_read.contract_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_drawer_read,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='strict_drawer_read'::regnamespace),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='strict_drawer_read'::regnamespace AND c.relkind='r'),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid WHERE c.relnamespace='strict_drawer_read'::regnamespace),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname,i.indexrelid::regclass::text)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid WHERE c.relnamespace='strict_drawer_read'::regnamespace),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,t.tgdeferrable,t.tginitdeferred,pg_get_triggerdef(t.oid)) ORDER BY c.relname,t.tgname)
   FROM pg_class c JOIN pg_trigger t ON t.tgrelid=c.oid AND NOT t.tgisinternal WHERE c.relnamespace='strict_drawer_read'::regnamespace),
 'functions',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),p.prorettype::regtype::text,
   p.prosecdef,p.provolatile,l.lanname,p.proconfig,p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang WHERE p.pronamespace='strict_drawer_read'::regnamespace)
)::text,'UTF8')),'hex')
$$;

CREATE FUNCTION public.strict_drawer_read_ready() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,strict_drawer_read,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT CASE WHEN
 strict_drawer_read.contract_digest()='8b343e7a0168bf6cd24b248b8d2120b1f9c8ad515169669db3b04cfcf6e82041'
 AND strict_drawer_read.prior_pins(false)
 AND (SELECT nspowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    FROM pg_namespace WHERE nspname='strict_drawer_read')
 AND NOT has_schema_privilege('taukei_app','strict_drawer_read','USAGE,CREATE')
 AND NOT EXISTS(SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
   WHERE n.nspname='strict_drawer_read' AND a.grantee<>n.nspowner)
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace='strict_drawer_read'::regnamespace AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
   CROSS JOIN LATERAL aclexplode(a.attacl) x WHERE c.relnamespace='strict_drawer_read'::regnamespace AND x.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.pronamespace='strict_drawer_read'::regnamespace AND a.grantee<>p.proowner)
 AND (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.strict_drawer_read_ready()'),
    to_regprocedure('public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb)'))
    AND p.proconfig=ARRAY['search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, strict_drawer_read, pg_temp','TimeZone=UTC','DateStyle=ISO, YMD']
    AND p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=2
 AND NOT EXISTS(SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_drawer_read_ready()'),
      to_regprocedure('public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 AND (SELECT count(*) FROM pg_proc p WHERE p.pronamespace NOT IN ('pg_catalog'::regnamespace,'information_schema'::regnamespace)
   AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=5
 AND (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.synthetic_site_ready()'),
     to_regprocedure('public.api_installation_ready(text,text[])'),to_regprocedure('public.api_authorize_bearer(text,text,text,integer,timestamptz)'),
     to_regprocedure('public.strict_drawer_read_ready()'),to_regprocedure('public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb)'))
     AND p.prosecdef AND has_function_privilege('taukei_app',p.oid,'EXECUTE'))=5
 AND (SELECT count(*) FROM strict_drawer_read.marker)=1
 AND EXISTS(SELECT FROM strict_drawer_read.marker WHERE site_id='bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic'
   AND merchant_id='merchant-bakaris-synthetic' AND stage='whole-shift-basis-read-c01-v1')
 THEN public.strict_post_ready() ELSE NULL END
$$;

CREATE FUNCTION public.strict_drawer_read_command(site text,hostname text,actor text,ver integer,pin text,bearer_exp bigint,op text,args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,strict_drawer_read,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb; sc jsonb; merchant text; outlet text; sid text; sh public.shifts%ROWTYPE; b jsonb; fingerprint text; unresolved boolean; result jsonb;
BEGIN
 PERFORM strict_post.check_expiry(bearer_exp);
 IF current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
 OR site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
 OR op IS NULL OR op NOT IN ('scope','catalog','opening-scope','opening','opening-lookup','opening-reconcile','quote','prepare','lookup','settle','drawer-read')
 OR public.strict_drawer_read_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 IF op<>'drawer-read' THEN
  -- Only the exact previously authorized synthetic B2b operations.
  -- Their existing RPC revalidates scope, locks and business state.
  result:=public.strict_post_command(site,hostname,actor,ver,pin,bearer_exp,op,args);
  PERFORM strict_post.check_expiry(bearer_exp);
  IF public.strict_drawer_read_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  RETURN result;
 END IF;
 IF NOT strict_post.exact_keys(args,ARRAY['shiftId','expectedScope'])
 OR NOT strict_post.valid_id(args->'shiftId',false) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 sid:=args->>'shiftId';
 -- Same actual B2br posting gate, before current authentication row locks.
 -- VOLATILE command under READ COMMITTED reads fresh after the wait.
 PERFORM pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
 LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
 IF public.strict_drawer_read_ready() IS NULL OR EXISTS(SELECT FROM public.retired_idempotency_keys)
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 ctx:=strict_post.auth(site,hostname,actor,ver,pin,bearer_exp); sc:=strict_post.new_scope(ctx,pin);
 merchant:=ctx->>'merchantId'; outlet:=ctx->>'outletId';
 IF merchant IS DISTINCT FROM 'merchant-bakaris-synthetic' OR outlet IS DISTINCT FROM 'outlet-bakaris-synthetic'
 OR coalesce(ctx->>'role','') NOT IN ('manager','owner') OR args->'expectedScope' IS DISTINCT FROM sc
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 SELECT * INTO sh FROM public.shifts WHERE id=sid AND outlet_id=outlet AND closed_at IS NULL AND staff_id<>actor FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 b:=strict_drawer_read.basis(site,merchant,outlet,sid);
 fingerprint:=encode(sha256(convert_to(jsonb_build_array('strict-drawer-basis-c01-v1',b)::text,'UTF8')),'hex');
 unresolved:=EXISTS(SELECT FROM strict_post.active_claims a WHERE a.site_id=site AND a.outlet_id=outlet);
 ctx:=strict_post.auth(site,hostname,actor,ver,pin,bearer_exp);
 IF strict_post.new_scope(ctx,pin) IS DISTINCT FROM sc OR ctx->>'merchantId' IS DISTINCT FROM merchant
 OR ctx->>'outletId' IS DISTINCT FROM outlet OR coalesce(ctx->>'role','') NOT IN ('manager','owner')
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM strict_post.check_expiry(bearer_exp);
 RETURN jsonb_build_object('schemaVersion',1,'installationId',site,'merchantId',merchant,'outletId',outlet,'shiftId',sid,
   'openingSen',b->'openingSen','cashSalesSen',b->'cashSalesSen','movementSen',0,'expectedSen',b->'expectedSen',
   'basis',b,'basisFingerprint',fingerprint,'observedRevision',b->'observedRevision'||jsonb_build_object('basisFingerprint',fingerprint),
   'unresolved',unresolved,'basisComplete',NOT unresolved,'provisional',true,'practice',true,
   'countAvailable',false,'witnessAvailable',false,'closeAvailable',false,'cashAcceptanceAvailable',false,'settlementAvailable',false);
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA strict_drawer_read FROM PUBLIC,taukei_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA strict_drawer_read FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_drawer_read_ready(),public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION public.strict_drawer_read_ready(),public.strict_drawer_read_command(text,text,text,integer,text,bigint,text,jsonb) TO taukei_app;
COMMIT;
