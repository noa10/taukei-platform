-- Disposable cluster only. Each login stands in for one authenticated principal.
CREATE ROLE operator_a LOGIN;
CREATE ROLE regional LOGIN;
CREATE ROLE reader_ab LOGIN;
CREATE ROLE outsider LOGIN;
CREATE ROLE lab_staff;
GRANT lab_staff TO operator_a, regional, reader_ab, outsider;

CREATE TABLE access_map (
  principal name, merchant text, outlet text,
  can_write boolean NOT NULL, can_combine boolean NOT NULL,
  PRIMARY KEY(principal,merchant,outlet)
);
INSERT INTO access_map VALUES
 ('operator_a','M','A',true,false),
 ('regional','M','A',false,true), ('regional','M','B',false,true),
 ('reader_ab','M','A',false,false), ('reader_ab','M','B',false,false),
 ('outsider','X','A',true,true);

CREATE TABLE sales (
  merchant text, outlet text, ticket integer,
  recorded timestamptz NOT NULL, sen integer NOT NULL CHECK(sen>0),
  PRIMARY KEY(merchant,outlet,ticket)
);
INSERT INTO sales VALUES
 ('M','A',7,'2027-03-08 00:00:00+08',8500),
 ('M','B',7,'2027-03-08 23:59:59.999999+08',1500),
 ('X','A',7,'2027-03-08 12:00:00+08',9900),
 ('M','C',7,'2027-03-08 12:00:00+08',7000),
 ('M','A',8,'2027-03-09 00:00:00+08',100),
 ('M','B',8,'2027-03-07 23:59:59.999999+08',200);

CREATE TABLE events AS SELECT merchant,outlet,ticket FROM sales;
ALTER TABLE access_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE events ENABLE ROW LEVEL SECURITY;
CREATE POLICY own_grants ON access_map FOR SELECT TO lab_staff
  USING (principal=session_user);
CREATE POLICY visible_sales ON sales FOR SELECT TO lab_staff
  USING (EXISTS (SELECT FROM access_map a WHERE (a.merchant,a.outlet)=(sales.merchant,sales.outlet)));
CREATE POLICY visible_events ON events FOR SELECT TO lab_staff
  USING (EXISTS (SELECT FROM access_map a WHERE (a.merchant,a.outlet)=(events.merchant,events.outlet)));
GRANT SELECT ON access_map,sales,events TO lab_staff;

-- Lock the grant through commit. A concurrent deletion either waits or wins
-- before the insert, in which case the row is no longer eligible.
CREATE FUNCTION record_cash(m text,o text,t integer,amount integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
  PERFORM FROM access_map WHERE principal=session_user AND merchant=m AND outlet=o AND can_write FOR SHARE;
  IF NOT FOUND THEN RAISE insufficient_privilege; END IF;
  INSERT INTO sales VALUES(m,o,t,clock_timestamp(),amount);
  INSERT INTO events VALUES(m,o,t);
END $$;
REVOKE ALL ON FUNCTION record_cash FROM PUBLIC;
GRANT EXECUTE ON FUNCTION record_cash TO lab_staff;

CREATE FUNCTION daily(m text,d date,site text DEFAULT NULL)
RETURNS TABLE(outlet_id text,tickets bigint,total_sen bigint)
LANGUAGE plpgsql STABLE SECURITY INVOKER AS $$
BEGIN
  IF site IS NULL THEN
    IF (SELECT count(*) FROM public.access_map WHERE merchant=m AND can_combine)<2 THEN
      RAISE insufficient_privilege;
    END IF;
  ELSIF NOT EXISTS (SELECT FROM public.access_map WHERE merchant=m AND outlet=site) THEN
    RAISE insufficient_privilege;
  END IF;
  RETURN QUERY
    SELECT CASE WHEN site IS NULL THEN 'ALL' ELSE site END,count(*),coalesce(sum(s.sen),0)
    FROM public.sales s JOIN public.access_map a USING(merchant,outlet)
    WHERE s.merchant=m AND ((site IS NULL AND a.can_combine) OR s.outlet=site)
      AND s.recorded >= d::timestamp AT TIME ZONE 'Asia/Kuala_Lumpur'
      AND s.recorded < (d+1)::timestamp AT TIME ZONE 'Asia/Kuala_Lumpur';
END $$;
