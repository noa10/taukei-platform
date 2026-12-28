-- Isolated fixture only. Actor IDs stand in for authenticated guest identities.
CREATE TABLE slots (
  id text PRIMARY KEY,
  capacity integer NOT NULL CHECK (capacity > 0),
  published boolean NOT NULL,
  cutoff timestamptz NOT NULL
);
CREATE TABLE reservations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  guest text NOT NULL,
  request text NOT NULL,
  slot text NOT NULL REFERENCES slots,
  cancelled_by_request text,
  UNIQUE (guest, request)
);

CREATE FUNCTION reserve_place(actor text, token text, target text, bulk boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  prior reservations%ROWTYPE;
  chosen slots%ROWTYPE;
BEGIN
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'Pickup lab requires READ COMMITTED';
  END IF;
  IF nullif(actor,'') IS NULL OR nullif(token,'') IS NULL OR target IS NULL OR bulk IS NULL THEN
    RETURN 'invalid';
  END IF;
  -- Serialize retries even when two different slots are requested.
  PERFORM pg_advisory_xact_lock(hashtext(actor), hashtext(token));
  SELECT * INTO prior FROM reservations WHERE guest=actor AND request=token;
  IF FOUND THEN
    RETURN CASE WHEN prior.slot=target AND NOT bulk THEN prior.id::text ELSE 'conflict' END;
  END IF;
  IF bulk THEN RETURN 'manual'; END IF;
  SELECT * INTO chosen FROM slots WHERE id=target AND published FOR UPDATE;
  IF NOT FOUND THEN RETURN 'hidden'; END IF;
  IF chosen.cutoff <= clock_timestamp() THEN RETURN 'elapsed'; END IF;
  IF (SELECT count(*) FROM reservations WHERE slot=target AND cancelled_by_request IS NULL)
      >= chosen.capacity THEN RETURN 'full'; END IF;
  INSERT INTO reservations(guest,request,slot) VALUES(actor,token,target) RETURNING * INTO prior;
  RETURN prior.id::text;
END $$;

CREATE FUNCTION cancel_place(actor text, booking bigint, token text)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  prior reservations%ROWTYPE;
  deadline timestamptz;
BEGIN
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'Pickup lab requires READ COMMITTED';
  END IF;
  IF nullif(token,'') IS NULL THEN RETURN 'invalid'; END IF;
  SELECT * INTO prior FROM reservations WHERE id=booking AND guest=actor FOR UPDATE;
  IF NOT FOUND THEN RETURN 'denied'; END IF;
  IF prior.cancelled_by_request IS NOT NULL THEN
    RETURN CASE WHEN prior.cancelled_by_request=token THEN 'recovered' ELSE 'repeat' END;
  END IF;
  SELECT cutoff INTO deadline FROM slots WHERE id=prior.slot FOR UPDATE;
  IF deadline <= clock_timestamp() THEN RETURN 'late'; END IF;
  UPDATE reservations SET cancelled_by_request=token WHERE id=booking;
  RETURN 'released';
END $$;

INSERT INTO slots VALUES
 ('A',2,true,now()+interval '1 hour'), ('B',1,true,now()+interval '1 hour'),
 ('C',1,false,now()+interval '1 hour'), ('D',1,true,now());
