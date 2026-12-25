-- Opt-in synthetic projection. Never writes to or allocates live cash receipts.
BEGIN;
CREATE SCHEMA table_lab;
REVOKE ALL ON SCHEMA table_lab FROM PUBLIC;
CREATE TABLE table_lab.service (
  site text PRIMARY KEY REFERENCES public.installations, document jsonb NOT NULL
);
CREATE TABLE table_lab.payments (
  site text REFERENCES table_lab.service, payment uuid, actor text NOT NULL REFERENCES public.staff,
  amount bigint NOT NULL CHECK(amount>0), created timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(site,payment)
);
CREATE TABLE table_lab.allocations (
  site text, ticket integer CHECK(ticket>0), payment uuid NOT NULL,
  amount bigint NOT NULL CHECK(amount>0), receipt uuid UNIQUE NOT NULL,
  PRIMARY KEY(site,ticket), FOREIGN KEY(site,payment) REFERENCES table_lab.payments
);
CREATE FUNCTION public.lab_open(inst text, hostname text, who text, ver integer, op text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE ctx jsonb; doc jsonb;
BEGIN
  IF NOT public.api_installation_ready(inst,ARRAY[hostname]) THEN RETURN NULL; END IF;
  IF who IS NOT NULL THEN
    ctx:=public.taukei_auth_context(inst,hostname,who,ver,NULL,clock_timestamp());
    IF ctx IS NULL THEN RETURN NULL; END IF;
    IF op IN ('advance','kitchen') THEN
      PERFORM FROM kitchen_access WHERE installation_id=inst AND staff_id=who
        AND merchant_id=ctx->>'merchantId' AND outlet_id=ctx->>'outletId' FOR SHARE;
      IF NOT FOUND THEN RETURN NULL; END IF;
    ELSIF op IN ('bills','settle') THEN
      PERFORM FROM shifts WHERE staff_id=who AND closed_at IS NULL FOR SHARE;
      IF NOT FOUND OR ctx->>'role'<>'cashier' THEN RETURN NULL; END IF;
    ELSIF ctx->>'role' NOT IN ('manager','owner') OR op NOT IN ('view','save','assign','close') THEN
      RETURN NULL;
    END IF;
  ELSIF op NOT IN ('view','quote','submit') THEN RETURN NULL;
  END IF;
  INSERT INTO table_lab.service VALUES(inst,'{}') ON CONFLICT DO NOTHING;
  SELECT document INTO doc FROM table_lab.service WHERE site=inst FOR UPDATE;
  RETURN doc;
END $$;
CREATE FUNCTION public.lab_store(inst text, doc jsonb, who text, settlement jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE line jsonb; total bigint:=0; pid uuid;
BEGIN
  UPDATE table_lab.service SET document=doc WHERE site=inst;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown site'; END IF;
  IF settlement IS NOT NULL THEN
    pid:=(settlement->>'key')::uuid;
    INSERT INTO table_lab.payments(site,payment,actor,amount) VALUES(inst,pid,who,(settlement->>'total')::bigint);
    FOR line IN SELECT value FROM jsonb_array_elements(settlement->'allocations') LOOP
      INSERT INTO table_lab.allocations VALUES(inst,(line->>'number')::integer,pid,(line->>'amount')::bigint,(line->>'receipt')::uuid);
      total:=total+(line->>'amount')::bigint;
    END LOOP;
    IF total IS DISTINCT FROM (settlement->>'total')::bigint THEN RAISE EXCEPTION 'Allocation mismatch'; END IF;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.lab_open,public.lab_store FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lab_open,public.lab_store TO taukei_app;
COMMIT;
