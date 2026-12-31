-- Provision only in the dedicated synthetic test database, after its fixture.
BEGIN;
DO $$ BEGIN
  IF (SELECT count(*) FROM public.installations) <> 1 OR NOT EXISTS (
    SELECT FROM public.installations WHERE installation_id='bakaris-synthetic'
      AND allowed_host='pos.bakaris-synthetic.test' AND outlet_id='outlet-bakaris-synthetic'
      AND merchant_id='merchant-bakaris-synthetic'
  ) THEN RAISE EXCEPTION 'Expected dedicated Bakaris synthetic installation'; END IF;
END $$;
CREATE TABLE public.synthetic_shift_counts (
  event_id uuid PRIMARY KEY,
  shift_id text NOT NULL UNIQUE REFERENCES public.shifts(id),
  actor text NOT NULL REFERENCES public.staff(id),
  amount_sen integer NOT NULL CHECK (amount_sen>=0),
  receipt jsonb NOT NULL
);
REVOKE ALL ON public.synthetic_shift_counts FROM PUBLIC, taukei_app;
CREATE FUNCTION public.synthetic_count_immutable() RETURNS trigger LANGUAGE plpgsql
  SET search_path=pg_catalog,public AS $$ BEGIN
  RAISE EXCEPTION 'IMMUTABLE_COUNT' USING ERRCODE='P0001';
END $$;
CREATE TRIGGER synthetic_count_immutable BEFORE UPDATE OR DELETE ON public.synthetic_shift_counts
  FOR EACH ROW EXECUTE FUNCTION public.synthetic_count_immutable();
CREATE FUNCTION public.synthetic_intent_guard() RETURNS trigger LANGUAGE plpgsql
  SET search_path=pg_catalog,public AS $$ BEGIN
  PERFORM FROM public.shifts WHERE id=NEW.shift_id AND closed_at IS NULL FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'SHIFT_UNAVAILABLE' USING ERRCODE='P0001'; END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER synthetic_intent_guard BEFORE INSERT ON public.cash_intents
  FOR EACH ROW EXECUTE FUNCTION public.synthetic_intent_guard();
REVOKE ALL ON FUNCTION public.synthetic_count_immutable(),public.synthetic_intent_guard() FROM PUBLIC;
CREATE FUNCTION public.synthetic_shift_close(inst text, hostname text, who text, ver integer,
  sess text, at_time timestamptz, sid text, eid uuid, amount integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE ctx jsonb; sh public.shifts%ROWTYPE; old public.synthetic_shift_counts%ROWTYPE;
  sales bigint; expected bigint; result jsonb;
BEGIN
  IF inst IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos.bakaris-synthetic.test'
    OR sid IS NULL OR eid IS NULL OR amount IS NULL OR amount<0 THEN RETURN NULL; END IF;
  LOCK TABLE public.installations IN SHARE MODE;
  IF (SELECT count(*) FROM public.installations) <> 1 OR NOT EXISTS (
    SELECT FROM public.installations WHERE installation_id=inst AND allowed_host=hostname
      AND outlet_id='outlet-bakaris-synthetic' AND merchant_id='merchant-bakaris-synthetic'
  ) THEN RETURN NULL; END IF;
  ctx:=public.taukei_auth_context(inst,hostname,who,ver,sess,at_time);
  IF coalesce(ctx->>'role','') NOT IN ('manager','owner')
    OR ctx->>'outletId' IS DISTINCT FROM 'outlet-bakaris-synthetic'
    OR ctx->>'merchantId' IS DISTINCT FROM 'merchant-bakaris-synthetic' THEN RETURN NULL; END IF;
  SELECT * INTO sh FROM public.shifts WHERE id=sid AND outlet_id=ctx->>'outletId'
    AND opened_at<=at_time AND staff_id<>who FOR UPDATE;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO old FROM public.synthetic_shift_counts WHERE event_id=eid;
  IF FOUND THEN
    IF (old.shift_id,old.actor,old.amount_sen) IS DISTINCT FROM (sid,who,amount) THEN RETURN NULL; END IF;
    RETURN old.receipt;
  END IF;
  IF sh.closed_at IS NOT NULL OR EXISTS (SELECT FROM public.cash_intents
    WHERE shift_id=sid AND (installation_id IS DISTINCT FROM inst OR outlet_id IS DISTINCT FROM ctx->>'outletId'))
    OR EXISTS (SELECT FROM public.cash_intents i WHERE i.shift_id=sid
      AND NOT EXISTS (SELECT FROM public.payments p WHERE p.checkout_id=i.checkout_id)
      AND NOT EXISTS (SELECT FROM public.no_cash_releases n WHERE n.checkout_id=i.checkout_id))
    OR EXISTS (SELECT FROM public.checkouts WHERE shift_id=sid AND status<>'paid') THEN RETURN NULL; END IF;
  SELECT coalesce(sum(p.total_sen),0) INTO sales FROM public.payments p
    JOIN public.orders o USING(sale_id) WHERE o.shift_id=sid AND p.status='settled' AND p.method='cash';
  expected:=sh.opening_float_sen+sales;
  result:=jsonb_build_object('shiftId',sid,'eventId',eid,'installationId',inst,'manager',who,
    'openingSen',sh.opening_float_sen,'cashSalesSen',sales,'expectedSen',expected,
    'countedSen',amount,'varianceSen',amount-expected,
    'state',CASE WHEN amount=expected THEN 'balanced' ELSE 'hold' END);
  BEGIN
    UPDATE public.shifts SET closed_at=greatest(clock_timestamp(),opened_at+interval '1 microsecond') WHERE id=sid;
    INSERT INTO public.synthetic_shift_counts(event_id,shift_id,actor,amount_sen,receipt)
      VALUES(eid,sid,who,amount,result);
  EXCEPTION WHEN unique_violation THEN RETURN NULL;
  END;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer) TO taukei_app;
COMMIT;
