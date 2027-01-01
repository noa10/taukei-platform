-- B2a sibling: typed opening, frozen server quote, immutable prepare and
-- exactly one unresolved outlet claim. No settlement or financial writing.
-- Apply only after stopping B0 in a NEW clean enrolled disposable fixture.
-- Never migrate, rewrite, disable or remove the B1 profile or its records.
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF public.strict_cash_ready() IS NULL OR to_regnamespace('strict_settle') IS NOT NULL
    OR to_regnamespace('strict_prepare') IS NOT NULL
    OR to_regprocedure('public.strict_prepare_ready()') IS NOT NULL
    OR to_regprocedure('public.strict_prepare_command(text,text,text,integer,text,bigint,text,jsonb)') IS NOT NULL
    OR EXISTS(SELECT FROM public.retired_idempotency_keys) OR EXISTS(SELECT FROM public.no_cash_releases)
    OR EXISTS(SELECT FROM public.cash_resolutions) OR EXISTS(SELECT FROM public.intent_authority)
    OR EXISTS(SELECT FROM public.practice_attempts) OR EXISTS(SELECT FROM public.practice_inspections)
    OR EXISTS(SELECT FROM public.practice_witnesses) OR EXISTS(SELECT FROM public.kitchen_tickets)
    OR EXISTS(SELECT FROM public.menu_changes)
    OR EXISTS(SELECT FROM public.station_devices WHERE print_enabled OR price_editor)
 THEN RAISE EXCEPTION 'Expected clean enrolled B0 sibling fixture without B1'; END IF;
END $$;
CREATE SCHEMA strict_settle;
REVOKE ALL ON SCHEMA strict_settle FROM PUBLIC,taukei_app;
CREATE TABLE strict_settle.marker (
 site_id text PRIMARY KEY REFERENCES strict_cash.marker(site_id),
 stage text NOT NULL CHECK(stage='opening-quote-prepare-hold-b2a-v1'),
 CHECK(site_id='bakaris-synthetic')
);
INSERT INTO strict_settle.marker VALUES('bakaris-synthetic','opening-quote-prepare-hold-b2a-v1');
CREATE TRIGGER marker_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_settle.marker
 FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();

