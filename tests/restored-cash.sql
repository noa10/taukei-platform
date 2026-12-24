-- Rehearse an older writer on the isolated restore. Never retain probe writes.
BEGIN;
DO $$
DECLARE
  paid cash_intents%ROWTYPE;
  released cash_intents%ROWTYPE;
  items jsonb := '[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}]';
  reply jsonb;
BEGIN
  SELECT i.* INTO STRICT paid FROM cash_intents i
    JOIN checkout_requests c ON c.checkout_id=i.checkout_id LIMIT 1;
  SELECT i.* INTO STRICT released FROM cash_intents i
    JOIN no_cash_releases r ON r.checkout_id=i.checkout_id LIMIT 1;
  reply := api_create_sale(paid.checkout_id,paid.shift_id,paid.cashier,paid.request_key,
    paid.fingerprint,items,'cash',paid.tendered_sen,now());
  IF reply IS DISTINCT FROM (SELECT response FROM checkout_requests WHERE checkout_id=paid.checkout_id)
    OR reply->>'receiptId' IS NULL THEN
    RAISE EXCEPTION 'Restored payment did not replay its original receipt';
  END IF;
  BEGIN
    PERFORM api_create_sale(released.checkout_id,released.shift_id,released.cashier,released.request_key,
      released.fingerprint,items,'cash',released.tendered_sen,now());
    RAISE EXCEPTION 'Released checkout accepted';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'IDEMPOTENCY_CONFLICT' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM api_create_sale(gen_random_uuid()::text,paid.shift_id,paid.cashier,gen_random_uuid()::text,
      paid.fingerprint,items,'cash',paid.tendered_sen,now());
    RAISE EXCEPTION 'Unprepared checkout accepted';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    IF SQLERRM <> 'IDEMPOTENCY_CONFLICT' THEN RAISE; END IF;
  END;
END $$;
ROLLBACK;
