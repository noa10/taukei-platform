-- B2b sibling: typed opening, frozen server quote, immutable prepare,
-- one unresolved outlet claim and strictly synthetic atomic posting.
-- Apply only after stopping B0 in a NEW clean enrolled disposable fixture.
-- Never migrate, rewrite, disable or remove B1/B2a or its records.
-- Every B2b function fixes UTC / ISO,YMD, including private trigger and
-- deferred-constraint calls after the public RPC has restored caller GUCs.
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
 IF public.strict_cash_ready() IS NULL OR to_regnamespace('strict_post') IS NOT NULL
    OR to_regnamespace('strict_settle') IS NOT NULL
    OR to_regprocedure('public.strict_settle_ready()') IS NOT NULL
    OR to_regprocedure('public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb)') IS NOT NULL
    OR to_regnamespace('strict_prepare') IS NOT NULL
    OR to_regprocedure('public.strict_prepare_ready()') IS NOT NULL
    OR to_regprocedure('public.strict_prepare_command(text,text,text,integer,text,bigint,text,jsonb)') IS NOT NULL
    OR EXISTS(SELECT FROM public.retired_idempotency_keys) OR EXISTS(SELECT FROM public.no_cash_releases)
    OR EXISTS(SELECT FROM public.cash_resolutions) OR EXISTS(SELECT FROM public.intent_authority)
    OR EXISTS(SELECT FROM public.practice_attempts) OR EXISTS(SELECT FROM public.practice_inspections)
    OR EXISTS(SELECT FROM public.practice_witnesses) OR EXISTS(SELECT FROM public.kitchen_tickets)
    OR EXISTS(SELECT FROM public.menu_changes)
    OR EXISTS(SELECT FROM public.station_devices WHERE print_enabled OR price_editor)
 THEN RAISE EXCEPTION 'Expected clean enrolled B0 sibling fixture without B1 or B2a'; END IF;
END $$;
CREATE SCHEMA strict_post;
REVOKE ALL ON SCHEMA strict_post FROM PUBLIC,taukei_app;
CREATE TABLE strict_post.marker (
 site_id text PRIMARY KEY REFERENCES strict_cash.marker(site_id),
 stage text NOT NULL CHECK(stage='opening-quote-prepare-post-b2b-v1'),
 CHECK(site_id='bakaris-synthetic')
);
INSERT INTO strict_post.marker VALUES('bakaris-synthetic','opening-quote-prepare-post-b2b-v1');
CREATE TRIGGER marker_immutable BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON strict_post.marker
 FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();

