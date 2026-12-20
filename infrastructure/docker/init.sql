\set ON_ERROR_STOP on
\getenv password APP_PASSWORD
BEGIN;
\i /fixtures/bootstrap/00-runtime-role.sql
ALTER ROLE taukei_app PASSWORD :'password';
REVOKE TEMP ON DATABASE taukei FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
\i /fixtures/migrations/0001_sales_authority.sql
\i /fixtures/migrations/0002_idempotency_retirement.sql
\i /fixtures/seeds/0001_synthetic.sql
COMMIT;
