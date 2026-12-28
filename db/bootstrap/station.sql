BEGIN;
-- The installation owner preauthorizes one certificate and a short-lived secret.
-- A TLS connection proves possession of the associated private key.
CREATE TABLE station_devices (
  site_id text NOT NULL REFERENCES installations, outlet_id text NOT NULL REFERENCES outlets,
  fingerprint text NOT NULL CHECK(fingerprint ~ '^([A-F0-9]{2}:){31}[A-F0-9]{2}$'),
  challenge_hash bytea NOT NULL UNIQUE CHECK(octet_length(challenge_hash)=32),
  authorized_owner text NOT NULL REFERENCES staff,
  expires_at timestamptz NOT NULL, enrolled_at timestamptz, enrolled_by text REFERENCES staff,
  revoked boolean NOT NULL DEFAULT false, PRIMARY KEY(site_id,fingerprint)
);
CREATE TABLE station_quotes (
  site_id text NOT NULL, fingerprint text NOT NULL, request_id uuid NOT NULL, actor_id text NOT NULL REFERENCES staff,
  shift_key text NOT NULL REFERENCES shifts, cart jsonb NOT NULL, snapshot jsonb NOT NULL,
  PRIMARY KEY(site_id,request_id),
  FOREIGN KEY(site_id,fingerprint) REFERENCES station_devices
);
REVOKE ALL ON station_devices,station_quotes FROM PUBLIC,taukei_app;

-- Provisioning must explicitly enable this for a specific enrolled device.
ALTER TABLE station_devices ADD COLUMN price_editor boolean NOT NULL DEFAULT false;

ALTER TABLE outlet_products ADD COLUMN category text NOT NULL DEFAULT 'General'
  CHECK(length(btrim(category)) BETWEEN 1 AND 48 AND category !~ '[[:cntrl:]]');
ALTER TABLE outlet_products ADD COLUMN menu_revision integer NOT NULL DEFAULT 1;
CREATE TABLE menu_changes (
  site_id text NOT NULL, fingerprint text NOT NULL, actor_id text NOT NULL REFERENCES staff,
  product_id text NOT NULL, revision integer NOT NULL, category text NOT NULL,
  available boolean NOT NULL, changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(site_id,product_id,revision), FOREIGN KEY(site_id,fingerprint) REFERENCES station_devices
);
REVOKE ALL ON menu_changes FROM PUBLIC,taukei_app;

