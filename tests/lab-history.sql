-- Disposable clone before installation of 0015.
DO $$
DECLARE i installations%ROWTYPE; cid text:=gen_random_uuid()::text;
  k text:=gen_random_uuid()::text; fp text:=repeat('a',64); pay uuid:=gen_random_uuid();
BEGIN
  SELECT * INTO STRICT i FROM installations WHERE active;
  PERFORM api_cash_intent(i.installation_id,i.allowed_host,'staff-cashier-a',
    (SELECT session_version FROM staff WHERE id='staff-cashier-a'),NULL,clock_timestamp(),
    'prepare',cid,'shift-synthetic-001',k,fp,2000,NULL,NULL);
  PERFORM api_create_sale(cid,'shift-synthetic-001','staff-cashier-a',k,fp,
    '[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}]','cash',2000,clock_timestamp());
  INSERT INTO table_lab.service VALUES(i.installation_id,'{}');
  INSERT INTO table_lab.payments VALUES(i.installation_id,pay,'staff-cashier-a',8500);
  INSERT INTO table_lab.allocations SELECT i.installation_id,n,pay,v,gen_random_uuid()
    FROM (VALUES(1,6000),(2,1500),(3,1000)) t(n,v);
END $$;
