DO $$
DECLARE
  v integer;
  pin text:=(SELECT fingerprint FROM station_devices);
BEGIN
  UPDATE outlet_memberships SET active=true WHERE staff_id='owner-central';
  SELECT session_version INTO v FROM staff WHERE id='owner-central';
  BEGIN
    PERFORM owner_price('central','pos.example.org','clerk',1,pin,'rice',NULL,500,600);
    RAISE EXCEPTION 'cashier edited price';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'STAFF_FORBIDDEN' THEN RAISE; END IF; END;
  BEGIN
    INSERT INTO menu_items VALUES ('soup','Soup',700,true);
    INSERT INTO product_modifiers VALUES('soup','egg');
    PERFORM owner_price('central','pos.example.org','owner-central',v,pin,'rice','egg',150,200);
    RAISE EXCEPTION 'edited shared modifier';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'STAFF_FORBIDDEN' THEN RAISE; END IF; END;
  PERFORM owner_price('central','pos.example.org','owner-central',v,pin,'rice',NULL,500,600);
  BEGIN
    PERFORM owner_price('central','pos.example.org','owner-central',v,pin,'rice',NULL,500,800);
    RAISE EXCEPTION 'accepted stale edit';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM <> 'QUOTE_CHANGED' THEN RAISE; END IF; END;
  PERFORM owner_price('central','pos.example.org','owner-central',v,pin,'rice','egg',150,200);
  PERFORM owner_price('central','pos.example.org','owner-central',v,pin,'rice','egg',200,150);
  IF (SELECT count(*) FROM menu_price_history)<>3 THEN RAISE EXCEPTION 'price audit mismatch'; END IF;
  UPDATE outlet_memberships SET active=false WHERE staff_id='owner-central';
END $$;
