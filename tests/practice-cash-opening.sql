-- Install only on the disposable Central cluster in tests/enroll.sh.
BEGIN;
CREATE TABLE practice_receipts (
  site_id text, request_id uuid, result jsonb NOT NULL,
  PRIMARY KEY(site_id,request_id),
  FOREIGN KEY(site_id,request_id) REFERENCES station_quotes
);
REVOKE ALL ON practice_receipts FROM PUBLIC,taukei_app;
CREATE TABLE practice_abandonments (
  site_id text, request_id uuid, abandoned_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(site_id,request_id),
  FOREIGN KEY(site_id,request_id) REFERENCES station_quotes
);
REVOKE ALL ON practice_abandonments FROM PUBLIC,taukei_app;
CREATE TABLE practice_attempts (
  site_id text, request_id uuid, kind text CHECK(kind IN ('receipt','kitchen')),
  attempt uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
  consumed_at timestamptz,
  UNIQUE(site_id,request_id,kind,attempt),
  PRIMARY KEY(site_id,request_id,kind),
  FOREIGN KEY(site_id,request_id) REFERENCES station_print_pairs
);
REVOKE ALL ON practice_attempts FROM PUBLIC,taukei_app;
-- Administrator assigns a distinct, inspection-only enrollment.
CREATE TABLE practice_witnesses (
  site_id text, fingerprint text, PRIMARY KEY(site_id,fingerprint),
  FOREIGN KEY(site_id,fingerprint) REFERENCES station_devices
);
REVOKE ALL ON practice_witnesses FROM PUBLIC,taukei_app;
CREATE TABLE practice_inspections (
  attempt uuid NOT NULL UNIQUE,
  site_id text, request_id uuid, kind text CHECK(kind IN ('receipt','kitchen')),
  target uuid NOT NULL, reviewer text NOT NULL REFERENCES staff, fingerprint text NOT NULL,
  observed text NOT NULL CHECK(observed IN ('complete','missing','partial','duplicate','uncertain')),
  checked_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(site_id,request_id,kind),
  FOREIGN KEY(site_id,request_id) REFERENCES station_print_pairs,
  FOREIGN KEY(site_id,request_id,kind,attempt) REFERENCES practice_attempts(site_id,request_id,kind,attempt),
  FOREIGN KEY(site_id,fingerprint) REFERENCES station_devices
);
REVOKE ALL ON practice_inspections FROM PUBLIC,taukei_app;
-- Immutable authority for one exact opening decision per original intent and
-- canonical shift key. COMMITTED binds a real shift through committed_shift_id;
-- FENCED_NO_OPENING reserves the canonical shift without creating or changing
-- any shift or financial row. The fence records the original requested shift ID
-- and float for exact binding. Identity fields are never caller supplied.
CREATE TABLE practice_opening_intents (
  site_id text NOT NULL REFERENCES installations(installation_id),
  intent_id uuid NOT NULL,
  outlet_id text NOT NULL REFERENCES outlets(id),
  staff_id text NOT NULL REFERENCES staff(id),
  session_version integer NOT NULL CHECK(session_version > 0),
  device_fingerprint text NOT NULL,
  decision text NOT NULL,
  canonical_shift text NOT NULL,
  shift_id text NOT NULL,
  committed_shift_id text REFERENCES shifts(id),
  opening_sen integer NOT NULL CHECK(opening_sen BETWEEN 0 AND 99999999),
  opened_at timestamptz NOT NULL,
  CONSTRAINT practice_opening_intent_pk PRIMARY KEY(site_id, intent_id),
  CONSTRAINT practice_opening_canonical_unique UNIQUE(site_id, canonical_shift),
  CONSTRAINT practice_opening_shift_unique UNIQUE(site_id, shift_id),
  CONSTRAINT practice_opening_committed_shift_unique UNIQUE(committed_shift_id),
  CONSTRAINT practice_opening_decision_values
    CHECK(decision IN ('COMMITTED','FENCED_NO_OPENING')),
  CONSTRAINT practice_opening_decision_binding CHECK(
    (decision='COMMITTED' AND committed_shift_id IS NOT NULL AND committed_shift_id=shift_id)
    OR (decision='FENCED_NO_OPENING' AND committed_shift_id IS NULL)),
  CONSTRAINT practice_opening_canonical_binding CHECK(
    canonical_shift = site_id||':canonical-shift:'||outlet_id||':'||staff_id||':'||lower(shift_id)),
  FOREIGN KEY(site_id, device_fingerprint) REFERENCES station_devices(site_id, fingerprint)
);
REVOKE ALL ON practice_opening_intents FROM PUBLIC,taukei_app;
-- One live shift per cashier/outlet scope, independent of opening intent IDs.
CREATE UNIQUE INDEX practice_one_live_shift_per_cashier
  ON shifts(staff_id,outlet_id) WHERE closed_at IS NULL;