-- Current transaction permit is distinct from the immutable terminal outcome.
-- No ambient GUC, session token, or reusable authority is stored.
CREATE TABLE strict_settle.permits (
 tx xid8 PRIMARY KEY,
 site_id text NOT NULL REFERENCES strict_settle.marker(site_id),
 op text NOT NULL CHECK(op IN ('OPEN','FENCE','QUOTE','PREPARE')),
 scope jsonb NOT NULL,
 merchant_id text NOT NULL REFERENCES public.merchants(id) CHECK(merchant_id='merchant-bakaris-synthetic'),
 body jsonb NOT NULL,
 bearer_exp bigint NOT NULL CHECK(bearer_exp BETWEEN 1 AND 9007199254740991),
 quote_exp timestamptz,
 CHECK((op='PREPARE')=(quote_exp IS NOT NULL))
);
CREATE TABLE strict_settle.terminals (
 tx xid8 PRIMARY KEY REFERENCES strict_settle.permits(tx),
 decided_at timestamptz NOT NULL
);
CREATE TABLE strict_settle.identities (
 site_id text NOT NULL REFERENCES strict_settle.marker(site_id),
 canonical text NOT NULL,
 value text NOT NULL,
 kind text NOT NULL CHECK(kind IN ('OPEN_INTENT','SHIFT','QUOTE_REQUEST','PREPARE_INTENT')),
 tx xid8 NOT NULL REFERENCES strict_settle.permits(tx),
 PRIMARY KEY(site_id,canonical),
 CHECK(canonical=lower(value)),
 CHECK(value ~ '^[a-zA-Z0-9_-]{1,100}$'),
 CHECK(kind='SHIFT' OR value ~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$')
);
CREATE TABLE strict_settle.openings (
 site_id text NOT NULL,
 intent_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_settle.permits(tx),
 PRIMARY KEY(site_id,intent_id),
 FOREIGN KEY(site_id,intent_id) REFERENCES public.practice_opening_intents(site_id,intent_id)
);
CREATE TABLE strict_settle.quotes (
 site_id text NOT NULL, request_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_settle.permits(tx),
 opening_intent uuid NOT NULL,
 scope jsonb NOT NULL, merchant_id text NOT NULL REFERENCES public.merchants(id) CHECK(merchant_id='merchant-bakaris-synthetic'),
 shift_id text NOT NULL REFERENCES public.shifts(id),
 cart jsonb NOT NULL, snapshot jsonb NOT NULL,
 expires_at timestamptz NOT NULL, total_sen integer NOT NULL CHECK(total_sen>0),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[a-f0-9]{64}$'),
 PRIMARY KEY(site_id,request_id),
 FOREIGN KEY(site_id,request_id) REFERENCES public.station_quotes(site_id,request_id),
 FOREIGN KEY(site_id,opening_intent) REFERENCES strict_settle.openings(site_id,intent_id)
);
CREATE TABLE strict_settle.intents (
 site_id text NOT NULL, intent_id uuid NOT NULL, request_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_settle.permits(tx),
 outlet_id text NOT NULL REFERENCES public.outlets(id),
 scope jsonb NOT NULL, merchant_id text NOT NULL REFERENCES public.merchants(id) CHECK(merchant_id='merchant-bakaris-synthetic'),
 shift_id text NOT NULL REFERENCES public.shifts(id),
 quote_fingerprint text NOT NULL CHECK(quote_fingerprint ~ '^[a-f0-9]{64}$'),
 total_sen integer NOT NULL CHECK(total_sen>0),
 tendered_sen integer NOT NULL CHECK(tendered_sen>=total_sen),
 change_sen integer NOT NULL CHECK(change_sen=tendered_sen-total_sen),
 basket jsonb NOT NULL, expected_lines jsonb NOT NULL,
 helper_fingerprint text NOT NULL CHECK(helper_fingerprint ~ '^[a-f0-9]{64}$'),
 prepared_at timestamptz NOT NULL,
 PRIMARY KEY(site_id,intent_id), UNIQUE(site_id,request_id),
 -- B2a records immutable intent history separately from the unresolved claim.
 -- B1's one-ever constraint remains unchanged in the independent B1 schema.
 UNIQUE(site_id,outlet_id,intent_id,request_id),
 FOREIGN KEY(site_id,request_id) REFERENCES strict_settle.quotes(site_id,request_id)
);
CREATE TABLE strict_settle.active_claims (
 site_id text NOT NULL, outlet_id text NOT NULL, intent_id uuid NOT NULL, request_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_settle.permits(tx),
 PRIMARY KEY(site_id,outlet_id), UNIQUE(site_id,intent_id), UNIQUE(site_id,request_id),
 FOREIGN KEY(site_id,outlet_id,intent_id,request_id)
   REFERENCES strict_settle.intents(site_id,outlet_id,intent_id,request_id)
);


CREATE FUNCTION strict_settle.exact_keys(v jsonb, keys text[]) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN jsonb_typeof(v)='object' THEN
    (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(v) k)
      IS NOT DISTINCT FROM (SELECT array_agg(k ORDER BY k) FROM unnest(keys) k)
 ELSE false END
$$;
CREATE FUNCTION strict_settle.valid_id(v jsonb, uuid_only boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT coalesce(jsonb_typeof(v)='string' AND (v#>>'{}') ~ CASE WHEN uuid_only
    THEN '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$' ELSE '^[a-zA-Z0-9_-]{1,100}$' END,false)
$$;
CREATE FUNCTION strict_settle.valid_sen(v jsonb, lo bigint, hi bigint) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT CASE WHEN jsonb_typeof(v)='number' AND (v#>>'{}') ~ '^[0-9]{1,10}$'
   THEN (v#>>'{}')::bigint BETWEEN lo AND hi ELSE false END
$$;
CREATE FUNCTION strict_settle.valid_cart(items jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,strict_settle AS $$
DECLARE i jsonb;
BEGIN
 IF jsonb_typeof(items) IS DISTINCT FROM 'array' THEN RETURN false; END IF;
 IF jsonb_array_length(items) NOT BETWEEN 1 AND 50 THEN RETURN false; END IF;
 FOR i IN SELECT value FROM jsonb_array_elements(items) LOOP
  IF NOT exact_keys(i,ARRAY['productId','quantity','modifiers']) OR NOT valid_id(i->'productId',false)
    OR NOT valid_sen(i->'quantity',1,99) OR jsonb_typeof(i->'modifiers') IS DISTINCT FROM 'array'
  THEN RETURN false; END IF;
  IF jsonb_array_length(i->'modifiers')>10 OR EXISTS(SELECT FROM jsonb_array_elements(i->'modifiers') m WHERE NOT valid_id(m,false))
    OR (SELECT count(*)<>count(DISTINCT value) FROM jsonb_array_elements(i->'modifiers'))
  THEN RETURN false; END IF;
 END LOOP;
 RETURN true;
END $$;
CREATE FUNCTION strict_settle.check_expiry(exp bigint) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog AS $$
BEGIN
 IF exp IS NULL OR exp NOT BETWEEN 1 AND 9007199254740991 OR extract(epoch FROM clock_timestamp())>=exp
 THEN RAISE EXCEPTION 'INVALID_SESSION'; END IF;
END $$;

CREATE FUNCTION strict_settle.quote_digest(scope jsonb, merchant_id text, rid uuid, shift_id text, cart jsonb, snapshot jsonb) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT encode(sha256(convert_to(jsonb_build_array('strict-settle-quote-v2',scope||jsonb_build_object('merchantId',merchant_id),rid,shift_id,cart,snapshot)::text,'UTF8')),'hex')
$$;
CREATE FUNCTION strict_settle.basket_for(cart jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_agg(jsonb_build_object('productId',i->'productId','quantity',i->'quantity','modifierIds',i->'modifiers') ORDER BY n)
 FROM jsonb_array_elements(cart->'items') WITH ORDINALITY a(i,n)
$$;
CREATE FUNCTION strict_settle.lines_for(snapshot jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_agg(jsonb_build_object('productId',i->'id','name',i->'name','quantity',i->'quantity','modifiers',i->'modifiers',
   'lineNumber',n,'lineTotalSen',i->'lineSen','unitPriceSen',(i->>'lineSen')::int/(i->>'quantity')::int) ORDER BY n)
 FROM jsonb_array_elements(snapshot->'items') WITH ORDINALITY a(i,n)
$$;
CREATE FUNCTION strict_settle.helper_digest(rid uuid,basket jsonb,tender integer) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT encode(sha256(convert_to(jsonb_build_array(rid,basket,tender)::text,'UTF8')),'hex')
$$;

-- Validate snapshot against the exact ordered request and numerical authority,
-- not today's catalog nor a same-total sibling. Helper remains pinned.
CREATE FUNCTION strict_settle.valid_snapshot(cart jsonb, snapshot jsonb, scope jsonb, rid uuid, shift_id text) RETURNS boolean
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,strict_settle AS $$
DECLARE i jsonb; l jsonb; m jsonb; n int:=0; k int; unit_sen bigint; total bigint:=0;
BEGIN
 IF NOT valid_cart(cart->'items') OR NOT exact_keys(snapshot,ARRAY['installationId','outletId','requestId','shiftId','items','totalSen','currency','expiresAt'])
   OR snapshot->>'installationId' IS DISTINCT FROM scope->>'installationId'
   OR snapshot->>'outletId' IS DISTINCT FROM scope->>'outletId'
   OR snapshot->>'requestId' IS DISTINCT FROM rid::text OR snapshot->>'shiftId' IS DISTINCT FROM shift_id
   OR snapshot->>'currency' IS DISTINCT FROM 'MYR' OR jsonb_typeof(snapshot->'expiresAt') IS DISTINCT FROM 'string'
   OR jsonb_typeof(snapshot->'items') IS DISTINCT FROM 'array' OR NOT valid_sen(snapshot->'totalSen',1,2147483647)
 THEN RETURN false; END IF;
 IF jsonb_array_length(snapshot->'items')<>jsonb_array_length(cart->'items') THEN RETURN false; END IF;
 FOR i IN SELECT value FROM jsonb_array_elements(cart->'items') LOOP
  l:=snapshot->'items'->n; n:=n+1;
  IF NOT exact_keys(l,ARRAY['id','name','category','priceSen','quantity','modifiers','lineSen'])
    OR l->'id' IS DISTINCT FROM i->'productId' OR l->'quantity' IS DISTINCT FROM i->'quantity'
    OR NOT valid_sen(l->'priceSen',0,2147483647) OR NOT valid_sen(l->'lineSen',0,2147483647)
    OR jsonb_typeof(l->'name') IS DISTINCT FROM 'string' OR jsonb_typeof(l->'category') IS DISTINCT FROM 'string'
    OR jsonb_typeof(l->'modifiers') IS DISTINCT FROM 'array' THEN RETURN false; END IF;
  IF jsonb_array_length(l->'modifiers')<>jsonb_array_length(i->'modifiers') THEN RETURN false; END IF;
  unit_sen:=(l->>'priceSen')::bigint; k:=0;
  FOR m IN SELECT value FROM jsonb_array_elements(l->'modifiers') LOOP
    IF NOT exact_keys(m,ARRAY['id','name','priceSen']) OR m->'id' IS DISTINCT FROM i->'modifiers'->k
      OR jsonb_typeof(m->'name') IS DISTINCT FROM 'string' OR NOT valid_sen(m->'priceSen',0,2147483647)
    THEN RETURN false; END IF;
    unit_sen:=unit_sen+(m->>'priceSen')::bigint; k:=k+1;
  END LOOP;
  IF unit_sen*(i->>'quantity')::bigint<>(l->>'lineSen')::bigint THEN RETURN false; END IF;
  total:=total+(l->>'lineSen')::bigint;
 END LOOP;
 RETURN total=(snapshot->>'totalSen')::bigint;
END $$;

CREATE FUNCTION strict_settle.opening_scope(o public.practice_opening_intents) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('installationId',o.site_id,'outletId',o.outlet_id,'staffId',o.staff_id,
  'sessionVersion',o.session_version,'deviceFingerprint',o.device_fingerprint)
$$;
CREATE FUNCTION strict_settle.valid_transition(p_tx xid8) RETURNS boolean
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public,strict_settle,pg_temp AS $$
DECLARE p strict_settle.permits%ROWTYPE; t strict_settle.terminals%ROWTYPE;
 o public.practice_opening_intents%ROWTYPE; sh public.shifts%ROWTYPE;
 q strict_settle.quotes%ROWTYPE; sq public.station_quotes%ROWTYPE; i strict_settle.intents%ROWTYPE;
 ids jsonb; expected jsonb; no integer; nq integer; ni integer; nc integer;
BEGIN
 SELECT * INTO p FROM strict_settle.permits WHERE tx=p_tx;
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT * INTO t FROM strict_settle.terminals WHERE tx=p_tx;
 IF NOT FOUND OR extract(epoch FROM t.decided_at)>=p.bearer_exp OR
  (p.quote_exp IS NOT NULL AND t.decided_at>=p.quote_exp) THEN RETURN false; END IF;
 IF p.site_id IS DISTINCT FROM p.scope->>'installationId' OR p.scope IS DISTINCT FROM p.body->'expectedScope'
 OR p.scope->>'outletId' IS DISTINCT FROM 'outlet-bakaris-synthetic'
 OR p.scope->>'staffId' IS DISTINCT FROM 'clerk-bakaris-synthetic' OR p.merchant_id<>'merchant-bakaris-synthetic' THEN RETURN false; END IF;
 SELECT count(*) INTO no FROM strict_settle.openings WHERE tx=p_tx;
 SELECT count(*) INTO nq FROM strict_settle.quotes WHERE tx=p_tx;
 SELECT count(*) INTO ni FROM strict_settle.intents WHERE tx=p_tx;
 SELECT count(*) INTO nc FROM strict_settle.active_claims WHERE tx=p_tx;
 SELECT coalesce(jsonb_agg(jsonb_build_array(kind,value) ORDER BY kind),'[]'::jsonb) INTO ids
 FROM strict_settle.identities WHERE tx=p_tx AND site_id=p.site_id;
 IF p.op IN ('OPEN','FENCE') THEN
  IF (no,nq,ni,nc)<>(1,0,0,0) THEN RETURN false; END IF;
  SELECT a.* INTO o FROM strict_settle.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.tx=p_tx;
  IF NOT FOUND OR o.intent_id::text IS DISTINCT FROM p.body->>'intentId' OR o.shift_id IS DISTINCT FROM p.body->>'shiftId'
   OR o.opening_sen IS DISTINCT FROM (p.body->>'openingSen')::int OR strict_settle.opening_scope(o) IS DISTINCT FROM p.scope
   OR o.opened_at>t.decided_at THEN RETURN false; END IF;
  expected:=jsonb_build_array(jsonb_build_array('OPEN_INTENT',o.intent_id::text),jsonb_build_array('SHIFT',o.shift_id));
  IF p.op='OPEN' THEN
   SELECT * INTO sh FROM public.shifts WHERE id=o.committed_shift_id;
   IF NOT FOUND OR o.decision<>'COMMITTED' OR sh.id<>o.shift_id OR sh.staff_id<>o.staff_id
     OR sh.outlet_id<>o.outlet_id OR sh.opening_float_sen<>o.opening_sen OR sh.opened_at<>o.opened_at
     OR sh.closed_at IS NOT NULL THEN RETURN false; END IF;
  ELSE
   IF o.decision<>'FENCED_NO_OPENING' OR o.committed_shift_id IS NOT NULL OR
     EXISTS(SELECT FROM public.shifts WHERE lower(id)=lower(o.shift_id)) THEN RETURN false; END IF;
  END IF;
 ELSIF p.op='QUOTE' THEN
  IF (no,nq,ni,nc)<>(0,1,0,0) THEN RETURN false; END IF;
  SELECT * INTO q FROM strict_settle.quotes WHERE tx=p_tx;
  SELECT * INTO sq FROM public.station_quotes WHERE site_id=q.site_id AND request_id=q.request_id;
  IF NOT FOUND OR q.site_id<>p.site_id OR q.request_id::text IS DISTINCT FROM p.body->>'requestId'
   OR q.scope IS DISTINCT FROM p.scope OR q.merchant_id<>p.merchant_id OR q.shift_id IS DISTINCT FROM p.body->>'shiftId'
   OR q.cart IS DISTINCT FROM p.body-'expectedScope' OR q.cart IS DISTINCT FROM sq.cart OR q.snapshot IS DISTINCT FROM sq.snapshot
   OR sq.shift_key<>q.shift_id OR sq.actor_id IS DISTINCT FROM p.scope->>'staffId'
   OR sq.fingerprint IS DISTINCT FROM p.scope->>'deviceFingerprint'
   OR NOT strict_settle.valid_snapshot(q.cart,q.snapshot,q.scope,q.request_id,q.shift_id)
   OR q.total_sen IS DISTINCT FROM (q.snapshot->>'totalSen')::int
   OR q.expires_at IS DISTINCT FROM (q.snapshot->>'expiresAt')::timestamptz
   OR q.expires_at<=t.decided_at OR q.fingerprint IS DISTINCT FROM strict_settle.quote_digest(q.scope,q.merchant_id,q.request_id,q.shift_id,q.cart,q.snapshot)
   THEN RETURN false; END IF;
  SELECT a.* INTO o FROM strict_settle.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.site_id=q.site_id AND x.intent_id=q.opening_intent;
  IF NOT FOUND OR o.decision<>'COMMITTED' OR o.shift_id<>q.shift_id OR strict_settle.opening_scope(o) IS DISTINCT FROM q.scope
   THEN RETURN false; END IF;
  expected:=jsonb_build_array(jsonb_build_array('QUOTE_REQUEST',q.request_id::text));
 ELSIF p.op='PREPARE' THEN
  IF (no,nq,ni,nc)<>(0,0,1,1) THEN RETURN false; END IF;
  SELECT * INTO i FROM strict_settle.intents WHERE tx=p_tx;
  SELECT * INTO q FROM strict_settle.quotes WHERE site_id=i.site_id AND request_id=i.request_id;
  IF NOT FOUND OR i.site_id<>p.site_id OR i.intent_id::text IS DISTINCT FROM p.body->>'intentId'
   OR i.request_id::text IS DISTINCT FROM p.body->>'requestId' OR i.shift_id IS DISTINCT FROM p.body->>'shiftId'
   OR i.scope IS DISTINCT FROM p.scope OR i.scope IS DISTINCT FROM q.scope
   OR i.merchant_id<>p.merchant_id OR i.merchant_id<>q.merchant_id OR i.shift_id<>q.shift_id
   OR i.outlet_id IS DISTINCT FROM p.scope->>'outletId' OR i.quote_fingerprint IS DISTINCT FROM p.body->>'quoteFingerprint'
   OR i.quote_fingerprint<>q.fingerprint OR i.total_sen IS DISTINCT FROM (p.body->>'totalSen')::int OR i.total_sen<>q.total_sen
   OR i.tendered_sen IS DISTINCT FROM (p.body->>'tenderedSen')::int OR i.change_sen IS DISTINCT FROM (p.body->>'changeSen')::int
   OR i.basket IS DISTINCT FROM strict_settle.basket_for(q.cart)
   OR i.expected_lines IS DISTINCT FROM strict_settle.lines_for(q.snapshot)
   OR i.helper_fingerprint IS DISTINCT FROM strict_settle.helper_digest(i.request_id,i.basket,i.tendered_sen)
   OR p.quote_exp IS DISTINCT FROM q.expires_at OR i.prepared_at>t.decided_at OR i.prepared_at>=q.expires_at
   THEN RETURN false; END IF;
  IF NOT EXISTS(SELECT FROM strict_settle.active_claims a WHERE
    (a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)=(i.site_id,i.outlet_id,i.intent_id,i.request_id,p_tx))
   THEN RETURN false; END IF;
  expected:=jsonb_build_array(jsonb_build_array('PREPARE_INTENT',i.intent_id::text));
 ELSE RETURN false;
 END IF;
 RETURN ids=expected AND (SELECT count(*) FROM strict_settle.identities WHERE tx=p_tx)=jsonb_array_length(expected);
END $$;

-- Historical cardinality/anti-joins, independent of current revocation/expiry.
CREATE FUNCTION strict_settle.valid_state() RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_settle,pg_temp AS $$
 SELECT NOT EXISTS(SELECT FROM strict_settle.permits p WHERE strict_settle.valid_transition(p.tx) IS NOT TRUE)
 AND (SELECT count(*) FROM strict_settle.permits)=(SELECT count(*) FROM strict_settle.terminals)
 AND NOT EXISTS(SELECT FROM public.practice_opening_intents o LEFT JOIN strict_settle.openings x USING(site_id,intent_id) WHERE x.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.shifts s LEFT JOIN public.practice_opening_intents o ON o.committed_shift_id=s.id
    WHERE o.intent_id IS NULL)
 AND NOT EXISTS(SELECT FROM public.station_quotes q LEFT JOIN strict_settle.quotes x USING(site_id,request_id) WHERE x.tx IS NULL)
 -- B2a is pre-settlement: every immutable prepared intent has exactly its
 -- current claim, and no claim without that precise prepared transaction.
 AND (SELECT count(*) FROM strict_settle.intents)=(SELECT count(*) FROM strict_settle.active_claims)
 AND NOT EXISTS(SELECT FROM strict_settle.intents i LEFT JOIN strict_settle.active_claims a
   ON (i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)=(a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)
   WHERE a.intent_id IS NULL)
 AND NOT EXISTS(SELECT FROM strict_settle.active_claims a LEFT JOIN strict_settle.intents i
   ON (i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)=(a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)
   WHERE i.intent_id IS NULL)
 -- B2a has no financial state, drawer, worker or print surface.
 AND NOT EXISTS(SELECT FROM public.cash_intents) AND NOT EXISTS(SELECT FROM public.intent_authority)
 AND NOT EXISTS(SELECT FROM public.checkouts) AND NOT EXISTS(SELECT FROM public.orders)
 AND NOT EXISTS(SELECT FROM public.order_items) AND NOT EXISTS(SELECT FROM public.payments)
 AND NOT EXISTS(SELECT FROM public.payment_allocations) AND NOT EXISTS(SELECT FROM public.receipts)
 AND NOT EXISTS(SELECT FROM public.checkout_requests) AND NOT EXISTS(SELECT FROM public.practice_receipts)
 -- Legacy retirement is durable independently of checkout/sale rows. B1
 -- only supports a genuinely fresh fixture, never an existing tombstone.
 AND NOT EXISTS(SELECT FROM public.retired_idempotency_keys)
 AND NOT EXISTS(SELECT FROM public.practice_abandonments) AND NOT EXISTS(SELECT FROM public.station_print_pairs)
 AND NOT EXISTS(SELECT FROM public.practice_attempts) AND NOT EXISTS(SELECT FROM public.practice_inspections)
 AND NOT EXISTS(SELECT FROM public.outbox_events) AND NOT EXISTS(SELECT FROM public.kitchen_tickets)
 AND NOT EXISTS(SELECT FROM public.no_cash_releases) AND NOT EXISTS(SELECT FROM public.cash_resolutions)
 AND NOT EXISTS(SELECT FROM public.practice_witnesses) AND NOT EXISTS(SELECT FROM public.menu_changes)
$$;

-- Every new business row requires a current, uncompleted matching permit.
-- The deferred guard below independently validates exact joins/cardinalities.
CREATE FUNCTION strict_settle.guard_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_settle,pg_temp AS $$
DECLARE p strict_settle.permits%ROWTYPE; j jsonb:=to_jsonb(NEW); t xid8:=pg_current_xact_id();
BEGIN
 IF TG_TABLE_SCHEMA='strict_settle' AND TG_TABLE_NAME='permits' THEN
  IF NEW.tx<>t THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
  PERFORM strict_settle.check_expiry(NEW.bearer_exp);
  IF NEW.quote_exp IS NOT NULL AND clock_timestamp()>=NEW.quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  RETURN NEW;
 END IF;
 SELECT * INTO p FROM strict_settle.permits WHERE tx=t;
 IF NOT FOUND OR EXISTS(SELECT FROM strict_settle.terminals WHERE tx=t)
 THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 PERFORM strict_settle.check_expiry(p.bearer_exp);
 IF p.quote_exp IS NOT NULL AND clock_timestamp()>=p.quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 IF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='shifts' THEN
  IF p.op<>'OPEN' OR NEW.id IS DISTINCT FROM p.body->>'shiftId' OR NEW.staff_id IS DISTINCT FROM p.scope->>'staffId'
    OR NEW.outlet_id IS DISTINCT FROM p.scope->>'outletId' OR NEW.opening_float_sen IS DISTINCT FROM (p.body->>'openingSen')::bigint
    OR NEW.closed_at IS NOT NULL THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='practice_opening_intents' THEN
  IF p.op NOT IN ('OPEN','FENCE') OR NEW.site_id<>p.site_id OR NEW.intent_id::text IS DISTINCT FROM p.body->>'intentId'
    OR NEW.shift_id IS DISTINCT FROM p.body->>'shiftId' OR NEW.opening_sen IS DISTINCT FROM (p.body->>'openingSen')::int
    OR strict_settle.opening_scope(NEW) IS DISTINCT FROM p.scope
    OR NEW.decision IS DISTINCT FROM (CASE WHEN p.op='OPEN' THEN 'COMMITTED' ELSE 'FENCED_NO_OPENING' END)
  THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='station_quotes' THEN
  IF p.op<>'QUOTE' OR NEW.site_id<>p.site_id OR NEW.request_id::text IS DISTINCT FROM p.body->>'requestId'
   OR NEW.actor_id IS DISTINCT FROM p.scope->>'staffId' OR NEW.fingerprint IS DISTINCT FROM p.scope->>'deviceFingerprint'
   OR NEW.shift_key IS DISTINCT FROM p.body->>'shiftId' OR NEW.cart IS DISTINCT FROM p.body-'expectedScope'
   THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='strict_settle' AND TG_TABLE_NAME='active_claims' THEN
  IF p.op<>'PREPARE' OR NEW.tx IS DISTINCT FROM t OR NEW.site_id IS DISTINCT FROM p.site_id
    OR NEW.outlet_id IS DISTINCT FROM p.scope->>'outletId'
    OR NEW.intent_id::text IS DISTINCT FROM p.body->>'intentId'
    OR NEW.request_id::text IS DISTINCT FROM p.body->>'requestId'
    OR NOT EXISTS(SELECT FROM strict_settle.intents i
       WHERE (i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)=(NEW.site_id,NEW.outlet_id,NEW.intent_id,NEW.request_id,t))
  THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='strict_settle' THEN
  IF (j->>'tx')::xid8 IS DISTINCT FROM t OR (j ? 'site_id' AND j->>'site_id' IS DISTINCT FROM p.site_id)
   OR (TG_TABLE_NAME='openings' AND p.op NOT IN ('OPEN','FENCE'))
   OR (TG_TABLE_NAME='quotes' AND p.op<>'QUOTE') OR (TG_TABLE_NAME='intents' AND p.op<>'PREPARE')
   OR TG_TABLE_NAME NOT IN ('terminals','identities','openings','quotes','intents')
   THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 ELSE RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY';
 END IF;
 RETURN NEW;
END $$;

CREATE FUNCTION strict_settle.guard_commit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_settle,pg_temp AS $$
DECLARE t xid8:=pg_current_xact_id(); p strict_settle.permits%ROWTYPE;
BEGIN
 SELECT * INTO p FROM strict_settle.permits WHERE tx=t;
 IF NOT FOUND OR strict_settle.valid_transition(t) IS NOT TRUE OR strict_settle.valid_state() IS NOT TRUE
 THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 PERFORM strict_settle.check_expiry(p.bearer_exp);
 IF (p.quote_exp IS NOT NULL AND clock_timestamp()>=p.quote_exp)
    OR (p.op='QUOTE' AND EXISTS(SELECT FROM strict_settle.quotes WHERE tx=t AND clock_timestamp()>=expires_at))
 THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 RETURN NULL;
END $$;
-- State and unresolved claims are append-only through B2a; never modify the existing immutable guard.
DO $$
DECLARE tbl regclass;
BEGIN
 FOREACH tbl IN ARRAY ARRAY['strict_settle.permits','strict_settle.terminals','strict_settle.identities',
  'strict_settle.openings','strict_settle.quotes','strict_settle.intents','strict_settle.active_claims','public.shifts',
  'public.practice_opening_intents','public.station_quotes']::regclass[] LOOP
  EXECUTE format('CREATE TRIGGER strict_settle_insert BEFORE INSERT ON %s FOR EACH ROW EXECUTE FUNCTION strict_settle.guard_insert()',tbl);
  EXECUTE format('CREATE TRIGGER strict_settle_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON %s FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping()',tbl);
  EXECUTE format('CREATE CONSTRAINT TRIGGER strict_settle_commit AFTER INSERT ON %s DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION strict_settle.guard_commit()',tbl);
 END LOOP;
END $$;

CREATE FUNCTION strict_settle.contract_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_catalog,strict_settle,pg_temp AS $$
SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='strict_settle'::regnamespace),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='strict_settle'::regnamespace AND c.relkind='r'),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid
   WHERE c.relnamespace='strict_settle'::regnamespace),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE c.relnamespace='strict_settle'::regnamespace),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,t.tgdeferrable,t.tginitdeferred,pg_get_triggerdef(t.oid)) ORDER BY c.relname,t.tgname)
   FROM pg_class c JOIN pg_trigger t ON t.tgrelid=c.oid AND NOT t.tgisinternal
   WHERE c.relnamespace='strict_settle'::regnamespace),
 'publicRelations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys')),
 'publicColumns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys')),
  'publicConstraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys')),
 'publicIndexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname,i.indexrelid::regclass::text)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys')),
  'publicGuards',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,
   t.tgdeferrable,t.tginitdeferred,pg_get_triggerdef(t.oid),f.nspname,p.proname) ORDER BY c.relname,t.tgname)
   FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_proc p ON p.oid=t.tgfoid
   JOIN pg_namespace f ON f.oid=p.pronamespace
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys') AND NOT t.tgisinternal),
 'publicDependencies',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),
   p.prorettype::regtype::text,p.prosecdef,p.provolatile,l.lanname,p.proconfig,
   p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
   WHERE p.oid IN (to_regprocedure('public.taukei_auth_context(text,text,text,integer,text,timestamptz)'),
     to_regprocedure('public.api_authorize_bearer(text,text,text,integer,timestamptz)'),
     to_regprocedure('public.station_command(text,text,text,integer,text,text,jsonb)'),
     to_regprocedure('public.staff_catalog(text,text,text,integer)'),
     to_regprocedure('public.practice_cash(text,text,text,integer,text,text,jsonb)'))),
 'functions',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),p.prosecdef,
   p.provolatile,l.lanname,p.proconfig,p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
   WHERE p.pronamespace='strict_settle'::regnamespace)
)::text,'UTF8')),'hex')
$$;
REVOKE ALL ON FUNCTION strict_settle.contract_digest() FROM PUBLIC,taukei_app;