-- Current transaction permit is distinct from the immutable terminal outcome.
-- No ambient GUC, session token, or reusable authority is stored.
CREATE TABLE strict_post.permits (
 tx xid8 PRIMARY KEY,
 site_id text NOT NULL REFERENCES strict_post.marker(site_id),
 op text NOT NULL CHECK(op IN ('OPEN','FENCE','QUOTE','PREPARE','SETTLE')),
 scope jsonb NOT NULL,
 merchant_id text NOT NULL REFERENCES public.merchants(id) CHECK(merchant_id='merchant-bakaris-synthetic'),
 body jsonb NOT NULL,
 bearer_exp bigint NOT NULL CHECK(bearer_exp BETWEEN 1 AND 9007199254740991),
 quote_exp timestamptz,
 authorized_at timestamptz NOT NULL,
 CHECK((op IN ('PREPARE','SETTLE'))=(quote_exp IS NOT NULL))
);
CREATE TABLE strict_post.terminals (
 tx xid8 PRIMARY KEY REFERENCES strict_post.permits(tx),
 decided_at timestamptz NOT NULL,
 outcome text NOT NULL CHECK(outcome IN ('OPEN','FENCE','QUOTE','PREPARE','COMMITTED'))
);
CREATE TABLE strict_post.identities (
 site_id text NOT NULL REFERENCES strict_post.marker(site_id),
 canonical text NOT NULL,
 value text NOT NULL,
 kind text NOT NULL CHECK(kind IN ('OPEN_INTENT','SHIFT','QUOTE_REQUEST','PREPARE_INTENT')),
 tx xid8 NOT NULL REFERENCES strict_post.permits(tx),
 PRIMARY KEY(site_id,canonical),
 CHECK(canonical=lower(value)),
 CHECK(value ~ '^[a-zA-Z0-9_-]{1,100}$'),
 CHECK(kind='SHIFT' OR value ~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$')
);
CREATE TABLE strict_post.openings (
 site_id text NOT NULL,
 intent_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_post.permits(tx),
 PRIMARY KEY(site_id,intent_id),
 FOREIGN KEY(site_id,intent_id) REFERENCES public.practice_opening_intents(site_id,intent_id)
);
CREATE TABLE strict_post.quotes (
 site_id text NOT NULL, request_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_post.permits(tx),
 opening_intent uuid NOT NULL,
 scope jsonb NOT NULL, merchant_id text NOT NULL REFERENCES public.merchants(id) CHECK(merchant_id='merchant-bakaris-synthetic'),
 shift_id text NOT NULL REFERENCES public.shifts(id),
 cart jsonb NOT NULL, snapshot jsonb NOT NULL,
 expires_at timestamptz NOT NULL, total_sen integer NOT NULL CHECK(total_sen>0),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[a-f0-9]{64}$'),
 PRIMARY KEY(site_id,request_id),
 FOREIGN KEY(site_id,request_id) REFERENCES public.station_quotes(site_id,request_id),
 FOREIGN KEY(site_id,opening_intent) REFERENCES strict_post.openings(site_id,intent_id)
);
CREATE TABLE strict_post.intents (
 site_id text NOT NULL, intent_id uuid NOT NULL, request_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_post.permits(tx),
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
 -- Immutable intent history is separate from the unresolved claim.
 -- B1's one-ever constraint remains unchanged in the independent B1 schema.
 UNIQUE(site_id,outlet_id,intent_id,request_id),
 FOREIGN KEY(site_id,request_id) REFERENCES strict_post.quotes(site_id,request_id)
);
CREATE TABLE strict_post.active_claims (
 site_id text NOT NULL, outlet_id text NOT NULL, intent_id uuid NOT NULL, request_id uuid NOT NULL,
 tx xid8 NOT NULL UNIQUE REFERENCES strict_post.permits(tx),
 PRIMARY KEY(site_id,outlet_id), UNIQUE(site_id,intent_id), UNIQUE(site_id,request_id),
 FOREIGN KEY(site_id,outlet_id,intent_id,request_id)
   REFERENCES strict_post.intents(site_id,outlet_id,intent_id,request_id)
);

-- The SETTLE transaction is distinct from the original immutable PREPARE.
CREATE TABLE strict_post.ledger (
 tx xid8 PRIMARY KEY REFERENCES strict_post.permits(tx),
 prepare_tx xid8 NOT NULL UNIQUE REFERENCES strict_post.permits(tx),
 site_id text NOT NULL, outlet_id text NOT NULL, intent_id uuid NOT NULL, request_id uuid NOT NULL,
 scope jsonb NOT NULL, merchant_id text NOT NULL REFERENCES public.merchants(id),
 shift_id text NOT NULL REFERENCES public.shifts(id),
 quote_fingerprint text NOT NULL, helper_fingerprint text NOT NULL,
 total_sen integer NOT NULL, tendered_sen integer NOT NULL, change_sen integer NOT NULL,
 checkout_id text NOT NULL UNIQUE REFERENCES public.checkouts(id),
 order_id uuid NOT NULL UNIQUE REFERENCES public.orders(id),
 sale_id uuid NOT NULL UNIQUE REFERENCES public.orders(sale_id),
 payment_id uuid NOT NULL UNIQUE REFERENCES public.payments(id),
 receipt_id uuid NOT NULL UNIQUE REFERENCES public.receipts(id),
 event_id uuid NOT NULL UNIQUE REFERENCES public.outbox_events(id),
 order_number bigint NOT NULL, receipt_number bigint NOT NULL, business_date date NOT NULL,
 sale_at timestamptz NOT NULL, posted_at timestamptz NOT NULL, result jsonb NOT NULL,
 UNIQUE(site_id,intent_id), UNIQUE(site_id,request_id),
 FOREIGN KEY(site_id,outlet_id,intent_id,request_id) REFERENCES strict_post.intents(site_id,outlet_id,intent_id,request_id),
 CHECK(tx<>prepare_tx AND checkout_id=request_id::text AND posted_at>=sale_at),
 CHECK(total_sen>0 AND tendered_sen>=total_sen AND change_sen=tendered_sen-total_sen)
);
-- Exact actual row evidence, including both OLD and NEW for the only update.
CREATE TABLE strict_post.write_marks (
 tx xid8 NOT NULL REFERENCES strict_post.permits(tx),
 kind text NOT NULL, action text NOT NULL CHECK(action IN ('INSERT','UPDATE','DELETE')),
 row_key jsonb NOT NULL, old_row jsonb, new_row jsonb,
 PRIMARY KEY(tx,kind,action,row_key),
 CHECK((action='INSERT' AND old_row IS NULL AND new_row IS NOT NULL)
    OR (action='DELETE' AND old_row IS NOT NULL AND new_row IS NULL)
    OR (action='UPDATE' AND old_row IS NOT NULL AND new_row IS NOT NULL))
);

CREATE FUNCTION strict_post.exact_keys(v jsonb, keys text[]) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT CASE WHEN jsonb_typeof(v)='object' THEN
    (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(v) k)
      IS NOT DISTINCT FROM (SELECT array_agg(k ORDER BY k) FROM unnest(keys) k)
 ELSE false END
$$;
CREATE FUNCTION strict_post.valid_id(v jsonb, uuid_only boolean) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT coalesce(jsonb_typeof(v)='string' AND (v#>>'{}') ~ CASE WHEN uuid_only
    THEN '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$' ELSE '^[a-zA-Z0-9_-]{1,100}$' END,false)
$$;
CREATE FUNCTION strict_post.valid_sen(v jsonb, lo bigint, hi bigint) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT CASE WHEN jsonb_typeof(v)='number' AND (v#>>'{}') ~ '^[0-9]{1,10}$'
   THEN (v#>>'{}')::bigint BETWEEN lo AND hi ELSE false END
$$;
CREATE FUNCTION strict_post.valid_cart(items jsonb) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,strict_post SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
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
CREATE FUNCTION strict_post.check_expiry(exp bigint) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
BEGIN
 IF exp IS NULL OR exp NOT BETWEEN 1 AND 9007199254740991 OR extract(epoch FROM clock_timestamp())>=exp
 THEN RAISE EXCEPTION 'INVALID_SESSION'; END IF;
END $$;

CREATE FUNCTION strict_post.quote_digest(scope jsonb, merchant_id text, rid uuid, shift_id text, cart jsonb, snapshot jsonb) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT encode(sha256(convert_to(jsonb_build_array('strict-post-quote-v3',scope||jsonb_build_object('merchantId',merchant_id),rid,shift_id,cart,snapshot)::text,'UTF8')),'hex')
$$;
CREATE FUNCTION strict_post.basket_for(cart jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_agg(jsonb_build_object('productId',i->'productId','quantity',i->'quantity','modifierIds',i->'modifiers') ORDER BY n)
 FROM jsonb_array_elements(cart->'items') WITH ORDINALITY a(i,n)
$$;
CREATE FUNCTION strict_post.lines_for(snapshot jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_agg(jsonb_build_object('productId',i->'id','name',i->'name','quantity',i->'quantity','modifiers',i->'modifiers',
   'lineNumber',n,'lineTotalSen',i->'lineSen','unitPriceSen',(i->>'lineSen')::int/(i->>'quantity')::int) ORDER BY n)
 FROM jsonb_array_elements(snapshot->'items') WITH ORDINALITY a(i,n)
$$;
CREATE FUNCTION strict_post.helper_digest(rid uuid,basket jsonb,tender integer) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT encode(sha256(convert_to(jsonb_build_array(rid,basket,tender)::text,'UTF8')),'hex')
$$;

-- Validate snapshot against the exact ordered request and numerical authority,
-- not today's catalog nor a same-total sibling. Helper remains pinned.
CREATE FUNCTION strict_post.valid_snapshot(cart jsonb, snapshot jsonb, scope jsonb, rid uuid, shift_id text) RETURNS boolean
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,strict_post SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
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

CREATE FUNCTION strict_post.live_quote_matches(q strict_post.quotes) RETURNS boolean
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE pid text; mid text; item jsonb; mod jsonb; n int:=0; k int;
 p public.menu_items%ROWTYPE; m public.modifiers%ROWTYPE; category text; l jsonb;
 unit_sen bigint; total bigint:=0;
BEGIN
 -- Deterministically lock every selected existing row/relation; in this static
 -- fixture absent selected rows prohibit a new settle, not a range-lock claim.
 FOR pid IN SELECT DISTINCT value->>'productId' FROM jsonb_array_elements(q.cart->'items') ORDER BY 1 LOOP
  PERFORM FROM public.menu_items WHERE id=pid FOR SHARE;
  IF NOT FOUND THEN RETURN false; END IF;
  PERFORM FROM public.outlet_products WHERE outlet_id=q.scope->>'outletId' AND product_id=pid FOR SHARE;
  IF NOT FOUND THEN RETURN false; END IF;
 END LOOP;
 FOR mid IN SELECT DISTINCT choice.value #>> '{}' FROM jsonb_array_elements(q.cart->'items') i
   CROSS JOIN LATERAL jsonb_array_elements(i.value->'modifiers') choice ORDER BY 1 LOOP
  PERFORM FROM public.modifiers WHERE id=mid FOR SHARE;
  IF NOT FOUND THEN RETURN false; END IF;
 END LOOP;
 FOR pid,mid IN SELECT DISTINCT i.value->>'productId',choice.value #>> '{}' FROM jsonb_array_elements(q.cart->'items') i
   CROSS JOIN LATERAL jsonb_array_elements(i.value->'modifiers') choice ORDER BY 1,2 LOOP
  PERFORM FROM public.product_modifiers WHERE product_id=pid AND modifier_id=mid FOR SHARE;
  IF NOT FOUND THEN RETURN false; END IF;
 END LOOP;
 FOR item IN SELECT value FROM jsonb_array_elements(q.cart->'items') LOOP
  l:=q.snapshot->'items'->n; n:=n+1;
  SELECT * INTO p FROM public.menu_items WHERE id=item->>'productId';
  IF NOT FOUND OR NOT p.active OR p.name IS DISTINCT FROM l->>'name' OR p.price_sen IS DISTINCT FROM (l->>'priceSen')::int THEN RETURN false; END IF;
  SELECT x.category INTO category FROM public.outlet_products x WHERE x.outlet_id=q.scope->>'outletId' AND x.product_id=p.id;
  IF NOT FOUND OR category IS DISTINCT FROM l->>'category' THEN RETURN false; END IF;
  unit_sen:=p.price_sen; k:=0;
  FOR mod IN SELECT value FROM jsonb_array_elements(item->'modifiers') LOOP
   SELECT * INTO m FROM public.modifiers WHERE id=mod #>> '{}';
   IF NOT FOUND OR NOT m.active OR jsonb_build_object('id',m.id,'name',m.name,'priceSen',m.price_sen)
      IS DISTINCT FROM l->'modifiers'->k THEN RETURN false; END IF;
   k:=k+1; unit_sen:=unit_sen+m.price_sen::bigint;
  END LOOP;
  IF unit_sen*(item->>'quantity')::bigint IS DISTINCT FROM (l->>'lineSen')::bigint THEN RETURN false; END IF;
  total:=total+unit_sen*(item->>'quantity')::bigint;
 END LOOP;
 RETURN total=q.total_sen;
END $$;

CREATE FUNCTION strict_post.opening_scope(o public.practice_opening_intents) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_build_object('installationId',o.site_id,'outletId',o.outlet_id,'staffId',o.staff_id,
  'sessionVersion',o.session_version,'deviceFingerprint',o.device_fingerprint)
$$;

-- Canonical marks use the actual persisted row identity and actual OLD/NEW.
CREATE FUNCTION strict_post.mark_key(kind text,j jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT CASE kind
  WHEN 'active_claims' THEN jsonb_build_array(j->'site_id',j->'outlet_id',j->'intent_id',j->'request_id',j->'tx')
  WHEN 'order_items' THEN jsonb_build_array(j->'order_id',j->'line_number')
  WHEN 'payment_allocations' THEN jsonb_build_array(j->'payment_id',j->'order_id')
  WHEN 'checkout_requests' THEN jsonb_build_array(j->'idempotency_key')
  WHEN 'practice_receipts' THEN jsonb_build_array(j->'site_id',j->'request_id')
  WHEN 'station_print_pairs' THEN jsonb_build_array(j->'site_id',j->'request_id')
  WHEN 'kitchen_tickets' THEN jsonb_build_array(j->'order_id')
  WHEN 'ledger' THEN jsonb_build_array(j->'tx')
  ELSE jsonb_build_array(j->'id') END
$$;
CREATE FUNCTION strict_post.mark(kind text,action text,o jsonb,n jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,strict_post SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_build_object('kind',kind,'action',action,'row_key',mark_key(kind,coalesce(n,o)),'old_row',o,'new_row',n)
$$;
CREATE FUNCTION strict_post.marks_match(t xid8,expected jsonb) RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,strict_post SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT (SELECT coalesce(jsonb_agg(to_jsonb(m)-'tx' ORDER BY (to_jsonb(m)-'tx')::text),'[]'::jsonb)
  FROM write_marks m WHERE m.tx=t)=(SELECT coalesce(jsonb_agg(v ORDER BY v::text),'[]'::jsonb) FROM jsonb_array_elements(expected) v)
$$;
CREATE FUNCTION strict_post.claim_row(i strict_post.intents) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_build_object('site_id',i.site_id,'outlet_id',i.outlet_id,'intent_id',i.intent_id,'request_id',i.request_id,'tx',i.tx)
$$;

-- Historical posting validation uses the original quote, never today's menu,
-- bearer generation, quote time or device revocation.
CREATE FUNCTION strict_post.valid_ledger(l strict_post.ledger) RETURNS boolean
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE i strict_post.intents%ROWTYPE; q strict_post.quotes%ROWTYPE; p strict_post.permits%ROWTYPE;
 c public.checkouts%ROWTYPE; o public.orders%ROWTYPE; pay public.payments%ROWTYPE;
 r public.receipts%ROWTYPE; a public.payment_allocations%ROWTYPE; req public.checkout_requests%ROWTYPE;
 pr public.practice_receipts%ROWTYPE; e public.outbox_events%ROWTYPE; k public.kitchen_tickets%ROWTYPE;
 pair public.station_print_pairs%ROWTYPE;
 raw jsonb; expected jsonb; actual jsonb;
BEGIN
 SELECT * INTO i FROM strict_post.intents WHERE (site_id,intent_id)=(l.site_id,l.intent_id);
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT * INTO q FROM strict_post.quotes WHERE (site_id,request_id)=(i.site_id,i.request_id);
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT * INTO p FROM strict_post.permits WHERE tx=l.tx;
 IF NOT FOUND OR p.op<>'SETTLE' OR l.prepare_tx IS DISTINCT FROM i.tx OR l.tx=i.tx
  OR (l.site_id,l.outlet_id,l.request_id,l.scope,l.merchant_id,l.shift_id,l.quote_fingerprint,l.helper_fingerprint,l.total_sen,l.tendered_sen,l.change_sen)
     IS DISTINCT FROM (i.site_id,i.outlet_id,i.request_id,i.scope,i.merchant_id,i.shift_id,i.quote_fingerprint,i.helper_fingerprint,i.total_sen,i.tendered_sen,i.change_sen)
  OR p.site_id<>l.site_id OR p.scope IS DISTINCT FROM l.scope OR p.merchant_id<>l.merchant_id
  OR p.body IS DISTINCT FROM jsonb_build_object('intentId',i.intent_id,'requestId',i.request_id,'shiftId',i.shift_id,
    'quoteFingerprint',i.quote_fingerprint,'totalSen',i.total_sen,'tenderedSen',i.tendered_sen,'changeSen',i.change_sen,'expectedScope',i.scope)
  OR p.quote_exp IS DISTINCT FROM q.expires_at OR l.checkout_id<>i.request_id::text
  OR l.sale_at<p.authorized_at OR l.sale_at<i.prepared_at OR l.posted_at<l.sale_at
  OR l.posted_at>=q.expires_at OR extract(epoch FROM l.posted_at)>=p.bearer_exp THEN RETURN false; END IF;
 SELECT * INTO c FROM public.checkouts WHERE id=l.checkout_id;
 IF NOT FOUND OR (c.staff_id,c.shift_id,c.outlet_id,c.merchant_id,c.status,c.order_id,c.business_date,c.created_at,c.paid_at)
  IS DISTINCT FROM (l.scope->>'staffId',l.shift_id,l.outlet_id,l.merchant_id,'paid'::text,l.order_id,l.business_date,l.sale_at,l.sale_at)
 THEN RETURN false; END IF;
 SELECT * INTO o FROM public.orders WHERE id=l.order_id;
 IF NOT FOUND OR (o.sale_id,o.checkout_id,o.order_number,o.staff_id,o.shift_id,o.outlet_id,o.merchant_id,o.status,o.revision,o.total_sen,o.business_date,o.created_at)
  IS DISTINCT FROM (l.sale_id,l.checkout_id,l.order_number,l.scope->>'staffId',l.shift_id,l.outlet_id,l.merchant_id,'paid'::text,1,l.total_sen,l.business_date,l.sale_at)
  OR l.business_date IS DISTINCT FROM public.taukei_business_date(l.sale_at) THEN RETURN false; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('lineNumber',x.line_number,'productId',x.product_id,'name',x.product_name,
  'base',x.unit_base_price_sen,'quantity',x.quantity,'modifiers',x.modifiers,'lineTotalSen',x.line_total_sen) ORDER BY x.line_number),'[]'::jsonb)
  INTO actual FROM public.order_items x WHERE x.order_id=l.order_id;
 SELECT coalesce(jsonb_agg(jsonb_build_object('lineNumber',n,'productId',v->'id','name',v->'name',
  'base',v->'priceSen','quantity',v->'quantity','modifiers',v->'modifiers','lineTotalSen',v->'lineSen') ORDER BY n),'[]'::jsonb)
  INTO expected FROM jsonb_array_elements(q.snapshot->'items') WITH ORDINALITY a(v,n);
 IF actual IS DISTINCT FROM expected THEN RETURN false; END IF;
 SELECT * INTO pay FROM public.payments WHERE id=l.payment_id;
 IF NOT FOUND OR (pay.sale_id,pay.checkout_id,pay.method,pay.total_sen,pay.tendered_sen,pay.change_sen,pay.status,pay.created_at)
  IS DISTINCT FROM (l.sale_id,l.checkout_id,'cash'::text,l.total_sen,l.tendered_sen,l.change_sen,'settled'::text,l.sale_at)
  OR (SELECT count(*) FROM public.payments WHERE checkout_id=l.checkout_id)<>1 THEN RETURN false; END IF;
 SELECT * INTO a FROM public.payment_allocations WHERE payment_id=l.payment_id AND order_id=l.order_id;
 IF NOT FOUND OR a.amount_sen<>l.total_sen OR (SELECT count(*) FROM public.payment_allocations WHERE payment_id=l.payment_id OR order_id=l.order_id)<>1 THEN RETURN false; END IF;
 SELECT * INTO r FROM public.receipts WHERE id=l.receipt_id;
 IF NOT FOUND OR (r.payment_id,r.order_id,r.receipt_number,r.total_sen,r.issued_at) IS DISTINCT FROM
 (l.payment_id,l.order_id,l.receipt_number,l.total_sen,l.sale_at) THEN RETURN false; END IF;
 raw:=jsonb_build_object('saleId',l.sale_id::text,'receiptId',l.receipt_id::text,'orderId',l.order_id::text,
  'orderNumber',l.order_number::text,'businessDate',l.business_date::text,'totalSen',l.total_sen,'tenderedSen',l.tendered_sen,'changeSen',l.change_sen,'status','paid','lines',i.expected_lines);
 IF l.result IS DISTINCT FROM raw||jsonb_build_object('installationId',l.site_id,'outletId',l.outlet_id,'requestId',l.request_id,'shiftId',l.shift_id,'practice',true)
 THEN RETURN false; END IF;
 SELECT * INTO req FROM public.checkout_requests WHERE idempotency_key=l.request_id::text;
 IF NOT FOUND OR (req.checkout_id,req.staff_id,req.outlet_id,req.merchant_id,req.payload_fingerprint,req.response,req.created_at)
 IS DISTINCT FROM (l.checkout_id,l.scope->>'staffId',l.outlet_id,l.merchant_id,l.helper_fingerprint,raw,l.sale_at)
 OR (SELECT count(*) FROM public.checkout_requests WHERE checkout_id=l.checkout_id)<>1 THEN RETURN false; END IF;
 SELECT * INTO pr FROM public.practice_receipts WHERE site_id=l.site_id AND request_id=l.request_id;
 IF NOT FOUND OR pr.result IS DISTINCT FROM l.result THEN RETURN false; END IF;
 SELECT * INTO e FROM public.outbox_events WHERE id=l.event_id;
 expected:=jsonb_build_object('schemaVersion',1,'type','order.updated','eventId',l.event_id::text,
  'orderId',l.order_id::text,'saleId',l.sale_id::text,'checkoutId',l.checkout_id,'revision',1,'status','paid',
  'createdAt',to_char(l.sale_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
 IF NOT FOUND OR (e.job_id,e.order_id,e.sale_id,e.topic,e.revision,e.payload,e.status,e.attempts,e.available_at,e.created_at)
 IS DISTINCT FROM ('order.updated:'||l.order_id::text||':1',l.order_id,l.sale_id,'order.updated'::text,1,expected,'pending'::text,0,l.sale_at,l.sale_at)
 OR e.claimed_at IS NOT NULL OR e.claimed_by IS NOT NULL OR e.published_at IS NOT NULL OR e.last_error IS NOT NULL
 OR (SELECT count(*) FROM public.outbox_events WHERE order_id=l.order_id OR sale_id=l.sale_id)<>1 THEN RETURN false; END IF;
 SELECT * INTO k FROM public.kitchen_tickets WHERE order_id=l.order_id;
 IF NOT FOUND OR (k.installation_id,k.merchant_id,k.outlet_id,k.revision) IS DISTINCT FROM (l.site_id,l.merchant_id,l.outlet_id,0)
 OR k.event_id IS NOT NULL OR k.stage IS NOT NULL OR k.event_payload IS NOT NULL THEN RETURN false; END IF;
 SELECT * INTO pair FROM public.station_print_pairs WHERE site_id=l.site_id AND request_id=l.request_id;
 IF NOT FOUND OR (pair.receipt_id,pair.order_id,pair.event_id) IS DISTINCT FROM (l.receipt_id,l.order_id,l.event_id)
 OR pair.claimed_at IS NOT NULL THEN RETURN false; END IF;
 RETURN true;
END $$;

CREATE FUNCTION strict_post.posting_marks(l strict_post.ledger) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT coalesce(jsonb_agg(v),'[]'::jsonb) FROM (
  SELECT strict_post.mark('checkouts','INSERT',NULL,to_jsonb(c)||jsonb_build_object('status','pending','order_id',NULL,'paid_at',NULL)) v FROM public.checkouts c WHERE c.id=l.checkout_id
  UNION ALL SELECT strict_post.mark('checkouts','UPDATE',to_jsonb(c)||jsonb_build_object('status','pending','order_id',NULL,'paid_at',NULL),to_jsonb(c)) FROM public.checkouts c WHERE c.id=l.checkout_id
  UNION ALL SELECT strict_post.mark('orders','INSERT',NULL,to_jsonb(o)) FROM public.orders o WHERE o.id=l.order_id
  UNION ALL SELECT strict_post.mark('order_items','INSERT',NULL,to_jsonb(x)) FROM public.order_items x WHERE x.order_id=l.order_id
  UNION ALL SELECT strict_post.mark('payments','INSERT',NULL,to_jsonb(x)) FROM public.payments x WHERE x.id=l.payment_id
  UNION ALL SELECT strict_post.mark('payment_allocations','INSERT',NULL,to_jsonb(x)) FROM public.payment_allocations x WHERE x.payment_id=l.payment_id AND x.order_id=l.order_id
  UNION ALL SELECT strict_post.mark('receipts','INSERT',NULL,to_jsonb(x)) FROM public.receipts x WHERE x.id=l.receipt_id
  UNION ALL SELECT strict_post.mark('checkout_requests','INSERT',NULL,to_jsonb(x)) FROM public.checkout_requests x WHERE x.idempotency_key=l.request_id::text
  UNION ALL SELECT strict_post.mark('practice_receipts','INSERT',NULL,to_jsonb(x)) FROM public.practice_receipts x WHERE (x.site_id,x.request_id)=(l.site_id,l.request_id)
  UNION ALL SELECT strict_post.mark('outbox_events','INSERT',NULL,to_jsonb(x)) FROM public.outbox_events x WHERE x.id=l.event_id
  UNION ALL SELECT strict_post.mark('kitchen_tickets','INSERT',NULL,to_jsonb(x)) FROM public.kitchen_tickets x WHERE x.order_id=l.order_id
  UNION ALL SELECT strict_post.mark('station_print_pairs','INSERT',NULL,to_jsonb(x)) FROM public.station_print_pairs x WHERE (x.site_id,x.request_id)=(l.site_id,l.request_id)
  UNION ALL SELECT strict_post.mark('ledger','INSERT',NULL,to_jsonb(l))
  UNION ALL SELECT strict_post.mark('active_claims','DELETE',strict_post.claim_row(i),NULL) FROM strict_post.intents i WHERE i.tx=l.prepare_tx
 ) rows
$$;

CREATE FUNCTION strict_post.valid_transition(p_tx xid8) RETURNS boolean
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_post.permits%ROWTYPE; t strict_post.terminals%ROWTYPE;
 o public.practice_opening_intents%ROWTYPE; sh public.shifts%ROWTYPE;
 q strict_post.quotes%ROWTYPE; sq public.station_quotes%ROWTYPE; i strict_post.intents%ROWTYPE;
 ids jsonb; expected jsonb; marks jsonb:='[]'::jsonb; no integer; nq integer; ni integer; nl integer; l strict_post.ledger%ROWTYPE;
BEGIN
 SELECT * INTO p FROM strict_post.permits WHERE tx=p_tx;
 IF NOT FOUND THEN RETURN false; END IF;
 SELECT * INTO t FROM strict_post.terminals WHERE tx=p_tx;
 IF NOT FOUND OR t.outcome IS DISTINCT FROM (CASE WHEN p.op='SETTLE' THEN 'COMMITTED' ELSE p.op END) OR t.decided_at<p.authorized_at OR extract(epoch FROM t.decided_at)>=p.bearer_exp OR
  (p.quote_exp IS NOT NULL AND t.decided_at>=p.quote_exp) THEN RETURN false; END IF;
 IF p.site_id IS DISTINCT FROM p.scope->>'installationId' OR p.scope IS DISTINCT FROM p.body->'expectedScope'
 OR p.scope->>'outletId' IS DISTINCT FROM 'outlet-bakaris-synthetic'
 OR p.scope->>'staffId' IS DISTINCT FROM 'clerk-bakaris-synthetic' OR p.merchant_id<>'merchant-bakaris-synthetic' THEN RETURN false; END IF;
 SELECT count(*) INTO no FROM strict_post.openings WHERE tx=p_tx;
 SELECT count(*) INTO nq FROM strict_post.quotes WHERE tx=p_tx;
 SELECT count(*) INTO ni FROM strict_post.intents WHERE tx=p_tx;
 SELECT count(*) INTO nl FROM strict_post.ledger WHERE tx=p_tx;
 SELECT coalesce(jsonb_agg(jsonb_build_array(kind,value) ORDER BY kind),'[]'::jsonb) INTO ids
 FROM strict_post.identities WHERE tx=p_tx AND site_id=p.site_id;
 IF p.op IN ('OPEN','FENCE') THEN
  IF (no,nq,ni,nl)<>(1,0,0,0) THEN RETURN false; END IF;
  SELECT a.* INTO o FROM strict_post.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.tx=p_tx;
  IF NOT FOUND OR o.intent_id::text IS DISTINCT FROM p.body->>'intentId' OR o.shift_id IS DISTINCT FROM p.body->>'shiftId'
   OR o.opening_sen IS DISTINCT FROM (p.body->>'openingSen')::int OR strict_post.opening_scope(o) IS DISTINCT FROM p.scope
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
  IF (no,nq,ni,nl)<>(0,1,0,0) THEN RETURN false; END IF;
  SELECT * INTO q FROM strict_post.quotes WHERE tx=p_tx;
  SELECT * INTO sq FROM public.station_quotes WHERE site_id=q.site_id AND request_id=q.request_id;
  IF NOT FOUND OR q.site_id<>p.site_id OR q.request_id::text IS DISTINCT FROM p.body->>'requestId'
   OR q.scope IS DISTINCT FROM p.scope OR q.merchant_id<>p.merchant_id OR q.shift_id IS DISTINCT FROM p.body->>'shiftId'
   OR q.cart IS DISTINCT FROM p.body-'expectedScope' OR q.cart IS DISTINCT FROM sq.cart OR q.snapshot IS DISTINCT FROM sq.snapshot
   OR sq.shift_key<>q.shift_id OR sq.actor_id IS DISTINCT FROM p.scope->>'staffId'
   OR sq.fingerprint IS DISTINCT FROM p.scope->>'deviceFingerprint'
   OR NOT strict_post.valid_snapshot(q.cart,q.snapshot,q.scope,q.request_id,q.shift_id)
   OR q.total_sen IS DISTINCT FROM (q.snapshot->>'totalSen')::int
   OR q.expires_at IS DISTINCT FROM (q.snapshot->>'expiresAt')::timestamptz
   OR q.expires_at<=t.decided_at OR q.fingerprint IS DISTINCT FROM strict_post.quote_digest(q.scope,q.merchant_id,q.request_id,q.shift_id,q.cart,q.snapshot)
   THEN RETURN false; END IF;
  SELECT a.* INTO o FROM strict_post.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.site_id=q.site_id AND x.intent_id=q.opening_intent;
  IF NOT FOUND OR o.decision<>'COMMITTED' OR o.shift_id<>q.shift_id OR strict_post.opening_scope(o) IS DISTINCT FROM q.scope
   THEN RETURN false; END IF;
  expected:=jsonb_build_array(jsonb_build_array('QUOTE_REQUEST',q.request_id::text));
 ELSIF p.op='PREPARE' THEN
  IF (no,nq,ni,nl)<>(0,0,1,0) THEN RETURN false; END IF;
  SELECT * INTO i FROM strict_post.intents WHERE tx=p_tx;
  SELECT * INTO q FROM strict_post.quotes WHERE site_id=i.site_id AND request_id=i.request_id;
  IF NOT FOUND OR i.site_id<>p.site_id OR i.intent_id::text IS DISTINCT FROM p.body->>'intentId'
   OR i.request_id::text IS DISTINCT FROM p.body->>'requestId' OR i.shift_id IS DISTINCT FROM p.body->>'shiftId'
   OR i.scope IS DISTINCT FROM p.scope OR i.scope IS DISTINCT FROM q.scope
   OR i.merchant_id<>p.merchant_id OR i.merchant_id<>q.merchant_id OR i.shift_id<>q.shift_id
   OR i.outlet_id IS DISTINCT FROM p.scope->>'outletId' OR i.quote_fingerprint IS DISTINCT FROM p.body->>'quoteFingerprint'
   OR i.quote_fingerprint<>q.fingerprint OR i.total_sen IS DISTINCT FROM (p.body->>'totalSen')::int OR i.total_sen<>q.total_sen
   OR i.tendered_sen IS DISTINCT FROM (p.body->>'tenderedSen')::int OR i.change_sen IS DISTINCT FROM (p.body->>'changeSen')::int
   OR i.basket IS DISTINCT FROM strict_post.basket_for(q.cart)
   OR i.expected_lines IS DISTINCT FROM strict_post.lines_for(q.snapshot)
   OR i.helper_fingerprint IS DISTINCT FROM strict_post.helper_digest(i.request_id,i.basket,i.tendered_sen)
   OR p.quote_exp IS DISTINCT FROM q.expires_at OR i.prepared_at>t.decided_at OR i.prepared_at>=q.expires_at
   THEN RETURN false; END IF;
  marks:=jsonb_build_array(strict_post.mark('active_claims','INSERT',NULL,strict_post.claim_row(i)));
  expected:=jsonb_build_array(jsonb_build_array('PREPARE_INTENT',i.intent_id::text));
 ELSIF p.op='SETTLE' THEN
  IF (no,nq,ni,nl)<>(0,0,0,1) THEN RETURN false; END IF;
  SELECT * INTO l FROM strict_post.ledger WHERE tx=p_tx;
  IF NOT FOUND OR strict_post.valid_ledger(l) IS NOT TRUE OR l.posted_at>t.decided_at THEN RETURN false; END IF;
  expected:='[]'::jsonb;
  marks:=strict_post.posting_marks(l);
 ELSE RETURN false;
 END IF;
 RETURN strict_post.marks_match(p_tx,marks) AND ids=expected AND (SELECT count(*) FROM strict_post.identities WHERE tx=p_tx)=jsonb_array_length(expected);
END $$;

-- Historical cardinality/anti-joins, independent of current revocation/expiry.
CREATE FUNCTION strict_post.valid_state() RETURNS boolean
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT NOT EXISTS(SELECT FROM strict_post.permits p WHERE strict_post.valid_transition(p.tx) IS NOT TRUE)
 AND (SELECT count(*) FROM strict_post.permits)=(SELECT count(*) FROM strict_post.terminals)
 AND NOT EXISTS(SELECT FROM public.practice_opening_intents o LEFT JOIN strict_post.openings x USING(site_id,intent_id) WHERE x.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.shifts s LEFT JOIN public.practice_opening_intents o ON o.committed_shift_id=s.id
    WHERE o.intent_id IS NULL)
 AND NOT EXISTS(SELECT FROM public.station_quotes q LEFT JOIN strict_post.quotes x USING(site_id,request_id) WHERE x.tx IS NULL)
 -- Historical preparation is immutable. It is either exactly claimed or
 -- exactly posted and released atomically; never both/neither.
 AND NOT EXISTS(SELECT FROM strict_post.intents i LEFT JOIN strict_post.active_claims a
   ON (i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)=(a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)
   LEFT JOIN strict_post.ledger l ON (i.site_id,i.intent_id,i.request_id,i.tx)=(l.site_id,l.intent_id,l.request_id,l.prepare_tx)
   WHERE (a.intent_id IS NULL)=(l.intent_id IS NULL))
 AND NOT EXISTS(SELECT FROM strict_post.active_claims a LEFT JOIN strict_post.intents i
   ON (i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)=(a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)
   WHERE i.intent_id IS NULL)
 AND NOT EXISTS(SELECT FROM strict_post.ledger l LEFT JOIN strict_post.intents i
   ON (i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)=(l.site_id,l.outlet_id,l.intent_id,l.request_id,l.prepare_tx)
   WHERE i.intent_id IS NULL OR strict_post.valid_ledger(l) IS NOT TRUE)
 -- Each real financial row belongs to exactly one validated posting.
 AND NOT EXISTS(SELECT FROM public.checkouts c LEFT JOIN strict_post.ledger l ON l.checkout_id=c.id WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.orders o LEFT JOIN strict_post.ledger l ON l.order_id=o.id WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.order_items x LEFT JOIN strict_post.ledger l ON l.order_id=x.order_id WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.payments x LEFT JOIN strict_post.ledger l ON l.payment_id=x.id WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.payment_allocations x LEFT JOIN strict_post.ledger l USING(payment_id,order_id) WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.receipts x LEFT JOIN strict_post.ledger l ON l.receipt_id=x.id WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.checkout_requests x LEFT JOIN strict_post.ledger l ON l.request_id::text=x.idempotency_key WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.practice_receipts x LEFT JOIN strict_post.ledger l USING(site_id,request_id) WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.outbox_events x LEFT JOIN strict_post.ledger l ON l.event_id=x.id WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.kitchen_tickets x LEFT JOIN strict_post.ledger l USING(order_id) WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.station_print_pairs x LEFT JOIN strict_post.ledger l USING(site_id,request_id) WHERE l.tx IS NULL)
 AND NOT EXISTS(SELECT FROM public.cash_intents) AND NOT EXISTS(SELECT FROM public.intent_authority)
 -- Legacy retirement is durable independently of checkout/sale rows. B2b
 -- only supports a genuinely fresh fixture, never an existing tombstone.
 AND NOT EXISTS(SELECT FROM public.retired_idempotency_keys)
 AND NOT EXISTS(SELECT FROM public.practice_abandonments)
 AND NOT EXISTS(SELECT FROM public.practice_attempts) AND NOT EXISTS(SELECT FROM public.practice_inspections)
 AND NOT EXISTS(SELECT FROM public.no_cash_releases) AND NOT EXISTS(SELECT FROM public.cash_resolutions)
 AND NOT EXISTS(SELECT FROM public.practice_witnesses) AND NOT EXISTS(SELECT FROM public.menu_changes)
$$;


-- All financial writes must be in an exact, still active SETTLE transaction.
-- Association checks below intentionally precede the stronger terminal oracle.
CREATE FUNCTION strict_post.guard_finance(p strict_post.permits, kind text,j jsonb) RETURNS void
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE i strict_post.intents%ROWTYPE; q strict_post.quotes%ROWTYPE;
 o public.orders%ROWTYPE; pay public.payments%ROWTYPE; v jsonb;
BEGIN
 SELECT x.* INTO i FROM strict_post.intents x JOIN strict_post.active_claims a
 ON (x.site_id,x.outlet_id,x.intent_id,x.request_id,x.tx)=(a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)
 WHERE x.site_id=p.site_id AND x.intent_id::text=p.body->>'intentId';
 IF NOT FOUND OR p.op<>'SETTLE' OR p.tx<>pg_current_xact_id() OR p.scope IS DISTINCT FROM i.scope
  OR p.merchant_id<>i.merchant_id OR p.body IS DISTINCT FROM jsonb_build_object(
   'intentId',i.intent_id,'requestId',i.request_id,'shiftId',i.shift_id,'quoteFingerprint',i.quote_fingerprint,
   'totalSen',i.total_sen,'tenderedSen',i.tendered_sen,'changeSen',i.change_sen,'expectedScope',i.scope)
  THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 SELECT * INTO q FROM strict_post.quotes WHERE (site_id,request_id)=(i.site_id,i.request_id);
 IF NOT FOUND OR p.quote_exp IS DISTINCT FROM q.expires_at THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 PERFORM strict_post.check_expiry(p.bearer_exp);
 IF clock_timestamp()>=p.quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 IF kind='checkouts' THEN
  IF (j->>'id',j->>'staff_id',j->>'shift_id',j->>'outlet_id',j->>'merchant_id',j->>'status')
   IS DISTINCT FROM (i.request_id::text,i.scope->>'staffId',i.shift_id,i.outlet_id,i.merchant_id,'pending'::text)
   OR j->>'order_id' IS NOT NULL OR j->>'paid_at' IS NOT NULL THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
  RETURN;
 END IF;
 IF kind='orders' THEN
  IF (j->>'checkout_id',j->>'staff_id',j->>'shift_id',j->>'outlet_id',j->>'merchant_id',j->>'status',(j->>'revision')::int,(j->>'total_sen')::int)
   IS DISTINCT FROM (i.request_id::text,i.scope->>'staffId',i.shift_id,i.outlet_id,i.merchant_id,'paid'::text,1,i.total_sen)
   OR NOT EXISTS(SELECT FROM strict_post.write_marks wm WHERE wm.tx=p.tx AND wm.kind='checkouts' AND wm.action='INSERT'
        AND wm.row_key=jsonb_build_array(i.request_id::text))
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
  RETURN;
 END IF;
 SELECT * INTO o FROM public.orders WHERE checkout_id=i.request_id::text;
 IF NOT FOUND THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 IF kind='order_items' THEN
  v:=q.snapshot->'items'->((j->>'line_number')::int-1);
  IF v IS NULL OR j->>'order_id' IS DISTINCT FROM o.id::text
   OR (j->>'product_id',j->>'product_name',j->'unit_base_price_sen',j->'quantity',j->'modifiers',j->'line_total_sen')
    IS DISTINCT FROM (v->>'id',v->>'name',v->'priceSen',v->'quantity',v->'modifiers',v->'lineSen')
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF kind='payments' THEN
  IF (j->>'sale_id',j->>'checkout_id',j->>'method',(j->>'total_sen')::int,(j->>'tendered_sen')::int,(j->>'change_sen')::int,j->>'status')
   IS DISTINCT FROM (o.sale_id::text,i.request_id::text,'cash'::text,i.total_sen,i.tendered_sen,i.change_sen,'settled'::text)
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF kind IN ('payment_allocations','receipts') THEN
  SELECT * INTO pay FROM public.payments WHERE sale_id=o.sale_id;
  IF NOT FOUND OR j->>'payment_id' IS DISTINCT FROM pay.id::text OR j->>'order_id' IS DISTINCT FROM o.id::text
   OR (CASE WHEN kind='receipts' THEN (j->>'total_sen')::int ELSE (j->>'amount_sen')::int END) IS DISTINCT FROM i.total_sen
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF kind='checkout_requests' THEN
  IF (j->>'idempotency_key',j->>'checkout_id',j->>'staff_id',j->>'outlet_id',j->>'merchant_id',j->>'payload_fingerprint')
    IS DISTINCT FROM (i.request_id::text,i.request_id::text,i.scope->>'staffId',i.outlet_id,i.merchant_id,i.helper_fingerprint)
   OR NOT EXISTS(SELECT FROM public.checkouts WHERE id=i.request_id::text AND status='paid' AND order_id=o.id)
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF kind='outbox_events' THEN
  IF (j->>'order_id',j->>'sale_id',j->>'status',j->>'topic',(j->>'revision')::int,(j->>'attempts')::int)
   IS DISTINCT FROM (o.id::text,o.sale_id::text,'pending'::text,'order.updated'::text,1,0)
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF kind='kitchen_tickets' THEN
  IF (j->>'order_id',j->>'installation_id',j->>'merchant_id',j->>'outlet_id',(j->>'revision')::int)
   IS DISTINCT FROM (o.id::text,i.site_id,i.merchant_id,i.outlet_id,0)
   OR j->>'event_id' IS NOT NULL OR j->>'stage' IS NOT NULL OR j->>'event_payload' IS NOT NULL
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF kind='practice_receipts' THEN
  IF (j->>'site_id',j->>'request_id',j->'result'->>'orderId',j->'result'->>'saleId')
    IS DISTINCT FROM (i.site_id,i.request_id::text,o.id::text,o.sale_id::text)
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF kind='station_print_pairs' THEN
  IF (j->>'site_id',j->>'request_id',j->>'order_id') IS DISTINCT FROM (i.site_id,i.request_id::text,o.id::text)
   OR j->>'claimed_at' IS NOT NULL
   OR NOT EXISTS(SELECT FROM public.receipts r JOIN public.outbox_events e USING(order_id)
        WHERE r.order_id=o.id AND r.id::text=j->>'receipt_id' AND e.id::text=j->>'event_id')
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSE RAISE EXCEPTION 'STRICT_POST_INTEGRITY';
 END IF;
END $$;

-- Every new business row requires a current, uncompleted matching permit.
-- The deferred guard below independently validates exact joins/cardinalities.
CREATE FUNCTION strict_post.guard_insert() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_post.permits%ROWTYPE; j jsonb:=to_jsonb(NEW); t xid8:=pg_current_xact_id();
BEGIN
 IF TG_TABLE_SCHEMA='strict_post' AND TG_TABLE_NAME='permits' THEN
  IF NEW.tx<>t OR NEW.authorized_at>clock_timestamp() THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
  PERFORM strict_post.check_expiry(NEW.bearer_exp);
  IF NEW.quote_exp IS NOT NULL AND clock_timestamp()>=NEW.quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  RETURN NEW;
 END IF;
 SELECT * INTO p FROM strict_post.permits WHERE tx=t;
 IF NOT FOUND OR EXISTS(SELECT FROM strict_post.terminals WHERE tx=t)
 THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 PERFORM strict_post.check_expiry(p.bearer_exp);
 IF p.quote_exp IS NOT NULL AND clock_timestamp()>=p.quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 IF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='shifts' THEN
  IF p.op<>'OPEN' OR NEW.id IS DISTINCT FROM p.body->>'shiftId' OR NEW.staff_id IS DISTINCT FROM p.scope->>'staffId'
    OR NEW.outlet_id IS DISTINCT FROM p.scope->>'outletId' OR NEW.opening_float_sen IS DISTINCT FROM (p.body->>'openingSen')::bigint
    OR NEW.closed_at IS NOT NULL THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='practice_opening_intents' THEN
  IF p.op NOT IN ('OPEN','FENCE') OR NEW.site_id<>p.site_id OR NEW.intent_id::text IS DISTINCT FROM p.body->>'intentId'
    OR NEW.shift_id IS DISTINCT FROM p.body->>'shiftId' OR NEW.opening_sen IS DISTINCT FROM (p.body->>'openingSen')::int
    OR strict_post.opening_scope(NEW) IS DISTINCT FROM p.scope
    OR NEW.decision IS DISTINCT FROM (CASE WHEN p.op='OPEN' THEN 'COMMITTED' ELSE 'FENCED_NO_OPENING' END)
  THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME='station_quotes' THEN
  IF p.op<>'QUOTE' OR NEW.site_id<>p.site_id OR NEW.request_id::text IS DISTINCT FROM p.body->>'requestId'
   OR NEW.actor_id IS DISTINCT FROM p.scope->>'staffId' OR NEW.fingerprint IS DISTINCT FROM p.scope->>'deviceFingerprint'
   OR NEW.shift_key IS DISTINCT FROM p.body->>'shiftId' OR NEW.cart IS DISTINCT FROM p.body-'expectedScope'
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='strict_post' AND TG_TABLE_NAME='active_claims' THEN
  IF p.op<>'PREPARE' OR NEW.tx IS DISTINCT FROM t OR NEW.site_id IS DISTINCT FROM p.site_id
    OR NEW.outlet_id IS DISTINCT FROM p.scope->>'outletId'
    OR NEW.intent_id::text IS DISTINCT FROM p.body->>'intentId'
    OR NEW.request_id::text IS DISTINCT FROM p.body->>'requestId'
    OR NOT EXISTS(SELECT FROM strict_post.intents i
       WHERE (i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx)=(NEW.site_id,NEW.outlet_id,NEW.intent_id,NEW.request_id,t))
  THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='strict_post' AND TG_TABLE_NAME='ledger' THEN
  IF p.op<>'SETTLE' OR NEW.tx IS DISTINCT FROM t OR strict_post.valid_ledger(NEW) IS NOT TRUE
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='strict_post' AND TG_TABLE_NAME='write_marks' THEN
  IF NEW.tx IS DISTINCT FROM t OR
   (p.op='PREPARE' AND (NEW.kind,NEW.action)<>('active_claims','INSERT')) OR
   p.op NOT IN ('PREPARE','SETTLE') OR
   NEW.row_key IS DISTINCT FROM strict_post.mark_key(NEW.kind,coalesce(NEW.new_row,NEW.old_row))
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='strict_post' THEN
  IF (j->>'tx')::xid8 IS DISTINCT FROM t OR (j ? 'site_id' AND j->>'site_id' IS DISTINCT FROM p.site_id)
   OR (TG_TABLE_NAME='openings' AND p.op NOT IN ('OPEN','FENCE'))
   OR (TG_TABLE_NAME='quotes' AND p.op<>'QUOTE') OR (TG_TABLE_NAME='intents' AND p.op<>'PREPARE')
   OR TG_TABLE_NAME NOT IN ('terminals','identities','openings','quotes','intents')
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 ELSIF TG_TABLE_SCHEMA='public' AND TG_TABLE_NAME IN ('checkouts','orders','order_items','payments','payment_allocations','receipts',
      'checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs') THEN
  PERFORM strict_post.guard_finance(p,TG_TABLE_NAME,j);
 ELSE RAISE EXCEPTION 'STRICT_POST_INTEGRITY';
 END IF;
 RETURN NEW;
END $$;

CREATE FUNCTION strict_post.guard_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE p strict_post.permits%ROWTYPE; l strict_post.ledger%ROWTYPE; i strict_post.intents%ROWTYPE;
 t xid8:=pg_current_xact_id(); prior jsonb;
BEGIN
 SELECT * INTO p FROM strict_post.permits WHERE tx=t;
 IF NOT FOUND OR p.op<>'SETTLE' OR EXISTS(SELECT FROM strict_post.terminals WHERE tx=t)
 THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 PERFORM strict_post.check_expiry(p.bearer_exp);
 IF clock_timestamp()>=p.quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 IF TG_TABLE_NAME='checkouts' AND TG_OP='UPDATE' THEN
  PERFORM strict_post.guard_finance(p,'checkouts',to_jsonb(OLD));
  IF OLD.id IS DISTINCT FROM p.body->>'requestId' OR OLD.status<>'pending' OR OLD.order_id IS NOT NULL OR OLD.paid_at IS NOT NULL
   OR NEW.status<>'paid' OR NEW.order_id IS NULL OR NEW.paid_at IS NULL
   OR (to_jsonb(NEW)-'status'-'order_id'-'paid_at') IS DISTINCT FROM (to_jsonb(OLD)-'status'-'order_id'-'paid_at')
   OR NOT EXISTS(SELECT FROM public.orders o WHERE o.id=NEW.order_id AND o.checkout_id=OLD.id AND o.created_at=NEW.paid_at)
   OR NOT EXISTS(SELECT FROM strict_post.write_marks m WHERE m.tx=t AND m.kind='checkouts' AND m.action='INSERT' AND m.new_row=to_jsonb(OLD))
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
  RETURN NEW;
 ELSIF TG_TABLE_NAME='active_claims' AND TG_OP='DELETE' THEN
  SELECT * INTO l FROM strict_post.ledger WHERE tx=t;
  IF NOT FOUND OR (OLD.site_id,OLD.outlet_id,OLD.intent_id,OLD.request_id,OLD.tx) IS DISTINCT FROM
   (l.site_id,l.outlet_id,l.intent_id,l.request_id,l.prepare_tx) OR strict_post.valid_ledger(l) IS NOT TRUE
   THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
  RETURN OLD;
 ELSE RAISE EXCEPTION 'STRICT_POST_INTEGRITY';
 END IF;
END $$;

CREATE FUNCTION strict_post.record_mark() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE o jsonb; n jsonb;
BEGIN
 IF TG_OP<>'INSERT' THEN o:=to_jsonb(OLD); END IF;
 IF TG_OP<>'DELETE' THEN n:=to_jsonb(NEW); END IF;
 INSERT INTO strict_post.write_marks VALUES(pg_current_xact_id(),TG_TABLE_NAME,TG_OP,strict_post.mark_key(TG_TABLE_NAME,coalesce(n,o)),o,n);
 RETURN NULL;
END $$;

CREATE FUNCTION strict_post.guard_commit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE t xid8:=pg_current_xact_id(); p strict_post.permits%ROWTYPE; ctx jsonb;
BEGIN
 SELECT * INTO p FROM strict_post.permits WHERE tx=t;
 IF NOT FOUND OR NOT EXISTS(SELECT FROM strict_post.terminals WHERE tx=t)
 THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY' USING DETAIL='Missing terminal'; END IF;
 IF p.op='SETTLE' AND NOT EXISTS(SELECT FROM strict_post.ledger WHERE tx=t)
 THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY' USING DETAIL='Missing ledger'; END IF;
 IF p.op='SETTLE' AND EXISTS(SELECT FROM strict_post.active_claims a JOIN strict_post.ledger l
     ON (a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)=(l.site_id,l.outlet_id,l.intent_id,l.request_id,l.prepare_tx)
     WHERE l.tx=t)
 THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY' USING DETAIL='Retained claim XOR'; END IF;
 IF strict_post.valid_transition(t) IS NOT TRUE
 THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY' USING DETAIL='Incorrect immutable transition or posting marks'; END IF;
 IF strict_post.valid_state() IS NOT TRUE
 THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY' USING DETAIL='Historical association, active claim XOR or orphan'; END IF;
 ctx:=strict_post.auth(p.site_id,'pos.bakaris-synthetic.test',p.scope->>'staffId',(p.scope->>'sessionVersion')::int,p.scope->>'deviceFingerprint',p.bearer_exp);
 IF strict_post.new_scope(ctx,p.scope->>'deviceFingerprint') IS DISTINCT FROM p.scope OR ctx->>'merchantId' IS DISTINCT FROM p.merchant_id
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM strict_post.check_expiry(p.bearer_exp);
 IF (p.quote_exp IS NOT NULL AND clock_timestamp()>=p.quote_exp)
    OR (p.op='QUOTE' AND EXISTS(SELECT FROM strict_post.quotes WHERE tx=t AND clock_timestamp()>=expires_at))
 THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 RETURN NULL;
END $$;

-- Keep original scope-fill/legacy/route guards; zz sorts after BEFORE scope
-- fill and aa order AFTER marker precedes route_ticket. One narrow paid
-- update and exact claim delete only; every other historical mutation fails.
DO $$
DECLARE tbl regclass;
BEGIN
 FOREACH tbl IN ARRAY ARRAY['strict_post.permits','strict_post.terminals','strict_post.identities',
  'strict_post.openings','strict_post.quotes','strict_post.intents','strict_post.write_marks','strict_post.ledger',
  'public.shifts','public.practice_opening_intents','public.station_quotes',
  'public.orders','public.order_items','public.payments','public.payment_allocations','public.receipts',
  'public.checkout_requests','public.practice_receipts','public.outbox_events','public.kitchen_tickets',
  'public.station_print_pairs']::regclass[] LOOP
  EXECUTE format('CREATE TRIGGER zz_strict_post_insert BEFORE INSERT ON %s FOR EACH ROW EXECUTE FUNCTION strict_post.guard_insert()',tbl);
  EXECUTE format('CREATE TRIGGER strict_post_immutable BEFORE UPDATE OR DELETE OR TRUNCATE ON %s FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping()',tbl);
  EXECUTE format('CREATE CONSTRAINT TRIGGER strict_post_commit AFTER INSERT ON %s DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION strict_post.guard_commit()',tbl);
 END LOOP;
 FOREACH tbl IN ARRAY ARRAY['strict_post.ledger','public.orders','public.order_items','public.payments','public.payment_allocations',
  'public.receipts','public.checkout_requests','public.practice_receipts','public.outbox_events','public.kitchen_tickets','public.station_print_pairs']::regclass[] LOOP
  EXECUTE format('CREATE TRIGGER aa_strict_post_mark AFTER INSERT ON %s FOR EACH ROW EXECUTE FUNCTION strict_post.record_mark()',tbl);
 END LOOP;
 CREATE TRIGGER zz_strict_post_insert BEFORE INSERT ON public.checkouts FOR EACH ROW EXECUTE FUNCTION strict_post.guard_insert();
 CREATE TRIGGER zz_strict_post_change BEFORE UPDATE ON public.checkouts FOR EACH ROW EXECUTE FUNCTION strict_post.guard_change();
 CREATE TRIGGER strict_post_immutable BEFORE DELETE OR TRUNCATE ON public.checkouts FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();
 CREATE TRIGGER aa_strict_post_mark AFTER INSERT OR UPDATE ON public.checkouts FOR EACH ROW EXECUTE FUNCTION strict_post.record_mark();
 CREATE CONSTRAINT TRIGGER strict_post_commit AFTER INSERT OR UPDATE ON public.checkouts DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION strict_post.guard_commit();
 CREATE TRIGGER zz_strict_post_insert BEFORE INSERT ON strict_post.active_claims FOR EACH ROW EXECUTE FUNCTION strict_post.guard_insert();
 CREATE TRIGGER zz_strict_post_change BEFORE DELETE ON strict_post.active_claims FOR EACH ROW EXECUTE FUNCTION strict_post.guard_change();
 CREATE TRIGGER strict_post_immutable BEFORE UPDATE OR TRUNCATE ON strict_post.active_claims FOR EACH STATEMENT EXECUTE FUNCTION strict_catalog.freeze_mapping();
 CREATE TRIGGER aa_strict_post_mark AFTER INSERT OR DELETE ON strict_post.active_claims FOR EACH ROW EXECUTE FUNCTION strict_post.record_mark();
 CREATE CONSTRAINT TRIGGER strict_post_commit AFTER INSERT OR DELETE ON strict_post.active_claims DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION strict_post.guard_commit();
END $$;

CREATE FUNCTION strict_post.contract_digest() RETURNS text
LANGUAGE sql STABLE SET search_path=pg_catalog,public,strict_catalog,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT encode(sha256(convert_to(jsonb_build_object(
 'relations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='strict_post'::regnamespace),
 'columns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='strict_post'::regnamespace AND c.relkind='r'),
 'constraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_class c JOIN pg_constraint k ON k.conrelid=c.oid
   WHERE c.relnamespace='strict_post'::regnamespace),
 'indexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indexrelid WHERE c.relnamespace='strict_post'::regnamespace),
 'triggers',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,t.tgdeferrable,t.tginitdeferred,pg_get_triggerdef(t.oid)) ORDER BY c.relname,t.tgname)
   FROM pg_class c JOIN pg_trigger t ON t.tgrelid=c.oid AND NOT t.tgisinternal
   WHERE c.relnamespace='strict_post'::regnamespace),
 'publicRelations',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,
   c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   (SELECT jsonb_agg(v ORDER BY v::text) FROM (SELECT jsonb_build_array(
     CASE WHEN x.grantee=c.relowner THEN 'OWNER' WHEN x.grantee=0 THEN 'PUBLIC' ELSE x.grantee::regrole::text END,
     x.privilege_type,x.is_grantable,x.grantor=c.relowner) v FROM aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) x) acl)) ORDER BY c.relname)
   FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys','checkouts','orders','order_items','payments','payment_allocations','receipts','checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs','menu_items','modifiers','product_modifiers','outlet_products','station_devices','staff','outlet_memberships','installations','outlets','merchants','cash_intents','no_cash_releases','intent_authority','cash_resolutions','practice_abandonments','practice_attempts','practice_inspections','practice_witnesses','menu_changes')),
 'publicColumns',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,a.attnum,format_type(a.atttypid,a.atttypmod),
   a.attnotnull,a.attidentity,a.attgenerated,pg_get_expr(d.adbin,d.adrelid),
   (SELECT jsonb_agg(v ORDER BY v::text) FROM (SELECT jsonb_build_array(
     CASE WHEN x.grantee=c.relowner THEN 'OWNER' WHEN x.grantee=0 THEN 'PUBLIC' ELSE x.grantee::regrole::text END,
     x.privilege_type,x.is_grantable,x.grantor=c.relowner) v FROM aclexplode(a.attacl) x) acl)) ORDER BY c.relname,a.attnum)
   FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped
   LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys','checkouts','orders','order_items','payments','payment_allocations','receipts','checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs','menu_items','modifiers','product_modifiers','outlet_products','station_devices','staff','outlet_memberships','installations','outlets','merchants','cash_intents','no_cash_releases','intent_authority','cash_resolutions','practice_abandonments','practice_attempts','practice_inspections','practice_witnesses','menu_changes')),
  'publicConstraints',(SELECT jsonb_agg(jsonb_build_array(c.relname,k.conname,k.contype,k.convalidated,k.condeferrable,k.condeferred,
   pg_get_constraintdef(k.oid)) ORDER BY c.relname,k.conname)
   FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys','checkouts','orders','order_items','payments','payment_allocations','receipts','checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs','menu_items','modifiers','product_modifiers','outlet_products','station_devices','staff','outlet_memberships','installations','outlets','merchants','cash_intents','no_cash_releases','intent_authority','cash_resolutions','practice_abandonments','practice_attempts','practice_inspections','practice_witnesses','menu_changes')),
 'publicIndexes',(SELECT jsonb_agg(jsonb_build_array(c.relname,i.indisunique,i.indisprimary,i.indisvalid,i.indisready,
   pg_get_indexdef(i.indexrelid)) ORDER BY c.relname,i.indexrelid::regclass::text)
   FROM pg_index i JOIN pg_class c ON c.oid=i.indrelid
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys','checkouts','orders','order_items','payments','payment_allocations','receipts','checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs','menu_items','modifiers','product_modifiers','outlet_products','station_devices','staff','outlet_memberships','installations','outlets','merchants','cash_intents','no_cash_releases','intent_authority','cash_resolutions','practice_abandonments','practice_attempts','practice_inspections','practice_witnesses','menu_changes')),
  'publicGuards',(SELECT jsonb_agg(jsonb_build_array(c.relname,t.tgname,t.tgenabled,t.tgtype,
   t.tgdeferrable,t.tginitdeferred,pg_get_triggerdef(t.oid),f.nspname,p.proname) ORDER BY c.relname,t.tgname)
   FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_proc p ON p.oid=t.tgfoid
   JOIN pg_namespace f ON f.oid=p.pronamespace
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys','checkouts','orders','order_items','payments','payment_allocations','receipts','checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs','menu_items','modifiers','product_modifiers','outlet_products','station_devices','staff','outlet_memberships','installations','outlets','merchants','cash_intents','no_cash_releases','intent_authority','cash_resolutions','practice_abandonments','practice_attempts','practice_inspections','practice_witnesses','menu_changes') AND NOT t.tgisinternal),
 'publicDependencies',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),
   p.prorettype::regtype::text,p.prosecdef,p.provolatile,l.lanname,p.proconfig,
   p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   (SELECT jsonb_agg(v ORDER BY v::text) FROM (SELECT jsonb_build_array(
      CASE WHEN x.grantee=p.proowner THEN 'OWNER' WHEN x.grantee=0 THEN 'PUBLIC' ELSE x.grantee::regrole::text END,
      x.privilege_type,x.is_grantable,x.grantor=p.proowner) v FROM aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) x) acl),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
   WHERE p.oid IN (to_regprocedure('public.taukei_auth_context(text,text,text,integer,text,timestamptz)'),
     to_regprocedure('public.api_authorize_bearer(text,text,text,integer,timestamptz)'),
     to_regprocedure('public.station_command(text,text,text,integer,text,text,jsonb)'),
     to_regprocedure('public.staff_catalog(text,text,text,integer)'),
     to_regprocedure('public.practice_cash(text,text,text,integer,text,text,jsonb)'),
     to_regprocedure('public.api_create_sale_scoped(text,text,text,integer,text,text,text,text,text,jsonb,text,integer,timestamptz)'),
     to_regprocedure('public.api_create_sale(text,text,text,text,text,jsonb,text,integer,timestamptz)'),
     to_regprocedure('public.create_sale_v6(text,text,text,text,text,jsonb,text,integer,timestamptz)'),
     to_regprocedure('public.current_register_quote()'),to_regprocedure('public.taukei_business_date(timestamptz)'),
     to_regprocedure('public.taukei_checkout_scope()'),to_regprocedure('public.taukei_order_scope()'),
     to_regprocedure('public.taukei_checkout_request_scope()'),to_regprocedure('public.enforce_cash_intent()'),
     to_regprocedure('public.taukei_shift_scope_guard()'),to_regprocedure('public.taukei_route_ticket()'),
     to_regprocedure('public.taukei_publish_ticket()'),to_regprocedure('public.guard_event_destination()'),
     to_regprocedure('public.taukei_project_ticket(public.outbox_events)'))),
 'sequences',(SELECT jsonb_agg(jsonb_build_array(c.relname,c.relowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
    ps.seqtypid::regtype::text,ps.seqstart,ps.seqincrement,ps.seqmin,ps.seqmax,ps.seqcache,ps.seqcycle,
    has_sequence_privilege('taukei_app',c.oid,'USAGE,UPDATE'),c.relpersistence) ORDER BY c.relname)
   FROM pg_class c JOIN pg_sequence ps ON ps.seqrelid=c.oid WHERE c.relnamespace='public'::regnamespace),
 'sequenceDefaults',(SELECT jsonb_agg(jsonb_build_array(c.relname,a.attname,seq.relname,pg_get_expr(d.adbin,d.adrelid)) ORDER BY c.relname,a.attname,seq.relname)
   FROM pg_attrdef d JOIN pg_class c ON c.oid=d.adrelid JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum=d.adnum
   JOIN pg_depend dp ON dp.classid='pg_attrdef'::regclass AND dp.objid=d.oid AND dp.refclassid='pg_class'::regclass
   JOIN pg_class seq ON seq.oid=dp.refobjid AND seq.relkind='S'
   WHERE c.relnamespace='public'::regnamespace),
 'sequenceAcl',(SELECT jsonb_agg(jsonb_build_array(c.relname,CASE WHEN a.grantee=c.relowner THEN 'OWNER' WHEN a.grantee=0 THEN 'PUBLIC' ELSE a.grantee::regrole::text END,
   a.privilege_type,a.is_grantable,a.grantor=c.relowner) ORDER BY c.relname,a.grantee=c.relowner,a.privilege_type)
   FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('s',c.relowner))) a
   WHERE c.relnamespace='public'::regnamespace AND c.relkind='S'),
 'functions',(SELECT jsonb_agg(jsonb_build_array(p.proname,pg_get_function_identity_arguments(p.oid),p.prosecdef,
   p.provolatile,l.lanname,p.proconfig,p.proowner=(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass),
   encode(sha256(convert_to(replace(p.prosrc,chr(13)||chr(10),chr(10)),'UTF8')),'hex'))
   ORDER BY p.proname,pg_get_function_identity_arguments(p.oid))
   FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
   WHERE p.pronamespace='strict_post'::regnamespace)
)::text,'UTF8')),'hex')
$$;
REVOKE ALL ON FUNCTION strict_post.contract_digest() FROM PUBLIC,taukei_app;

