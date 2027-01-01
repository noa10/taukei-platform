-- Disposable Central fixture only. Supervisors are simulated staff identities.
BEGIN;
\ir practice-ledger.sql
CREATE FUNCTION pg_temp.close_practice(supervisor text,counted bigint) RETURNS text LANGUAGE plpgsql AS $$
DECLARE decision text;
BEGIN
  PERFORM FROM shifts WHERE id='morning' AND staff_id='clerk' AND outlet_id='outlet-central'
    AND closed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RETURN 'CLOSED'; END IF;
  PERFORM FROM outlet_memberships m JOIN staff s ON s.id=m.staff_id
    WHERE m.staff_id=supervisor AND m.staff_id<>'clerk' AND m.outlet_id='outlet-central'
      AND m.role='owner' AND m.active AND s.active FOR SHARE;
  IF NOT FOUND THEN RETURN 'DENIED'; END IF;
  decision:=pg_temp.reconcile(counted);
  IF decision IS DISTINCT FROM 'MATCH' OR EXISTS(
    SELECT FROM checkouts WHERE shift_id='morning' AND status<>'paid'
  ) THEN RETURN 'HOLD'; END IF;
  UPDATE shifts SET closed_at=clock_timestamp() WHERE id='morning';
  RETURN 'MATCH';
END $$;
DO $$
BEGIN
  IF pg_temp.close_practice('clerk',23750)<>'DENIED' THEN RAISE EXCEPTION 'self approval'; END IF;
  UPDATE outlet_memberships SET active=false WHERE staff_id='owner-central';
  IF pg_temp.close_practice('owner-central',23750)<>'DENIED' THEN RAISE EXCEPTION 'inactive owner'; END IF;
  UPDATE outlet_memberships SET active=true WHERE staff_id='owner-central';
  IF pg_temp.close_practice('owner-central',23749)<>'HOLD' THEN RAISE EXCEPTION 'short'; END IF;
  IF pg_temp.close_practice('owner-central',23751)<>'HOLD' THEN RAISE EXCEPTION 'over'; END IF;
  IF pg_temp.close_practice('owner-central',23750)<>'MATCH' THEN RAISE EXCEPTION 'exact'; END IF;
  IF pg_temp.close_practice('owner-central',23750)<>'CLOSED' THEN RAISE EXCEPTION 'double close'; END IF;
END $$;
COMMIT;
