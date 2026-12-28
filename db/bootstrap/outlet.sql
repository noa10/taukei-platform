-- Dedicated empty database, migration owner only. No runtime credentials here.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = pg_catalog, public;
-- Existing roles can inherit privileges or already have valid credentials.
DO $$ BEGIN
  IF EXISTS (SELECT FROM pg_roles WHERE rolname='taukei_app') THEN
    RAISE EXCEPTION 'Expected a new dedicated cluster without taukei_app';
  END IF;
END $$;
SET LOCAL search_path = public;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
SELECT format('REVOKE TEMP ON DATABASE %I FROM PUBLIC',current_database()) \gexec
CREATE TEMP TABLE enrollment (
  site text CHECK (site ~ '^[a-z][a-z0-9-]{2,31}$' AND site !~ 'synthetic'),
  host text CHECK (length(host)<=253 AND host !~ 'synthetic' AND host ~ '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'),
  merchant text CHECK (length(btrim(merchant)) BETWEEN 1 AND 100),
  outlet text CHECK (length(btrim(outlet)) BETWEEN 1 AND 100),
  operator_name text CHECK (length(btrim(operator_name)) BETWEEN 1 AND 100)
) ON COMMIT DROP;
INSERT INTO enrollment VALUES (:'site', :'host', :'merchant', :'outlet', :'operator_name');
\ir 00-runtime-role.sql
ALTER ROLE taukei_app NOLOGIN;
\ir ../migrations/0001_sales_authority.sql
\ir ../migrations/0002_idempotency_retirement.sql
\ir ../migrations/0003_auth_boundaries.sql
-- 0003 creates these two rows unconditionally, even without the demo seeds.
DELETE FROM outlets WHERE id='outlet-synthetic';
DELETE FROM merchants WHERE id='merchant-synthetic';
INSERT INTO merchants(id,name) SELECT 'merchant-'||site,merchant FROM enrollment;
INSERT INTO outlets(id,merchant_id,name) SELECT 'outlet-'||site,'merchant-'||site,outlet FROM enrollment;
INSERT INTO staff(id,display_name,role) SELECT 'owner-'||site,operator_name,'owner' FROM enrollment;
INSERT INTO outlet_memberships SELECT 'owner-'||site,'outlet-'||site,'owner',true FROM enrollment;
SELECT admin_bind_installation(site,'merchant-'||site,'outlet-'||site,host) FROM enrollment;
UPDATE installations SET active=false;
\ir ../migrations/0004_kitchen.sql
COMMIT;
\ir ../migrations/0005_cash.sql
\ir ../migrations/0006_intents.sql
\ir ../migrations/0008_cash_review.sql
\ir ../migrations/0009_readiness.sql
\ir ../migrations/0011_membership.sql
\ir ../migrations/0013_authority.sql
\ir ../migrations/0014_lifecycle.sql
\ir catalog.sql
\ir station.sql
\ir guest.sql
\ir menu-price.sql
\ir print-pairs.sql