CREATE FUNCTION practice_opening_intent_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'Opening intent evidence is immutable' USING ERRCODE='55000';
END $$;
REVOKE ALL ON FUNCTION practice_opening_intent_immutable() FROM PUBLIC,taukei_app;
CREATE TRIGGER practice_opening_intent_immutable
  BEFORE UPDATE OR DELETE ON practice_opening_intents
  FOR EACH ROW EXECUTE FUNCTION practice_opening_intent_immutable();

CREATE FUNCTION practice_cash(site text, hostname text, actor text, ver integer, pin text, op text, args jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
  rid uuid:=(args->>'requestId')::uuid;
  tender integer:=(args->>'tenderedSen')::integer;
  q station_quotes%ROWTYPE;
  ctx jsonb;
  intent_row practice_opening_intents%ROWTYPE;
  decision_row practice_opening_intents%ROWTYPE;
  evidence_at timestamptz;
  canonical text;
  sh shifts%ROWTYPE;
  inserted integer;
  ticket jsonb; basket jsonb; sale jsonb; expected jsonb; fp text;
BEGIN
  IF site IS DISTINCT FROM 'central' OR hostname IS DISTINCT FROM 'pos.example.org'
     OR op IS NULL OR op NOT IN ('open','opening','opening-lookup','opening-reconcile','opening-scope','practice','receipt','reconcile','dispatch','inspection','consume')
     OR (op<>'inspection' AND actor IS DISTINCT FROM 'clerk') THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN';
  END IF;
  PERFORM station_command(site,hostname,actor,ver,pin,'catalog','{}');
  IF op NOT IN ('opening','opening-lookup','opening-reconcile','opening-scope') THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(site||rid::text,0));
  END IF;
  IF op <> 'inspection' AND EXISTS (
    SELECT FROM practice_witnesses WHERE site_id=site AND fingerprint=pin
  ) THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  IF op IN ('opening','opening-lookup','opening-reconcile') THEN
    IF jsonb_typeof(args) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(args)) <> 4
       OR jsonb_typeof(args->'expectedScope') IS DISTINCT FROM 'object'
       OR jsonb_typeof(args->'intentId') IS DISTINCT FROM 'string'
       OR args->>'intentId' !~ '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
       OR jsonb_typeof(args->'shiftId') IS DISTINCT FROM 'string'
       OR args->>'shiftId' !~ '^[a-zA-Z0-9_-]{1,100}$'
       OR jsonb_typeof(args->'openingSen') IS DISTINCT FROM 'number'
       OR args->>'openingSen' !~ '^[0-9]{1,8}$' THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    ctx:=taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
    IF ctx->>'role' IS DISTINCT FROM 'cashier'
       OR ctx->>'installationId' IS DISTINCT FROM site
       OR ctx->>'staffId' IS DISTINCT FROM actor
       OR ctx->>'outletId' IS DISTINCT FROM 'outlet-central'
       -- Expected scope is an equality precondition, never identity authority.
       OR args->'expectedScope' IS DISTINCT FROM jsonb_build_object(
         'installationId',ctx->>'installationId','outletId',ctx->>'outletId',
         'staffId',ctx->>'staffId','sessionVersion',(ctx->>'sessionVersion')::integer,
         'deviceFingerprint',pin) THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    IF op='opening-lookup' THEN
      -- Ordinary lookup is read-only: no advisory locks, writes, or scope reservation;
      -- station_command/taukei_auth_context SHARE locks still apply.
      SELECT * INTO intent_row FROM practice_opening_intents
        WHERE site_id=site AND intent_id=(args->>'intentId')::uuid;
      IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
      -- Denied binding is indistinguishable from absence to avoid an existence oracle.
      IF intent_row.outlet_id IS DISTINCT FROM ctx->>'outletId'
         OR intent_row.staff_id IS DISTINCT FROM ctx->>'staffId'
         OR intent_row.session_version IS DISTINCT FROM (ctx->>'sessionVersion')::integer
         OR intent_row.device_fingerprint IS DISTINCT FROM pin THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      -- Stored canonical/decision bindings are re-derived on read; malformed rows fail closed.
      IF intent_row.canonical_shift IS DISTINCT FROM
           (site||':canonical-shift:'||intent_row.outlet_id||':'||intent_row.staff_id||':'||lower(intent_row.shift_id))
         OR intent_row.decision IS NULL
         OR intent_row.opened_at IS NULL
         OR intent_row.decision NOT IN ('COMMITTED','FENCED_NO_OPENING')
         OR (intent_row.decision='COMMITTED' AND
             (intent_row.committed_shift_id IS NULL OR intent_row.committed_shift_id IS DISTINCT FROM intent_row.shift_id))
         OR (intent_row.decision='FENCED_NO_OPENING' AND intent_row.committed_shift_id IS NOT NULL) THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      IF intent_row.shift_id IS DISTINCT FROM args->>'shiftId'
         OR intent_row.opening_sen IS DISTINCT FROM (args->>'openingSen')::integer THEN
        RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
      END IF;
      IF intent_row.decision='FENCED_NO_OPENING' THEN
        RETURN jsonb_build_object('installationId',site,'outletId',intent_row.outlet_id,
          'staffId',intent_row.staff_id,'sessionVersion',intent_row.session_version,
          'deviceFingerprint',intent_row.device_fingerprint,
          'intentId',intent_row.intent_id,'shiftId',intent_row.shift_id,
          'openingSen',intent_row.opening_sen,'openedAt',intent_row.opened_at,
          'practice',true,'decision','FENCED_NO_OPENING','status','FENCED_NO_OPENING');
      END IF;
      SELECT * INTO sh FROM shifts WHERE id=intent_row.committed_shift_id;
      IF NOT FOUND
         OR sh.staff_id IS DISTINCT FROM intent_row.staff_id
         OR sh.outlet_id IS DISTINCT FROM intent_row.outlet_id
         OR sh.opening_float_sen IS DISTINCT FROM intent_row.opening_sen
         OR sh.opened_at IS DISTINCT FROM intent_row.opened_at THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      RETURN jsonb_build_object('installationId',site,'outletId',intent_row.outlet_id,
        'staffId',intent_row.staff_id,'sessionVersion',intent_row.session_version,
        'deviceFingerprint',intent_row.device_fingerprint,
        'intentId',intent_row.intent_id,'shiftId',intent_row.shift_id,
        'openingSen',intent_row.opening_sen,'openedAt',intent_row.opened_at,
        'practice',true,'decision','COMMITTED',
        'status',CASE WHEN sh.closed_at IS NULL THEN 'open' ELSE 'closed' END);
    END IF;
    -- Opening and reconciliation share the same stable scope/intent/shift locks.
    PERFORM pg_advisory_xact_lock(hashtextextended(site||':open:'||actor,0));
    PERFORM pg_advisory_xact_lock(hashtextextended(site||':opening:'||(args->>'intentId'),0));
    PERFORM pg_advisory_xact_lock(hashtextextended(site||':opening-shift:'||(args->>'shiftId'),0));
    -- Revalidate authentication and device after all waits.
    PERFORM station_command(site,hostname,actor,ver,pin,'catalog','{}');
    ctx:=taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
    IF ctx->>'role' IS DISTINCT FROM 'cashier'
       OR ctx->>'installationId' IS DISTINCT FROM site
       OR ctx->>'staffId' IS DISTINCT FROM actor
       OR ctx->>'outletId' IS DISTINCT FROM 'outlet-central'
       -- Expected scope is an equality precondition, never identity authority.
       OR args->'expectedScope' IS DISTINCT FROM jsonb_build_object(
         'installationId',ctx->>'installationId','outletId',ctx->>'outletId',
         'staffId',ctx->>'staffId','sessionVersion',(ctx->>'sessionVersion')::integer,
         'deviceFingerprint',pin) THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    canonical:=site||':canonical-shift:'||(ctx->>'outletId')||':'||(ctx->>'staffId')||':'
      ||lower(args->>'shiftId');
    SELECT * INTO intent_row FROM practice_opening_intents
      WHERE site_id=site AND intent_id=(args->>'intentId')::uuid FOR SHARE;
    IF FOUND THEN
      -- Denied binding is indistinguishable from absence to avoid an existence oracle.
      IF intent_row.outlet_id IS DISTINCT FROM ctx->>'outletId'
         OR intent_row.staff_id IS DISTINCT FROM ctx->>'staffId'
         OR intent_row.session_version IS DISTINCT FROM (ctx->>'sessionVersion')::integer
         OR intent_row.device_fingerprint IS DISTINCT FROM pin THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      -- Stored canonical/decision bindings are re-derived on read; malformed rows fail closed.
      IF intent_row.canonical_shift IS DISTINCT FROM
           (site||':canonical-shift:'||intent_row.outlet_id||':'||intent_row.staff_id||':'||lower(intent_row.shift_id))
         OR intent_row.decision IS NULL
         OR intent_row.opened_at IS NULL
         OR intent_row.decision NOT IN ('COMMITTED','FENCED_NO_OPENING')
         OR (intent_row.decision='COMMITTED' AND
             (intent_row.committed_shift_id IS NULL OR intent_row.committed_shift_id IS DISTINCT FROM intent_row.shift_id))
         OR (intent_row.decision='FENCED_NO_OPENING' AND intent_row.committed_shift_id IS NOT NULL) THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      IF intent_row.shift_id IS DISTINCT FROM args->>'shiftId'
         OR intent_row.opening_sen IS DISTINCT FROM (args->>'openingSen')::integer THEN
        RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
      END IF;
      IF intent_row.decision='FENCED_NO_OPENING' THEN
        IF op='opening-reconcile' THEN
          RETURN jsonb_build_object('installationId',site,'outletId',intent_row.outlet_id,
            'staffId',intent_row.staff_id,'sessionVersion',intent_row.session_version,
            'deviceFingerprint',intent_row.device_fingerprint,
            'intentId',intent_row.intent_id,'shiftId',intent_row.shift_id,
            'openingSen',intent_row.opening_sen,'openedAt',intent_row.opened_at,
            'practice',true,'decision','FENCED_NO_OPENING','status','FENCED_NO_OPENING');
        END IF;
        RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
      END IF;
      -- Existing committed history wins; it is never fenced or rewritten.
      SELECT * INTO sh FROM shifts WHERE id=intent_row.committed_shift_id FOR SHARE;
      IF NOT FOUND
         OR sh.staff_id IS DISTINCT FROM intent_row.staff_id
         OR sh.outlet_id IS DISTINCT FROM intent_row.outlet_id
         OR sh.opening_float_sen IS DISTINCT FROM intent_row.opening_sen
         OR sh.opened_at IS DISTINCT FROM intent_row.opened_at THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      IF op='opening-reconcile' THEN
        RETURN jsonb_build_object('installationId',site,'outletId',intent_row.outlet_id,
          'staffId',intent_row.staff_id,'sessionVersion',intent_row.session_version,
          'deviceFingerprint',intent_row.device_fingerprint,
          'intentId',intent_row.intent_id,'shiftId',intent_row.shift_id,
          'openingSen',intent_row.opening_sen,'openedAt',intent_row.opened_at,
          'practice',true,'decision','COMMITTED',
          'status',CASE WHEN sh.closed_at IS NULL THEN 'open' ELSE 'closed' END);
      END IF;
      IF sh.closed_at IS NOT NULL THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      RETURN jsonb_build_object('installationId',site,'outletId',intent_row.outlet_id,
        'staffId',intent_row.staff_id,'sessionVersion',intent_row.session_version,
        'deviceFingerprint',intent_row.device_fingerprint,
        'intentId',intent_row.intent_id,'shiftId',intent_row.shift_id,
        'openingSen',intent_row.opening_sen,'openedAt',intent_row.opened_at,
        'practice',true,'decision','COMMITTED','status','open');
    END IF;
    -- Detect valid and malformed decisions, including case variants of the requested shift.
    SELECT * INTO decision_row FROM practice_opening_intents
      WHERE site_id=site
        AND (canonical_shift=canonical OR lower(shift_id)=lower(args->>'shiftId'))
      LIMIT 1 FOR SHARE;
    IF FOUND THEN
      IF decision_row.canonical_shift IS DISTINCT FROM
           (site||':canonical-shift:'||decision_row.outlet_id||':'||decision_row.staff_id||':'||lower(decision_row.shift_id))
         OR decision_row.decision IS NULL
         OR decision_row.opened_at IS NULL
         OR decision_row.decision NOT IN ('COMMITTED','FENCED_NO_OPENING')
         OR (decision_row.decision='COMMITTED' AND
             (decision_row.committed_shift_id IS NULL OR decision_row.committed_shift_id IS DISTINCT FROM decision_row.shift_id))
         OR (decision_row.decision='FENCED_NO_OPENING' AND decision_row.committed_shift_id IS NOT NULL) THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
    END IF;
    IF op='opening' THEN
      IF EXISTS (SELECT FROM shifts WHERE staff_id=actor AND outlet_id='outlet-central'
                 AND closed_at IS NULL AND lower(id)<>lower(args->>'shiftId'))
         OR EXISTS (SELECT FROM shifts WHERE lower(id)=lower(args->>'shiftId')) THEN
        RAISE EXCEPTION 'REQUEST_INCOMPLETE';
      END IF;
      INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id)
        VALUES(args->>'shiftId',actor,clock_timestamp(),(args->>'openingSen')::integer,'outlet-central')
        ON CONFLICT (id) DO NOTHING;
      GET DIAGNOSTICS inserted = ROW_COUNT;
      IF inserted <> 1 THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
      SELECT * INTO sh FROM shifts WHERE id=args->>'shiftId' AND staff_id=actor
        AND outlet_id='outlet-central' AND opening_float_sen=(args->>'openingSen')::integer
        AND closed_at IS NULL FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
      INSERT INTO practice_opening_intents(site_id,intent_id,outlet_id,staff_id,session_version,
          device_fingerprint,decision,canonical_shift,shift_id,committed_shift_id,opening_sen,opened_at)
        VALUES(site,(args->>'intentId')::uuid,ctx->>'outletId',ctx->>'staffId',
          (ctx->>'sessionVersion')::integer,pin,'COMMITTED',canonical,sh.id,sh.id,
          sh.opening_float_sen,sh.opened_at);
      RETURN jsonb_build_object('installationId',site,'outletId',ctx->>'outletId',
        'staffId',sh.staff_id,'sessionVersion',(ctx->>'sessionVersion')::integer,
        'deviceFingerprint',pin,
        'intentId',args->>'intentId','shiftId',sh.id,'openingSen',sh.opening_float_sen,
        'openedAt',sh.opened_at,'practice',true,'decision','COMMITTED','status','open');
    END IF;
    -- Reconciliation records only an immutable no-opening decision.
    IF EXISTS (SELECT FROM shifts WHERE id=args->>'shiftId')
       OR EXISTS (SELECT FROM shifts WHERE lower(id)=lower(args->>'shiftId'))
       OR EXISTS (SELECT FROM shifts WHERE staff_id=actor AND outlet_id='outlet-central'
                  AND closed_at IS NULL) THEN
      RAISE EXCEPTION 'REQUEST_INCOMPLETE';
    END IF;
    evidence_at:=clock_timestamp();
    INSERT INTO practice_opening_intents(site_id,intent_id,outlet_id,staff_id,session_version,
        device_fingerprint,decision,canonical_shift,shift_id,committed_shift_id,opening_sen,opened_at)
      VALUES(site,(args->>'intentId')::uuid,ctx->>'outletId',ctx->>'staffId',
        (ctx->>'sessionVersion')::integer,pin,'FENCED_NO_OPENING',canonical,
        args->>'shiftId',NULL,(args->>'openingSen')::integer,evidence_at);
    RETURN jsonb_build_object('installationId',site,'outletId',ctx->>'outletId',
      'staffId',ctx->>'staffId','sessionVersion',(ctx->>'sessionVersion')::integer,
      'deviceFingerprint',pin,
      'intentId',args->>'intentId','shiftId',args->>'shiftId',
      'openingSen',(args->>'openingSen')::integer,'openedAt',evidence_at,'practice',true,
      'decision','FENCED_NO_OPENING','status','FENCED_NO_OPENING');
  END IF;
  IF op='opening-scope' THEN
    -- Read-only scope read: no advisory locks, writes, or shift/intent reads.
    IF jsonb_typeof(args) IS DISTINCT FROM 'object' OR (SELECT count(*) FROM jsonb_object_keys(args)) <> 0 THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    ctx:=taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
    IF ctx->>'role' IS DISTINCT FROM 'cashier'
       OR ctx->>'installationId' IS DISTINCT FROM site
       OR ctx->>'staffId' IS DISTINCT FROM actor
       OR ctx->>'outletId' IS DISTINCT FROM 'outlet-central' THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    IF NOT EXISTS (SELECT FROM station_devices WHERE site_id=site AND outlet_id=ctx->>'outletId'
        AND fingerprint=pin AND enrolled_at IS NOT NULL AND NOT revoked) THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    -- Eligibility is permission to attempt/reconcile only: it does not assert
    -- that a new shift can open or that no live shift/intent exists. Opening
    -- and reconciliation revalidate current authority under their own locks.
    RETURN jsonb_build_object('schemaVersion',1,
      'installationId',ctx->>'installationId','outletId',ctx->>'outletId',
      'staffId',ctx->>'staffId','sessionVersion',(ctx->>'sessionVersion')::integer,
      'deviceFingerprint',pin,'openingEvidenceEligible',true);
  END IF;
  IF op='open' THEN
    IF taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp())->>'role'
         IS DISTINCT FROM 'cashier' OR jsonb_typeof(args) IS DISTINCT FROM 'object'
       OR jsonb_typeof(args->'shiftId') IS DISTINCT FROM 'string'
       OR args->>'shiftId' !~ '^[a-zA-Z0-9_-]{1,100}$'
       OR jsonb_typeof(args->'openingSen') IS DISTINCT FROM 'number'
       OR args->>'openingSen' !~ '^[0-9]{1,8}$' THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    -- Serialize different IDs too. An exact retry never edits or reopens a shift.
    PERFORM pg_advisory_xact_lock(hashtextextended(site||':open:'||actor,0));
    -- Revalidate device and authorization after waiting, then honor decisions.
    PERFORM station_command(site,hostname,actor,ver,pin,'catalog','{}');
    ctx:=taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp());
    IF ctx->>'role' IS DISTINCT FROM 'cashier'
       OR ctx->>'installationId' IS DISTINCT FROM site
       OR ctx->>'staffId' IS DISTINCT FROM actor
       OR ctx->>'outletId' IS DISTINCT FROM 'outlet-central' THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    canonical:=site||':canonical-shift:'||(ctx->>'outletId')||':'||(ctx->>'staffId')||':'
      ||lower(args->>'shiftId');
    IF EXISTS (SELECT FROM practice_opening_intents WHERE site_id=site
               AND (canonical_shift=canonical OR lower(shift_id)=lower(args->>'shiftId'))) THEN
      RAISE EXCEPTION 'REQUEST_INCOMPLETE';
    END IF;
    IF EXISTS (SELECT FROM shifts WHERE lower(id)=lower(args->>'shiftId')
               AND id<>args->>'shiftId') THEN
      RAISE EXCEPTION 'REQUEST_INCOMPLETE';
    END IF;
    IF EXISTS (SELECT FROM shifts WHERE staff_id=actor AND outlet_id='outlet-central'
               AND closed_at IS NULL AND id<>args->>'shiftId') THEN
      RAISE EXCEPTION 'REQUEST_INCOMPLETE';
    END IF;
    INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id)
      VALUES(args->>'shiftId',actor,clock_timestamp(),(args->>'openingSen')::integer,'outlet-central')
      ON CONFLICT (id) DO NOTHING;
    PERFORM FROM shifts WHERE id=args->>'shiftId' AND staff_id=actor AND outlet_id='outlet-central'
      AND opening_float_sen=(args->>'openingSen')::integer AND closed_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    RETURN jsonb_build_object('installationId',site,'outletId','outlet-central',
                              'shiftId',args->>'shiftId','openingSen',(args->>'openingSen')::integer,
                              'practice',true,'status','open');
  END IF;
  IF op='consume' THEN
    -- Single-use external fence. A lost response permanently holds this attempt.
    PERFORM FROM station_quotes sq JOIN station_devices d USING(site_id,fingerprint)
      JOIN shifts sh ON sh.id=sq.shift_key AND sh.staff_id=sq.actor_id AND sh.outlet_id=d.outlet_id
      WHERE sq.site_id=site AND sq.request_id=rid AND sq.actor_id=actor
        AND sq.shift_key=args->>'shiftId' AND sh.closed_at IS NULL AND d.fingerprint=pin
        AND d.print_enabled AND d.enrolled_by=d.authorized_owner AND NOT d.revoked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    UPDATE practice_attempts a SET consumed_at=clock_timestamp()
      FROM station_print_pairs j,practice_receipts r
      WHERE j.site_id=site AND j.request_id=rid AND j.claimed_at IS NOT NULL
        AND r.site_id=site AND r.request_id=rid AND r.result->>'orderNumber'=args->>'orderNumber'
        AND a.site_id=site AND a.request_id=rid AND a.kind=args->>'kind'
        AND a.attempt::text=args->>'attempt' AND a.consumed_at IS NULL
        AND args->>'target'=CASE a.kind WHEN 'receipt' THEN j.receipt_id::text ELSE j.order_id::text END;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    RETURN jsonb_build_object('attempt',args->>'attempt','target',args->>'target','kind',args->>'kind');
  END IF;
  IF op='inspection' THEN
    -- An observation never unlocks the printer or changes a financial record.
    IF taukei_auth_context(site,hostname,actor,ver,NULL,clock_timestamp())->>'role'
        IS DISTINCT FROM 'owner' THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    PERFORM FROM station_quotes sq
      JOIN station_devices d USING(site_id,fingerprint)
      JOIN shifts sh ON sh.id=sq.shift_key AND sh.staff_id=sq.actor_id AND sh.outlet_id=d.outlet_id
      WHERE sq.site_id=site AND sq.request_id=rid AND sq.actor_id<>actor
        AND sq.shift_key=args->>'shiftId' AND sh.closed_at IS NULL
        AND d.fingerprint<>pin AND d.authorized_owner=actor AND d.enrolled_by=actor
        AND d.print_enabled AND NOT d.revoked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    PERFORM FROM practice_witnesses w JOIN station_devices d USING(site_id,fingerprint)
      WHERE w.site_id=site AND w.fingerprint=pin AND d.enrolled_by=actor AND d.authorized_owner=actor
        AND NOT d.print_enabled AND NOT d.price_editor AND NOT d.revoked FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    PERFORM FROM station_print_pairs j WHERE j.site_id=site AND j.request_id=rid
      AND j.claimed_at IS NOT NULL
      AND EXISTS (SELECT FROM practice_receipts r WHERE r.site_id=site AND r.request_id=rid
        AND r.result->>'orderNumber'=args->>'orderNumber')
      AND EXISTS (SELECT FROM practice_attempts a WHERE a.site_id=site AND a.request_id=rid
        AND a.consumed_at IS NOT NULL AND a.kind=args->>'kind' AND a.attempt::text=args->>'attempt')
      AND args->>'target'=CASE args->>'kind'
        WHEN 'receipt' THEN j.receipt_id::text WHEN 'kitchen' THEN j.order_id::text END
      FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    INSERT INTO practice_inspections(attempt,site_id,request_id,kind,target,reviewer,fingerprint,observed)
      VALUES((args->>'attempt')::uuid,site,rid,args->>'kind',(args->>'target')::uuid,actor,pin,args->>'observed')
      ON CONFLICT DO NOTHING;
    SELECT jsonb_build_object('attempt',i.attempt,'kind',i.kind,'target',i.target,'observed',i.observed,
      'checkedAt',i.checked_at,'reviewer',i.reviewer) INTO expected
      FROM practice_inspections i WHERE i.site_id=site AND i.request_id=rid
        AND i.attempt::text=args->>'attempt' AND i.kind=args->>'kind' AND i.target::text=args->>'target' AND i.reviewer=actor
        AND i.fingerprint=pin AND i.observed=args->>'observed';
    IF NOT FOUND THEN RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT'; END IF;
    RETURN expected;
  END IF;
  SELECT * INTO q FROM station_quotes WHERE site_id=site AND request_id=rid
    AND actor_id=actor AND fingerprint=pin AND shift_key=args->>'shiftId' FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
  SELECT result INTO sale FROM practice_receipts WHERE site_id=site AND request_id=rid;
  IF op='dispatch' THEN
    IF NOT EXISTS (SELECT FROM station_devices WHERE site_id=site AND fingerprint=pin
        AND print_enabled AND enrolled_by=authorized_owner AND NOT revoked FOR SHARE) THEN
      RAISE EXCEPTION 'STAFF_FORBIDDEN';
    END IF;
    PERFORM FROM shifts WHERE id=q.shift_key AND staff_id=actor
      AND outlet_id=sale->>'outletId' AND closed_at IS NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'STAFF_FORBIDDEN'; END IF;
    -- The pair owns the original queued event even after the kitchen advances
    -- the live ticket. Claim the immutable initial print snapshot, not the
    -- ticket's current preparing or ready state.
    PERFORM FROM kitchen_tickets k
      JOIN station_print_pairs j ON j.order_id=k.order_id
      JOIN outbox_events e ON e.id=j.event_id
      WHERE j.site_id=site AND j.request_id=rid AND j.claimed_at IS NULL
        AND j.receipt_id::text=args->>'receiptId'
        AND j.receipt_id::text=sale->>'receiptId' AND k.order_id::text=sale->>'orderId'
        AND k.installation_id=site AND k.outlet_id=sale->>'outletId'
        AND e.status='published' AND e.revision=1 AND e.topic='order.updated'
        AND e.order_id=k.order_id AND e.sale_id::text=sale->>'saleId'
      FOR SHARE OF k,e FOR UPDATE OF j;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    PERFORM FROM api_kitchen_tickets(site,hostname,actor,ver,NULL,clock_timestamp()) t
      WHERE t->>'orderId'=sale->>'orderId';
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    SELECT jsonb_build_object(
      'schemaVersion',1,'type','order.updated','eventId',e.id,'orderId',k.order_id,
      'revision',e.revision,'orderNumber',o.order_number::text,'stage','queued',
      'createdAt',e.payload->>'createdAt',
      'items',(SELECT jsonb_agg(jsonb_build_object(
          'name',item.product_name,'quantity',item.quantity,
          'modifiers',ARRAY(SELECT m->>'name' FROM jsonb_array_elements(item.modifiers) m)
        ) ORDER BY item.line_number) FROM order_items item WHERE item.order_id=k.order_id)
    ) INTO ticket
      FROM station_print_pairs j JOIN outbox_events e ON e.id=j.event_id
        JOIN kitchen_tickets k ON k.order_id=j.order_id
        JOIN orders o ON o.id=k.order_id
      WHERE j.site_id=site AND j.request_id=rid AND j.claimed_at IS NULL
        AND j.receipt_id::text=args->>'receiptId'
        AND k.installation_id=site AND k.outlet_id=sale->>'outletId'
        AND e.status='published' AND e.revision=1 AND e.topic='order.updated'
        AND e.order_id=k.order_id AND e.sale_id::text=sale->>'saleId'
        AND o.sale_id=e.sale_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    UPDATE station_print_pairs SET claimed_at=clock_timestamp()
      WHERE site_id=site AND request_id=rid AND claimed_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
    INSERT INTO practice_attempts(site_id,request_id,kind)
      VALUES(site,rid,'receipt'),(site,rid,'kitchen');
    RETURN jsonb_build_object('installationId',site,'sale',sale,'ticket',ticket,
      'attempts',(SELECT jsonb_object_agg(kind,attempt) FROM practice_attempts
        WHERE site_id=site AND request_id=rid));
  ELSIF FOUND THEN
    IF op='practice' AND tender IS DISTINCT FROM (sale->>'tenderedSen')::integer THEN
      RAISE EXCEPTION 'IDEMPOTENCY_CONFLICT';
    END IF;
    RETURN sale;
  END IF;
  -- The same request lock serializes this decision against delayed sale writes.
  -- A committed receipt wins. Otherwise persist an irreversible fence for this ticket.
  IF op='reconcile' THEN
    INSERT INTO practice_abandonments(site_id,request_id) VALUES(site,rid)
      ON CONFLICT DO NOTHING;
  END IF;
  IF op IN ('receipt','reconcile') AND EXISTS(SELECT FROM practice_abandonments a
    WHERE a.site_id=site AND a.request_id=rid) THEN
    RETURN jsonb_build_object('installationId',site,'outletId',q.snapshot->>'outletId',
      'requestId',rid,'shiftId',q.shift_key,'practice',true,'status','abandoned');
  END IF;
  IF op='receipt' OR EXISTS(SELECT FROM practice_abandonments a
    WHERE a.site_id=site AND a.request_id=rid) THEN
    RAISE EXCEPTION 'REQUEST_INCOMPLETE';
  END IF;
  PERFORM station_command(site,hostname,actor,ver,pin,'recover',args);
  IF EXISTS(SELECT FROM jsonb_array_elements(q.cart->'items') item
    WHERE NOT EXISTS(SELECT FROM outlet_products WHERE outlet_id=q.snapshot->>'outletId'
      AND product_id=item->>'productId' FOR SHARE)) THEN
    RAISE EXCEPTION 'STAFF_FORBIDDEN';
  END IF;
  SELECT jsonb_agg(jsonb_build_object('productId',i->'productId','quantity',i->'quantity',
      'modifierIds',i->'modifiers') ORDER BY n)
    INTO basket FROM jsonb_array_elements(q.cart->'items') WITH ORDINALITY a(i,n);
  SELECT jsonb_agg(jsonb_build_object('productId',i->'id','name',i->'name',
      'quantity',i->'quantity','modifiers',i->'modifiers','lineNumber',n,
      'lineTotalSen',i->'lineSen','unitPriceSen',(i->>'lineSen')::int/(i->>'quantity')::int) ORDER BY n)
    INTO expected FROM jsonb_array_elements(q.snapshot->'items') WITH ORDINALITY a(i,n);
  fp:=encode(sha256(convert_to(jsonb_build_array(rid,basket,tender)::text,'UTF8')),'hex');
  sale:=api_create_sale_scoped(site,hostname,actor,ver,NULL,
    rid::text,q.shift_key,rid::text,fp,basket,'cash',tender,clock_timestamp());
  IF sale->'totalSen' IS DISTINCT FROM q.snapshot->'totalSen' OR
     sale->'lines' IS DISTINCT FROM expected THEN RAISE EXCEPTION 'QUOTE_CHANGED'; END IF;
  sale:=sale||jsonb_build_object('installationId',site,'outletId',q.snapshot->'outletId',
    'requestId',rid,'shiftId',q.shift_key,'practice',true);
  INSERT INTO practice_receipts VALUES(site,rid,sale);
  INSERT INTO station_print_pairs(site_id,request_id,receipt_id,order_id,event_id)
    SELECT site,rid,r.id,o.id,e.id FROM orders o
    JOIN receipts r ON r.order_id=o.id AND r.id::text=sale->>'receiptId'
    JOIN outbox_events e ON e.order_id=o.id AND e.sale_id=o.sale_id AND e.revision=1
    WHERE o.id::text=sale->>'orderId' AND o.checkout_id=rid::text
      AND o.sale_id::text=sale->>'saleId' AND o.shift_id=q.shift_key AND o.staff_id=actor;
  IF NOT FOUND THEN RAISE EXCEPTION 'REQUEST_INCOMPLETE'; END IF;
  RETURN sale;
END $$;
REVOKE ALL ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) TO taukei_app;
COMMIT;