-- Pure B2b readiness: prior schemas/mappings exact; use complete historical
-- invariants, not the empty B0 cutover condition.
CREATE FUNCTION public.strict_post_ready() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
SELECT CASE WHEN
 strict_catalog.contract_digest()='ebc5139735469226d39d7d32078fb73ad86dd44893f5e878915bfe5f05fffa9c'
 AND strict_cash.contract_digest()='88446d0fbda48ad25412d5f1a06b49a48403b6155c8949cc284bd1f37aea8914'
 AND strict_post.contract_digest()='91b2df4ee6f22977328eea3f298f06f65c55a787baf60d184870acf7ec21ef4f'
 -- Protect direct runtime entry too, not just the HTTP guardedQuery check.
 AND (SELECT count(*) FROM pg_proc p WHERE p.oid IN (to_regprocedure('public.strict_post_ready()'),
    to_regprocedure('public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb)'))
    AND p.proconfig=ARRAY['search_path=pg_catalog, public, strict_catalog, strict_cash, strict_post, pg_temp',
      'TimeZone=UTC','DateStyle=ISO, YMD'])=2
 AND NOT EXISTS (SELECT FROM pg_namespace n WHERE n.nspname IN ('strict_catalog','strict_cash','strict_post')
  AND (n.nspowner<>(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
    OR has_schema_privilege('taukei_app',n.oid,'USAGE,CREATE')))
 AND NOT EXISTS (SELECT FROM pg_namespace n CROSS JOIN LATERAL aclexplode(coalesce(n.nspacl,acldefault('n',n.nspowner))) a
   WHERE n.nspname IN ('strict_catalog','strict_cash','strict_post') AND a.grantee<>n.nspowner)
 AND NOT EXISTS (SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace IN ('strict_catalog'::regnamespace,'strict_cash'::regnamespace,'strict_post'::regnamespace)
    AND c.relkind='r' AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys','checkouts','orders','order_items','payments','payment_allocations','receipts','checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs') AND a.grantee<>c.relowner)
 AND NOT EXISTS(SELECT FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
   CROSS JOIN LATERAL aclexplode(CASE WHEN cardinality(a.attacl)>0 THEN a.attacl ELSE NULL END) x
   WHERE c.relnamespace='public'::regnamespace AND c.relname IN ('shifts','practice_opening_intents','station_quotes','retired_idempotency_keys','checkouts','orders','order_items','payments','payment_allocations','receipts','checkout_requests','practice_receipts','outbox_events','kitchen_tickets','station_print_pairs') AND x.grantee<>c.relowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.pronamespace IN ('strict_catalog'::regnamespace,'strict_cash'::regnamespace,'strict_post'::regnamespace)
    AND a.grantee<>p.proowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_catalog_ready()'),to_regprocedure('public.strict_catalog_command(text,text,text,integer,text,text,jsonb)'),
    to_regprocedure('public.strict_cash_ready()'),to_regprocedure('public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner)
 AND NOT EXISTS (SELECT FROM pg_proc p CROSS JOIN LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
   WHERE p.oid IN (to_regprocedure('public.strict_post_ready()'),to_regprocedure('public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb)'))
   AND a.grantee<>p.proowner AND (a.grantee<>'taukei_app'::regrole OR a.privilege_type<>'EXECUTE' OR a.is_grantable))
 AND to_regnamespace('strict_settle') IS NULL
 AND to_regprocedure('public.strict_settle_ready()') IS NULL
 AND to_regprocedure('public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
 AND (SELECT count(*) FROM pg_sequence ps JOIN pg_class c ON c.oid=ps.seqrelid WHERE c.relnamespace='public'::regnamespace)=2
 AND NOT EXISTS(SELECT FROM pg_sequence ps JOIN pg_class c ON c.oid=ps.seqrelid WHERE c.relnamespace='public'::regnamespace
   AND (c.relname NOT IN ('order_number_seq','receipt_number_seq') OR ps.seqcache<>1
   OR c.relowner<>(SELECT relowner FROM pg_class WHERE oid='public.installations'::regclass)
   OR has_sequence_privilege('taukei_app',c.oid,'USAGE,UPDATE')))
 AND NOT EXISTS(SELECT FROM pg_class c CROSS JOIN LATERAL aclexplode(coalesce(c.relacl,acldefault('s',c.relowner))) a
    WHERE c.relnamespace='public'::regnamespace AND c.relkind='S' AND a.grantee<>c.relowner)
 AND to_regnamespace('strict_prepare') IS NULL
 AND to_regprocedure('public.strict_prepare_ready()') IS NULL
 AND to_regprocedure('public.strict_prepare_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL
 AND NOT EXISTS(SELECT FROM public.station_devices WHERE print_enabled OR price_editor)
 AND public.synthetic_site_ready()
 AND (SELECT count(*) FROM strict_catalog.marker)=1 AND EXISTS (SELECT FROM strict_catalog.marker
   WHERE site_id='bakaris-synthetic' AND outlet_id='outlet-bakaris-synthetic' AND stage='read-only-stage-a-v1')
 AND (SELECT count(*) FROM strict_cash.marker)=1 AND EXISTS (SELECT FROM strict_cash.marker
   WHERE site_id='bakaris-synthetic' AND stage='read-only-expiry-b0-v1')
 AND (SELECT count(*) FROM strict_post.marker)=1 AND EXISTS (SELECT FROM strict_post.marker
   WHERE site_id='bakaris-synthetic' AND stage='opening-quote-prepare-post-b2b-v1')
 AND (SELECT count(*) FROM strict_catalog.actor_devices)=3 AND (SELECT count(*) FROM public.station_devices)=3
 AND (SELECT count(*) FROM strict_catalog.actor_devices a JOIN public.station_devices d USING(site_id,fingerprint)
   WHERE d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL AND d.enrolled_by='owner-bakaris-synthetic' AND d.authorized_owner=d.enrolled_by)=3
 AND to_regnamespace('table_lab') IS NULL AND to_regclass('public.drawer_events') IS NULL
 AND to_regclass('public.synthetic_shift_counts') IS NULL
 AND to_regprocedure('public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)') IS NULL
 AND to_regprocedure('public.require_register_quote()') IS NULL
 AND strict_post.valid_state()
 THEN (SELECT array_agg(fingerprint ORDER BY fingerprint) FROM strict_catalog.actor_devices) ELSE NULL END
$$;

CREATE FUNCTION strict_post.auth(site text, hostname text, actor text, ver integer, pin text, exp bigint)
RETURNS jsonb LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_catalog,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb;
BEGIN
 PERFORM strict_post.check_expiry(exp);
 ctx:=public.taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
 PERFORM FROM strict_catalog.actor_devices a JOIN public.station_devices d USING(site_id,fingerprint)
   WHERE a.site_id=site AND a.outlet_id=ctx->>'outletId' AND a.staff_id=actor AND a.role=ctx->>'role'
   AND a.fingerprint=pin AND d.outlet_id=a.outlet_id AND d.enrolled_at IS NOT NULL
   AND d.enrolled_by=d.authorized_owner AND NOT d.revoked FOR SHARE OF d;
 IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 PERFORM strict_post.check_expiry(exp);
 RETURN ctx;
END $$;
CREATE FUNCTION strict_post.new_scope(ctx jsonb,pin text) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT jsonb_build_object('installationId',ctx->>'installationId','outletId',ctx->>'outletId',
   'staffId',ctx->>'staffId','sessionVersion',(ctx->>'sessionVersion')::integer,'deviceFingerprint',pin)
$$;
CREATE FUNCTION strict_post.quote_result(q strict_post.quotes) RETURNS jsonb
LANGUAGE sql VOLATILE SET search_path=pg_catalog,strict_post SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
 SELECT q.snapshot || jsonb_build_object('scope',q.scope,'quoteFingerprint',q.fingerprint,
  'quoteStatus',CASE WHEN clock_timestamp()<q.expires_at THEN 'valid' ELSE 'expired' END,
  'shiftStatus',(SELECT CASE WHEN closed_at IS NULL THEN 'open' ELSE 'closed' END FROM public.shifts WHERE id=q.shift_id),
  'hold',EXISTS(SELECT FROM strict_post.active_claims WHERE site_id=q.site_id AND outlet_id=q.scope->>'outletId'),
  'cashAcceptanceAvailable',false,'settlementAvailable',false,'practice',true)
$$;

CREATE FUNCTION strict_post.intent_result(i strict_post.intents,q strict_post.quotes) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE l strict_post.ledger%ROWTYPE; held boolean; eligible boolean:=false; shift_status text;
BEGIN
 SELECT * INTO l FROM strict_post.ledger WHERE site_id=i.site_id AND intent_id=i.intent_id;
 IF FOUND THEN
  -- Immutable receipt never depends on current menu, quote expiry or a later hold.
  RETURN i.scope||jsonb_build_object('intentId',i.intent_id,'requestId',i.request_id,'shiftId',i.shift_id,
   'quoteFingerprint',i.quote_fingerprint,'totalSen',i.total_sen,'tenderedSen',i.tendered_sen,'changeSen',i.change_sen,
   'preparedAt',i.prepared_at,'quoteExpiresAt',q.expires_at,'decision','COMMITTED','receipt',l.result,
   'hold',false,'syntheticAttemptEligible',false,'cashAcceptanceAvailable',false,'settlementAvailable',false,'practice',true);
 END IF;
 SELECT CASE WHEN closed_at IS NULL THEN 'open' ELSE 'closed' END INTO shift_status FROM public.shifts WHERE id=q.shift_id;
 held:=EXISTS(SELECT FROM strict_post.active_claims a WHERE
  (a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)=(i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx));
 IF held AND shift_status='open' AND clock_timestamp()<q.expires_at THEN
  eligible:=strict_post.live_quote_matches(q) AND clock_timestamp()<q.expires_at;
 END IF;
 RETURN i.scope||jsonb_build_object('intentId',i.intent_id,'requestId',i.request_id,'shiftId',i.shift_id,
   'quoteFingerprint',i.quote_fingerprint,'totalSen',i.total_sen,'tenderedSen',i.tendered_sen,'changeSen',i.change_sen,
   'preparedAt',i.prepared_at,'quoteExpiresAt',q.expires_at,'decision','PREPARED',
   'quoteStatus',CASE WHEN clock_timestamp()<q.expires_at THEN 'valid' ELSE 'expired' END,
   'shiftStatus',shift_status,'hold',held,'syntheticAttemptEligible',eligible,
   'cashAcceptanceAvailable',false,'settlementAvailable',false,'practice',true);
END $$;
CREATE FUNCTION strict_post.record_ledger(t xid8,i strict_post.intents,result jsonb) RETURNS strict_post.ledger
LANGUAGE plpgsql VOLATILE SET search_path=pg_catalog,public,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE l strict_post.ledger%ROWTYPE;
BEGIN
 INSERT INTO strict_post.ledger
 SELECT t,i.tx,i.site_id,i.outlet_id,i.intent_id,i.request_id,i.scope,i.merchant_id,i.shift_id,i.quote_fingerprint,i.helper_fingerprint,
    i.total_sen,i.tendered_sen,i.change_sen,o.checkout_id,o.id,o.sale_id,pay.id,r.id,e.id,o.order_number,r.receipt_number,
    o.business_date,o.created_at,clock_timestamp(),result
 FROM public.orders o JOIN public.payments pay ON pay.sale_id=o.sale_id AND pay.checkout_id=o.checkout_id
 JOIN public.receipts r ON r.order_id=o.id AND r.payment_id=pay.id
 JOIN public.outbox_events e ON e.order_id=o.id AND e.sale_id=o.sale_id
 WHERE o.checkout_id=i.request_id::text
 RETURNING * INTO l;
 IF NOT FOUND THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 RETURN l;
END $$;

CREATE FUNCTION public.strict_post_command(site text,hostname text,actor text,ver integer,pin text,bearer_exp bigint,op text,args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,strict_catalog,strict_cash,strict_post,pg_temp SET TimeZone='UTC' SET DateStyle='ISO, YMD' AS $$
DECLARE ctx jsonb; sc jsonb; merchant text; rid uuid; iid uuid; req_shift text; t xid8; permit_op text;
 o public.practice_opening_intents%ROWTYPE; sh public.shifts%ROWTYPE;
 q strict_post.quotes%ROWTYPE; i strict_post.intents%ROWTYPE; l strict_post.ledger%ROWTYPE; live_matches boolean;
 result jsonb; cart jsonb; basket jsonb; quote_exp timestamptz; amount integer; tender integer; change integer;
BEGIN
 PERFORM strict_post.check_expiry(bearer_exp);
 IF site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
  OR op IS NULL OR op NOT IN ('scope','catalog','opening-scope','opening','opening-lookup','opening-reconcile','quote','prepare','lookup','settle')
  OR public.strict_post_ready() IS NULL THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 IF op IN ('scope','catalog','opening-scope') THEN
  IF args IS DISTINCT FROM '{}'::jsonb THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  ctx:=strict_post.auth(site,hostname,actor,ver,pin,bearer_exp); sc:=strict_post.new_scope(ctx,pin);
  IF op='catalog' THEN
   result:=public.station_command(site,hostname,actor,ver,pin,'catalog','{}');
  ELSIF op='opening-scope' THEN
   IF ctx->>'role' IS DISTINCT FROM 'cashier' THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
   result:=sc||jsonb_build_object('schemaVersion',1,'openingEvidenceEligible',true);
  ELSE result:=sc||jsonb_build_object('schemaVersion',1,'role',ctx->>'role'); END IF;
  PERFORM strict_post.check_expiry(bearer_exp);
  RETURN result;
 END IF;
 -- Validate shape before casts; SQL definer is a second boundary.
 IF NOT strict_post.valid_id(args->'shiftId',false) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 req_shift:=args->>'shiftId';
 IF op IN ('opening','opening-lookup','opening-reconcile') THEN
  IF NOT strict_post.exact_keys(args,ARRAY['intentId','shiftId','openingSen','expectedScope'])
   OR NOT strict_post.valid_id(args->'intentId',true) OR NOT strict_post.valid_sen(args->'openingSen',0,99999999)
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  iid:=(args->>'intentId')::uuid;
 ELSIF op='quote' THEN
  IF NOT strict_post.exact_keys(args,ARRAY['requestId','shiftId','items','expectedScope'])
   OR NOT strict_post.valid_id(args->'requestId',true) OR NOT strict_post.valid_cart(args->'items')
  THEN RAISE EXCEPTION 'INVALID_CART'; END IF;
  rid:=(args->>'requestId')::uuid; cart:=args-'expectedScope';
 ELSE
  IF NOT strict_post.exact_keys(args,ARRAY['intentId','requestId','shiftId','quoteFingerprint','totalSen','tenderedSen','changeSen','expectedScope'])
   OR NOT strict_post.valid_id(args->'intentId',true) OR NOT strict_post.valid_id(args->'requestId',true)
   OR jsonb_typeof(args->'quoteFingerprint') IS DISTINCT FROM 'string' OR args->>'quoteFingerprint' !~ '^[a-f0-9]{64}$'
   OR NOT strict_post.valid_sen(args->'totalSen',1,2147483647)
   OR NOT strict_post.valid_sen(args->'tenderedSen',1,2147483647) OR NOT strict_post.valid_sen(args->'changeSen',0,2147483647)
  THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  iid:=(args->>'intentId')::uuid; rid:=(args->>'requestId')::uuid;
  amount:=(args->>'totalSen')::int; tender:=(args->>'tenderedSen')::int; change:=(args->>'changeSen')::int;
  IF iid=rid OR tender::bigint-amount::bigint<>change THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
 END IF;

 -- Server-defined outlet gate serializes absence and opposing new operations.
 -- Existing helper advisory keys are acquired first too, before auth row locks.
 PERFORM pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
 IF op IN ('opening','opening-lookup','opening-reconcile') THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(site||':open:'||actor,0));
  PERFORM pg_advisory_xact_lock(hashtextextended(site||':opening:'||iid::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended(site||':opening-shift:'||req_shift,0));
 ELSE
  PERFORM pg_advisory_xact_lock(hashtextextended(site||rid::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended(rid::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended('taukei-checkout:'||rid::text,0));
 END IF;
 IF op IN ('opening','opening-reconcile','quote','prepare','settle') THEN
  LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
  IF EXISTS(SELECT FROM public.retired_idempotency_keys) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 END IF;
 ctx:=strict_post.auth(site,hostname,actor,ver,pin,bearer_exp); sc:=strict_post.new_scope(ctx,pin);
 merchant:=ctx->>'merchantId';
 IF merchant IS DISTINCT FROM 'merchant-bakaris-synthetic' OR ctx->>'role' IS DISTINCT FROM 'cashier' OR args->'expectedScope' IS DISTINCT FROM sc
 THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;

 IF op IN ('opening','opening-lookup','opening-reconcile') THEN
  SELECT a.* INTO o FROM strict_post.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.site_id=site AND x.intent_id=iid FOR SHARE OF a;
  IF FOUND THEN
   IF strict_post.opening_scope(o) IS DISTINCT FROM sc THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
   -- Existing typed helper revalidates every binding and preserves fence/closed semantics.
   result:=public.practice_cash(site,hostname,actor,ver,pin,op,args);
   PERFORM strict_post.check_expiry(bearer_exp);
   RETURN result||jsonb_build_object('cashAcceptanceAvailable',false,'settlementAvailable',false);
  END IF;
  IF op='opening-lookup' THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  IF iid::text=lower(req_shift) OR EXISTS(SELECT FROM strict_post.identities
   WHERE site_id=site AND canonical IN (iid::text,lower(req_shift)))
   THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
  IF EXISTS(SELECT FROM strict_post.active_claims WHERE site_id=site AND outlet_id=sc->>'outletId') THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
  -- No opening permit for known conflicting live/legacy aliases.
  IF EXISTS(SELECT FROM public.shifts WHERE lower(id)=lower(req_shift) OR
    (staff_id=actor AND outlet_id=sc->>'outletId' AND closed_at IS NULL)) THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  permit_op:=CASE WHEN op='opening' THEN 'OPEN' ELSE 'FENCE' END;
 ELSE
  SELECT * INTO q FROM strict_post.quotes WHERE site_id=site AND request_id=rid FOR SHARE;
  IF op='quote' AND FOUND THEN
   IF q.scope IS DISTINCT FROM sc OR q.merchant_id IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
   IF q.shift_id<>req_shift OR q.cart IS DISTINCT FROM cart THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   PERFORM strict_post.check_expiry(bearer_exp);
   RETURN strict_post.quote_result(q);
  END IF;
  IF op IN ('prepare','lookup','settle') THEN
   SELECT * INTO i FROM strict_post.intents WHERE site_id=site AND intent_id=iid FOR SHARE;
   IF FOUND THEN
    IF i.scope IS DISTINCT FROM sc OR i.merchant_id IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    IF i.request_id<>rid OR i.shift_id<>req_shift OR i.quote_fingerprint<>args->>'quoteFingerprint' OR i.total_sen<>amount
     OR i.tendered_sen<>tender OR i.change_sen<>change OR q.request_id IS NULL OR q.scope IS DISTINCT FROM sc OR q.merchant_id IS DISTINCT FROM merchant
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
    -- Committed exact prepare/lookup/settle is history, never helper or permit.
    IF op<>'settle' OR EXISTS(SELECT FROM strict_post.ledger WHERE site_id=i.site_id AND intent_id=i.intent_id) THEN
     result:=strict_post.intent_result(i,q);
     PERFORM strict_post.check_expiry(bearer_exp);
     RETURN result;
    END IF;
    PERFORM FROM strict_post.active_claims a WHERE (a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)=(i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx) FOR SHARE;
    IF NOT FOUND OR EXISTS(SELECT FROM public.checkouts WHERE id=rid::text)
      OR EXISTS(SELECT FROM public.checkout_requests WHERE idempotency_key=rid::text)
      OR EXISTS(SELECT FROM public.practice_receipts WHERE site_id=site AND request_id=rid)
      THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
    quote_exp:=q.expires_at; permit_op:='SETTLE';
   ELSE
   IF EXISTS(SELECT FROM strict_post.intents x WHERE x.site_id=site AND x.request_id=rid)
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   IF op IN ('lookup','settle') OR q.request_id IS NULL OR q.scope IS DISTINCT FROM sc OR q.merchant_id IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
   IF q.shift_id<>req_shift OR q.fingerprint<>args->>'quoteFingerprint' OR q.total_sen<>amount
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   IF EXISTS(SELECT FROM strict_post.identities WHERE site_id=site AND canonical=iid::text)
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   quote_exp:=q.expires_at;
   IF clock_timestamp()>=quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
   permit_op:='PREPARE';
   END IF;
  ELSE
   IF EXISTS(SELECT FROM strict_post.identities WHERE site_id=site AND canonical=rid::text)
    THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
   permit_op:='QUOTE';
  END IF;
  IF permit_op<>'SETTLE' AND EXISTS(SELECT FROM strict_post.active_claims WHERE site_id=site AND outlet_id=sc->>'outletId') THEN RAISE EXCEPTION 'DRAWER_HOLD'; END IF;
  SELECT * INTO sh FROM public.shifts WHERE id=req_shift AND staff_id=actor
   AND outlet_id=sc->>'outletId' AND closed_at IS NULL AND opened_at<=clock_timestamp() FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  SELECT a.* INTO o FROM strict_post.openings x JOIN public.practice_opening_intents a USING(site_id,intent_id)
   WHERE x.site_id=site AND a.committed_shift_id=req_shift AND a.decision='COMMITTED' FOR SHARE OF a;
  IF NOT FOUND OR strict_post.opening_scope(o) IS DISTINCT FROM sc THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
 END IF;

 -- Classifications above return/reject before any permit or business write.
 IF permit_op='SETTLE' THEN
  PERFORM strict_post.check_expiry(bearer_exp);
  IF clock_timestamp()>=quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  live_matches:=strict_post.live_quote_matches(q);
 END IF;
 ctx:=strict_post.auth(site,hostname,actor,ver,pin,bearer_exp);
 IF strict_post.new_scope(ctx,pin) IS DISTINCT FROM sc OR ctx->>'merchantId' IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 IF quote_exp IS NOT NULL AND clock_timestamp()>=quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 IF permit_op='SETTLE' AND live_matches IS NOT TRUE THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
 IF EXISTS(SELECT FROM public.retired_idempotency_keys) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
 t:=pg_current_xact_id();
 INSERT INTO strict_post.permits VALUES(t,site,permit_op,sc,merchant,args,bearer_exp,quote_exp,clock_timestamp());
 IF permit_op IN ('OPEN','FENCE') THEN
  INSERT INTO strict_post.identities VALUES(site,iid::text,iid::text,'OPEN_INTENT',t),
    (site,lower(req_shift) ,req_shift,'SHIFT',t);
  result:=public.practice_cash(site,hostname,actor,ver,pin,op,args);
  INSERT INTO strict_post.openings VALUES(site,iid,t);
  result:=result||jsonb_build_object('cashAcceptanceAvailable',false,'settlementAvailable',false);
 ELSIF permit_op='QUOTE' THEN
  INSERT INTO strict_post.identities VALUES(site,rid::text,rid::text,'QUOTE_REQUEST',t);
  result:=public.station_command(site,hostname,actor,ver,pin,'quote',cart);
  PERFORM strict_post.check_expiry(bearer_exp);
  IF NOT strict_post.valid_snapshot(cart,result,sc,rid,req_shift) THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
  INSERT INTO strict_post.quotes VALUES(site,rid,t,o.intent_id,sc,merchant,req_shift,cart,result,
    (result->>'expiresAt')::timestamptz,(result->>'totalSen')::int,strict_post.quote_digest(sc,merchant,rid,req_shift,cart,result))
   RETURNING * INTO q;
  result:=strict_post.quote_result(q);
 ELSIF permit_op='SETTLE' THEN
  result:=public.practice_cash(site,hostname,actor,ver,pin,'practice',
    jsonb_build_object('requestId',rid,'shiftId',i.shift_id,'tenderedSen',i.tendered_sen));
  ctx:=strict_post.auth(site,hostname,actor,ver,pin,bearer_exp);
  IF strict_post.new_scope(ctx,pin) IS DISTINCT FROM sc OR ctx->>'merchantId' IS DISTINCT FROM merchant THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  IF clock_timestamp()>=quote_exp THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  l:=strict_post.record_ledger(t,i,result);
  DELETE FROM strict_post.active_claims a
   WHERE (a.site_id,a.outlet_id,a.intent_id,a.request_id,a.tx)=(i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx);
  IF NOT FOUND THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
  result:=strict_post.intent_result(i,q);
 ELSE
  INSERT INTO strict_post.identities VALUES(site,iid::text,iid::text,'PREPARE_INTENT',t);
  basket:=strict_post.basket_for(q.cart);
  INSERT INTO strict_post.intents VALUES(site,iid,rid,t,sc->>'outletId',sc,merchant,req_shift,q.fingerprint,
    amount,tender,change,basket,strict_post.lines_for(q.snapshot),strict_post.helper_digest(rid,basket,tender),clock_timestamp())
   RETURNING * INTO i;
  -- Bind the *actual* inserted immutable intent, not client JSON alone.
  INSERT INTO strict_post.active_claims VALUES(i.site_id,i.outlet_id,i.intent_id,i.request_id,i.tx);
  result:=strict_post.intent_result(i,q);
 END IF;
 PERFORM strict_post.check_expiry(bearer_exp);
 INSERT INTO strict_post.terminals VALUES(t,clock_timestamp(),CASE WHEN permit_op='SETTLE' THEN 'COMMITTED' ELSE permit_op END);
 IF strict_post.valid_transition(t) IS NOT TRUE THEN RAISE EXCEPTION 'STRICT_POST_INTEGRITY'; END IF;
 RETURN result;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA strict_post FROM PUBLIC,taukei_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA strict_post FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_cash_ready(),public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
REVOKE ALL ON FUNCTION public.strict_post_ready(),public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION public.strict_post_ready(),public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb) TO taukei_app;
COMMIT;