-- Pure B2a sibling readiness: prior schemas/mappings still exact, but their empty-state
-- readiness is deliberately not used once B2a admits opening/quote/prepare rows.
CREATE FUNCTION public.strict_settle_ready() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_settle,pg_temp AS $$
SELECT CASE WHEN
 strict_catalog.contract_digest()='ebc5139735469226d39d7d32078fb73ad86dd44893f5e878915bfe5f05fffa9c'
 AND strict_cash.contract_digest()='88446d0fbda48ad25412d5f1a06b49a48403b6155c8949cc284bd1f37aea8914'
 AND strict_settle.contract_digest()='997c4135da93d2ba2d24a461a673d94ac6135c820a9310b4eb5a00e6b5b18b02'
 AND NOT EXISTS (SELECT FROM pg_namespace n WHERE n.nspname IN ('strict_catalog','strict_cash','strict_settle')
  AND (n.nspowner<>(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    OR has_schema_privilege('taukei_app',n.oid,'USAGE,CREATE')))
 AND NOT EXISTS (SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
   WHERE n.nspname IN ('strict_catalog','strict_cash','strict_settle') AND a.grantee<>n.nspowner)
 AND NOT EXISTS (SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace IN ('strict_catalog'::regnamespace,'strict_cash'::regnamespace,'strict_settle'::regnamespace)
    AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys') AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
   CROSS JOIN LATERAL aclexplode(CASE WHEN cardinality(a.attacl)>0 THEN a.attacl ELSE NULL END) x
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys') AND x.grantee<>c.relowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.pronamespace IN ('strict_catalog'::regnamespace,'strict_cash'::regnamespace,'strict_settle'::regnamespace)
    AND a.grantee<>p.proowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_catalog_ready()'),to_regprocedure('public.strict_catalog_command(text,text,text,integer,text,text,jsonb)'),
    to_regprocedure('public.strict_cash_ready()'),to_regprocedure('public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_settle_ready()'),to_regprocedure('public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 AND to_regnamespace('strict_prepare') IS NULL
 AND to_regprocedure('public.strict_prepare_ready()') IS NULL
 AND to_regprocedure('public.strict_prepare_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
 AND NOT EXISTS(SELECT FROM public.station_devices WHERE print_enabled OR price_editor)
 AND public.synthetic_site_ready()
 AND (SELECT count(*) FROM strict_catalog.marker)=1 AND EXISTS (SELECT FROM strict_catalog.marker
   WHERE site_id='bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic' AND stage='read-only-stage-a-v1')
 AND (SELECT count(*) FROM strict_cash.marker)=1 AND EXISTS (SELECT FROM strict_cash.marker
   WHERE site_id='bakaris-synthetic' AND stage='read-only-expiry-b0-v1')
 AND (SELECT count(*) FROM strict_settle.marker)=1 AND EXISTS (SELECT FROM strict_settle.marker
   WHERE site_id='bakaris-synthetic' AND stage='opening-quote-prepare-hold-b2a-v1')
 AND (SELECT count(*) FROM strict_catalog.actor_devices)=3 AND (SELECT count(*) FROM public.station_devices)=3
 AND (SELECT count(*) FROM strict_catalog.actor_devices a JOIN public.station_devices d USING(site_id,fingerprint)
   WHERE d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL AND d.enrolled_by='owner-bakaris-synthetic' AND d.authorized_owner=d.enrolled_by)=3
 AND to_regnamespace('table_lab') IS NULL AND to_regclass('public.drawer_events') IS NULL
 AND to_regclass('public.synthetic_shift_counts') IS NULL
 AND to_regprocedure('public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)') IS NULL
 AND to_regprocedure('public.require_register_quote()') IS NULL
 AND strict_settle.valid_state()
 THEN (SELECT array_agg(fingerprint ORDER BY fingerprint) FROM strict_catalog.actor_devices) ELSE NULL END
$$;

CREATE FUNCTION strict_settle.auth(site text, hostname text, actor text, ver integer, pin text, exp bigint)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_catalog,strict_settle,pg_temp AS $$
DECLARE ctx jsonb;
BEGIN
 PERFORM strict_settle.check_expiry(exp);
 ctx:=public.taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
 PERFORM FROM strict_catalog.actor_devices a JOIN public.station_devices d USING(site_id,fingerprint)
   WHERE a.site_id=site AND a.outlet_id=ctx->>'outletId' AND a.staff_id=actor AND a.role=ctx->>'role'
   AND a.fingerprint=pin AND d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL
   AND d.enrolled_by=d.authorized_owner AND NOT d.revoked FOR SHARE OF d;
 IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM strict_settle.check_expiry(exp);
 RETURN ctx;
END $$;
CREATE FUNCTION strict_settle.new_scope(ctx jsonb,pin text) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
 SELECT jsonb_build_object('installationId',ctx->>'installationId','outletId',ctx->>'outletId',
   'staffId',ctx->>'staffId','sessionVersion',(ctx->>'sessionVersion')::integer,'deviceFingerprint',pin)
$$;
CREATE FUNCTION strict_settle.quote_result(q strict_settle.quotes) RETURNS jsonb
LANGUAGE sql VOLATILE SET search_path=pg_catalog,strict_settle AS $$
 SELECT q.snapshot || jsonb_build_object('scope',q.scope,'quoteFingerprint',q.fingerprint,
  'quoteStatus',CASE WHEN clock_timestamp()<q.expires_at THEN 'valid' ELSE 'expired' END,
  'shiftStatus',(SELECT CASE WHEN closed_at IS NULL THEN 'open' ELSE 'closed' END FROM public.shifts WHERE id=q.shift_id),
  'hold',EXISTS(SELECT FROM strict_settle.active_claims WHERE site_id=q.site_id AND outlet_id=q.scope->>'outletId'),
  'cashAcceptanceAvailable',false,'settlementAvailable',false,'practice',true)
$$;
CREATE FUNCTION strict_settle.intent_result(i strict_settle.intents,q strict_settle.quotes) RETURNS jsonb
LANGUAGE sql VOLATILE SET search_path=pg_catalog AS $$
 SELECT i.scope||jsonb_build_object('intentId',i.intent_id,'requestId',i.request_id,'shiftId',i.shift_id,
   'quoteFingerprint',i.quote_fingerprint,'totalSen',i.total_sen,'tenderedSen',i.tendered_sen,'changeSen',i.change_sen,
   'preparedAt',i.prepared_at,'quoteExpiresAt',q.expires_at,'decision','PREPARED',
   'quoteStatus',CASE WHEN clock_timestamp()<q.expires_at THEN 'valid' ELSE 'expired' END,
   'shiftStatus',(SELECT CASE WHEN closed_at IS NULL THEN 'open' ELSE 'closed' END FROM public.shifts WHERE id=q.shift_id),
  'hold',EXISTS(SELECT FROM strict_settle.active_claims a WHERE
    (a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)=(i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)),
  'cashAcceptanceAvailable',false,'settlementAvailable',false,'practice',true)
$$;

CREATE FUNCTION public.strict_settle_command(site text,hostname text,actor text,ver integer,pin text,bearer_exp bigint,op text,args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_settle,pg_temp AS $$
DECLARE ctx jsonb; sc jsonb; merchant text; rid uuid; iid uuid; req_shift text; t xid8; permit_op text;
 o public.practice_opening_intents%ROWTYPE; sh public.shifts%ROWTYPE;
 q strict_settle.quotes%ROWTYPE; i strict_settle.intents%ROWTYPE;
 result jsonb; cart jsonb; basket jsonb; quote_exp timestamptz; amount integer; tender integer; change integer;
BEGIN
 PERFORM strict_settle.check_expiry(bearer_exp);
 IF site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
  OR op IS NULL OR op NOT IN ('scope','catalog','opening-scope','opening','opening-lookup','opening-reconcile','quote','prepare','lookup')
  OR public.strict_settle_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 IF op IN ('scope','catalog','opening-scope') THEN
  IF args IS DISTINCT FROM '{}'::jsonb THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  ctx:=strict_settle.auth(site,hostname,actor,ver,pin,bearer_exp); sc:=strict_settle.new_scope(ctx,pin);
  IF op='catalog' THEN
   result:=public.station_command(site,hostname,actor,ver,pin,'catalog','{}');
  ELSIF op='opening-scope' THEN
   IF ctx->>'role' IS DISTINCT FROM 'cashier' THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
   result:=sc||jsonb_build_object('schemaVersion',1,'openingEvidenceEligible',true);
  ELSE result:=sc||jsonb_build_object('schemaVersion',1,'role',ctx->>'role'); END IF;
  PERFORM strict_settle.check_expiry(bearer_exp);
  RETURN result;
 END IF;
 -- Validate shape before casts; SQL definer is a second boundary.
 IF NOT strict_settle.valid_id(args->'shiftId',false) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 req_shift:=args->>'shiftId';
 IF op IN ('opening','opening-lookup','opening-reconcile') THEN
  IF NOT strict_settle.exact_keys(args,ARRAY['intentId','shiftId','openingSen','expectedScope'])
   OR NOT strict_settle.valid_id(args->'intentId',true) OR NOT strict_settle.valid_sen(args->'openingSen',0,99999999)
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  iid:=(args->>'intentId')::uuid;
 ELSIF op='quote' THEN
  IF NOT strict_settle.exact_keys(args,ARRAY['requestId','shiftId','items','expectedScope'])
   OR NOT strict_settle.valid_id(args->'requestId',true) OR NOT strict_settle.valid_cart(args->'items')
  THEN RAISE EXCEPTION 'INVALID_CART'; END IF;
  rid:=(args->>'requestId')::uuid; cart:=args-'expectedScope';
 ELSE
  IF NOT strict_settle.exact_keys(args,ARRAY['intentId','requestId','shiftId','quoteFingerprint','totalSen','tenderedSen','changeSen','expectedScope'])
   OR NOT strict_settle.valid_id(args->'intentId',true) OR NOT strict_settle.valid_id(args->'requestId',true)
   OR jsonb_typeof(args->'quoteFingerprint') IS DISTINCT FROM 'string' OR args->>'quoteFingerprint' !~ '^[a-f0-9]{64}$'
   OR NOT strict_settle.valid_sen(args->'totalSen',1,2147483647)
   OR NOT strict_settle.valid_sen(args->'tenderedSen',1,2147483647) OR NOT strict_settle.valid_sen(args->'changeSen',0,2147483647)
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  iid:=(args->>'intentId')::uuid; rid:=(args->>'requestId')::uuid;
  amount:=(args->>'totalSen')::int; tender:=(args->>'tenderedSen')::int; change:=(args->>'changeSen')::int;
  IF iid=rid OR tender::bigint-amount::bigint<>change THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
 END IF;

 -- Server-defined outlet gate serializes absence and opposing new operations.
 -- Existing helper advisory keys are acquired first too, before auth row locks.
 PERFORM pg_advisory_xact_lock(hashtextextended('strict-settle-v2:bakaris-synthetic:outlet-bakaris-synthetic',0));
 IF op IN ('opening','opening-lookup','opening-reconcile') THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(site||':open:'||actor,0));
  PERFORM pg_advisory_xact_lock(hashtextextended(site||':opening:'||iid::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended(site||':opening-shift:'||req_shift,0));
 ELSE
  PERFORM pg_advisory_xact_lock(hashtextextended(site||rid::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended(rid::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended('taukei-checkout:'||rid::text,0));
 END IF;
 IF op IN ('opening','opening-reconcile','quote','prepare') THEN
  LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
  IF EXISTS(SELECT FROM public.retired_idempotency_keys) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 END IF;
 ctx:=strict_settle.auth(site,hostname,actor,ver,pin,bearer_exp); sc:=strict_settle.new_scope(ctx,pin);
 merchant:=ctx->>'merchantId';
 IF merchant IS DISTINCT FROM 'merchant-bakaris-synthetic' OR ctx->>'role' IS DISTINCT FROM 'cashier' OR args->'expectedScope' IS DISTINCT FROM sc
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;

 IF op IN ('opening','opening-lookup','opening-reconcile') THEN
  SELECT a.* INTO o FROM strict_settle.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.site_id=site AND x.intent_id=iid FOR SHARE OF a;
  IF FOUND THEN
   IF strict_settle.opening_scope(o) IS DISTINCT FROM sc THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
   -- Existing typed helper revalidates every binding and preserves fence/closed semantics.
   result:=public.practice_cash(site,hostname,actor,ver,pin,op,args);
   PERFORM strict_settle.check_expiry(bearer_exp);
   RETURN result||jsonb_build_object('cashAcceptanceAvailable',false,'settlementAvailable',false);
  END IF;
  IF op='opening-lookup' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  IF iid::text=lower(req_shift) OR EXISTS(SELECT FROM strict_settle.identities
   WHERE site_id=site AND canonical IN (iid::text,lower(req_shift)))
   THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
  IF EXISTS(SELECT FROM strict_settle.active_claims WHERE site_id=site AND outlet_id=sc->>'outletId') THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
  -- No opening permit for known conflicting live/legacy aliases.
  IF EXISTS(SELECT FROM public.shifts WHERE lower(id)=lower(req_shift) OR
    (staff_id=actor AND outlet_id=sc->>'outletId' AND closed_at IS NULL)) THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  permit_op:=CASE WHEN op='opening' THEN 'OPEN' ELSE 'FENCE' END;
 ELSE
  SELECT * INTO q FROM strict_settle.quotes WHERE site_id=site AND request_id=rid FOR SHARE;
  IF op='quote' AND FOUND THEN
   IF q.scope IS DISTINCT FROM sc OR q.merchant_id IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
   IF q.shift_id<>req_shift OR q.cart IS DISTINCT FROM cart THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   PERFORM strict_settle.check_expiry(bearer_exp);
   RETURN strict_settle.quote_result(q);
  END IF;
  IF op IN ('prepare','lookup') THEN
   SELECT * INTO i FROM strict_settle.intents WHERE site_id=site AND intent_id=iid FOR SHARE;
   IF FOUND THEN
    IF i.scope IS DISTINCT FROM sc OR i.merchant_id IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    IF i.request_id<>rid OR i.shift_id<>req_shift OR i.quote_fingerprint<>args->>'quoteFingerprint' OR i.total_sen<>amount
     OR i.tendered_sen<>tender OR i.change_sen<>change OR q.request_id IS NULL OR q.scope IS DISTINCT FROM sc OR q.merchant_id IS DISTINCT FROM merchant
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
    PERFORM strict_settle.check_expiry(bearer_exp);
    RETURN strict_settle.intent_result(i,q);
   END IF;
   IF op='lookup' OR q.request_id IS NULL OR q.scope IS DISTINCT FROM sc OR q.merchant_id IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
   IF q.shift_id<>req_shift OR q.fingerprint<>args->>'quoteFingerprint' OR q.total_sen<>amount
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   IF EXISTS(SELECT FROM strict_settle.identities WHERE site_id=site AND canonical=iid::text)
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   quote_exp:=q.expires_at;
   IF clock_timestamp()>=quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
   permit_op:='PREPARE';
  ELSE
   IF EXISTS(SELECT FROM strict_settle.identities WHERE site_id=site AND canonical=rid::text)
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   permit_op:='QUOTE';
  END IF;
  IF EXISTS(SELECT FROM strict_settle.active_claims WHERE site_id=site AND outlet_id=sc->>'outletId') THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
  SELECT * INTO sh FROM public.shifts WHERE id=req_shift AND staff_id=actor
   AND outlet_id=sc->>'outletId' AND closed_at IS NULL AND opened_at<=clock_timestamp() FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  SELECT a.* INTO o FROM strict_settle.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.site_id=site AND a.committed_shift_id=req_shift AND a.decision='COMMITTED' FOR SHARE OF a;
  IF NOT FOUND OR strict_settle.opening_scope(o) IS DISTINCT FROM sc THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 END IF;

 -- Classifications above return/reject before any permit or business write.
 ctx:=strict_settle.auth(site,hostname,actor,ver,pin,bearer_exp);
 IF strict_settle.new_scope(ctx,pin) IS DISTINCT FROM sc OR ctx->>'merchantId' IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 IF quote_exp IS NOT NULL AND clock_timestamp()>=quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 IF EXISTS(SELECT FROM public.retired_idempotency_keys) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 t:=pg_current_xact_id();
 INSERT INTO strict_settle.permits VALUES(t,site,permit_op,sc,merchant,args,bearer_exp,quote_exp);
 IF permit_op IN ('OPEN','FENCE') THEN
  INSERT INTO strict_settle.identities VALUES(site,iid::text,iid::text,'OPEN_INTENT',t),
    (site,lower(req_shift) ,req_shift,'SHIFT',t);
  result:=public.practice_cash(site,hostname,actor,ver,pin,op,args);
  INSERT INTO strict_settle.openings VALUES(site,iid,t);
  result:=result||jsonb_build_object('cashAcceptanceAvailable',false,'settlementAvailable',false);
 ELSIF permit_op='QUOTE' THEN
  INSERT INTO strict_settle.identities VALUES(site,rid::text,rid::text,'QUOTE_REQUEST',t);
  result:=public.station_command(site,hostname,actor,ver,pin,'quote',cart);
  PERFORM strict_settle.check_expiry(bearer_exp);
  IF NOT strict_settle.valid_snapshot(cart,result,sc,rid,req_shift) THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
  INSERT INTO strict_settle.quotes VALUES(site,rid,t,o.intent_id,sc,merchant,req_shift,cart,result,
    (result->>'expiresAt')::timestamptz,(result->>'totalSen')::int,strict_settle.quote_digest(sc,merchant,rid,req_shift,cart,result))
   RETURNING * INTO q;
  result:=strict_settle.quote_result(q);
 ELSE
  INSERT INTO strict_settle.identities VALUES(site,iid::text,iid::text,'PREPARE_INTENT',t);
  basket:=strict_settle.basket_for(q.cart);
  INSERT INTO strict_settle.intents VALUES(site,iid,rid,t,sc->>'outletId',sc,merchant,req_shift,q.fingerprint,
    amount,tender,change,basket,strict_settle.lines_for(q.snapshot),strict_settle.helper_digest(rid,basket,tender),clock_timestamp())
   RETURNING * INTO i;
  -- Bind the *actual* inserted immutable intent, not client JSON alone.
  INSERT INTO strict_settle.active_claims VALUES(i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx);
  result:=strict_settle.intent_result(i,q);
 END IF;
 PERFORM strict_settle.check_expiry(bearer_exp);
 INSERT INTO strict_settle.terminals VALUES(t,clock_timestamp());
 IF strict_settle.valid_transition(t) IS NOT TRUE THEN RAISE EXCEPTION 'STRICT_SETTLE_INTEGRITY'; END IF;
 RETURN result;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA strict_settle FROM PUBLIC,taukei_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA strict_settle FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_cash_ready(),public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_settle_ready(),public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION public.strict_settle_ready(),public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb) TO taukei_app;
COMMIT;