CREATE FUNCTION station_command(site text, hostname text, actor text, ver integer, pin text, op text, args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE ctx jsonb; menu jsonb; item jsonb; product jsonb; extra jsonb; selected jsonb;
  line_sen bigint; total bigint:=0; lines jsonb:='[]'; qty int; rid uuid;
  pid text; revision_no integer;
  prior station_quotes%ROWTYPE; result jsonb; choice jsonb;
BEGIN
  ctx:=taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
  IF op='enroll' THEN
    UPDATE station_devices SET enrolled_at=clock_timestamp(),enrolled_by=actor
      WHERE site_id=site AND outlet_id=ctx->>'outletId' AND fingerprint=pin
        AND authorized_owner=actor AND ctx->>'role'='owner' AND NOT revoked AND enrolled_at IS NULL
        AND expires_at>clock_timestamp() AND challenge_hash=decode(args->>'digest','hex');
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    RETURN jsonb_build_object('installationId',site,'enrolled',true);
  END IF;
  PERFORM FROM station_devices WHERE site_id=site AND outlet_id=ctx->>'outletId'
    AND fingerprint=pin AND enrolled_at IS NOT NULL AND NOT revoked FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  IF op IN ('prices','price','create','publish') THEN
    IF ctx->>'role' IS DISTINCT FROM 'owner' OR NOT EXISTS(
      SELECT FROM station_devices WHERE site_id=site AND fingerprint=pin AND price_editor
        AND authorized_owner=actor AND enrolled_by=actor
    ) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    IF op='price' THEN
      PERFORM owner_price(site,hostname,actor,ver,pin,args->>'productId',args->>'modifierId',
        (args->>'expectedSen')::integer,(args->>'priceSen')::integer);
    ELSIF op IN ('create','publish') THEN
      LOCK TABLE outlet_products IN SHARE ROW EXCLUSIVE MODE;
      pid:=args->>'productId';
      IF pid IS NULL OR pid !~ '^[a-zA-Z0-9_-]{1,100}$' OR
        jsonb_typeof(args->'available') IS DISTINCT FROM 'boolean' OR
        coalesce(length(btrim(args->>'category')),0) NOT BETWEEN 1 AND 48 OR
        args->>'category' ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'INVALID_ITEM'; END IF;
      IF op='create' THEN
        IF coalesce(length(btrim(args->>'name')),0) NOT BETWEEN 1 AND 80 OR
          args->>'name' ~ '[[:cntrl:]]' OR coalesce((args->>'priceSen')::integer,0)<1
          THEN RAISE EXCEPTION 'INVALID_ITEM'; END IF;
        INSERT INTO menu_items(id,name,price_sen,active)
          VALUES(pid,btrim(args->>'name'),(args->>'priceSen')::integer,(args->>'available')::boolean)
          ON CONFLICT DO NOTHING;
        IF NOT FOUND THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
        INSERT INTO outlet_products(outlet_id,product_id,category)
          VALUES(ctx->>'outletId',pid,btrim(args->>'category')) RETURNING menu_revision INTO revision_no;
      ELSE
        IF EXISTS(SELECT FROM outlet_products WHERE product_id=pid AND outlet_id<>ctx->>'outletId')
          THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
        UPDATE outlet_products SET category=btrim(args->>'category'),menu_revision=menu_revision+1
          WHERE outlet_id=ctx->>'outletId' AND product_id=pid AND menu_revision=(args->>'revision')::integer
          RETURNING menu_revision INTO revision_no;
        IF NOT FOUND THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
        UPDATE menu_items SET active=(args->>'available')::boolean WHERE id=pid;
      END IF;
      INSERT INTO menu_changes(site_id,fingerprint,actor_id,product_id,revision,category,available)
        VALUES(site,pin,actor,pid,revision_no,btrim(args->>'category'),(args->>'available')::boolean);
    END IF;
    RETURN staff_catalog(site,hostname,actor,ver)||jsonb_build_object('inventory',COALESCE((
      SELECT jsonb_agg(jsonb_build_object('id',i.id,'name',i.name,'category',p.category,
        'priceSen',i.price_sen,'available',i.active,'revision',p.menu_revision) ORDER BY p.category,i.name,i.id)
      FROM outlet_products p JOIN menu_items i ON i.id=p.product_id
      WHERE p.outlet_id=ctx->>'outletId'),'[]'));
  END IF;
  IF op='catalog' THEN RETURN staff_catalog(site,hostname,actor,ver); END IF;
  IF op NOT IN ('quote','recover') OR ctx->>'role'<>'cashier' THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  rid:=(args->>'requestId')::uuid;
  PERFORM pg_advisory_xact_lock(hashtextextended(site||rid::text,0));
  PERFORM FROM shifts WHERE id=args->>'shiftId' AND staff_id=actor
    AND outlet_id=ctx->>'outletId' AND closed_at IS NULL AND opened_at<=clock_timestamp() FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  SELECT * INTO prior FROM station_quotes WHERE site_id=site AND request_id=rid;
  IF FOUND AND ((prior.snapshot->>'expiresAt')::timestamptz > clock_timestamp()) IS NOT TRUE THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN';
  END IF;
  IF op='recover' THEN
    IF NOT FOUND OR prior.actor_id IS DISTINCT FROM actor OR prior.fingerprint IS DISTINCT FROM pin
       OR prior.shift_key IS DISTINCT FROM (args->>'shiftId')
       THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    RETURN prior.snapshot;
  END IF;
  IF jsonb_typeof(args->'items') IS DISTINCT FROM 'array' OR
     jsonb_array_length(args->'items') NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'INVALID_CART';
  END IF;
  IF FOUND THEN
    IF prior.actor_id IS DISTINCT FROM actor OR prior.fingerprint IS DISTINCT FROM pin OR prior.cart<>args THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
    END IF;
    RETURN prior.snapshot;
  END IF;
  menu:=staff_catalog(site,hostname,actor,ver);
  FOR item IN SELECT value FROM jsonb_array_elements(args->'items') LOOP
    SELECT value INTO product FROM jsonb_array_elements(menu->'products') WHERE value->'id'=item->'productId';
    IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_CART'; END IF;
    qty:=(item->>'quantity')::integer;
    IF qty IS NULL OR qty NOT BETWEEN 1 AND 99 OR
       jsonb_typeof(item->'modifiers') IS DISTINCT FROM 'array' OR
       jsonb_array_length(item->'modifiers')>10 OR
       (SELECT count(*)<>count(DISTINCT value) FROM jsonb_array_elements(item->'modifiers')) THEN
      RAISE EXCEPTION 'INVALID_CART';
    END IF;
    line_sen:=(product->>'priceSen')::bigint;
    selected:='[]';
    FOR choice IN SELECT value FROM jsonb_array_elements(item->'modifiers') LOOP
      SELECT value INTO extra FROM jsonb_array_elements(product->'modifiers') WHERE value->'id'=choice;
      IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_CART'; END IF;
      selected:=selected||jsonb_build_array(extra);
      line_sen:=line_sen+(extra->>'priceSen')::bigint;
    END LOOP;
    total:=total+qty*line_sen;
    lines:=lines||jsonb_build_array((product-'modifiers')||jsonb_build_object(
      'quantity',qty,'modifiers',selected,'lineSen',qty*line_sen));
  END LOOP;
  IF total NOT BETWEEN 1 AND 2147483647 THEN RAISE EXCEPTION 'INVALID_CART'; END IF;
  result:=jsonb_build_object('installationId',site,'outletId',ctx->>'outletId','requestId',rid,
    'shiftId',args->>'shiftId','items',lines,'totalSen',total,'currency','MYR',
    'expiresAt',clock_timestamp()+interval '5 minutes');
  INSERT INTO station_quotes VALUES(site,pin,rid,actor,args->>'shiftId',args,result);
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) FROM PUBLIC,taukei_app;
COMMIT;
