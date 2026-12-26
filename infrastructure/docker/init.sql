\set ON_ERROR_STOP on
\getenv password APP_PASSWORD
\getenv site SITE
\getenv api_port API_PORT
BEGIN;
\i /fixtures/bootstrap/00-runtime-role.sql
ALTER ROLE taukei_app PASSWORD :'password';
REVOKE TEMP ON DATABASE taukei FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
\i /fixtures/migrations/0001_sales_authority.sql
\i /fixtures/migrations/0002_idempotency_retirement.sql
\i /fixtures/seeds/0001_synthetic.sql
\i /fixtures/migrations/0003_auth_boundaries.sql
SELECT admin_bind_installation(:'site', 'merchant-synthetic', 'outlet-synthetic', '127.0.0.1:' || :'api_port');
\i /fixtures/migrations/0004_kitchen.sql
\i /fixtures/seeds/0004_kitchen.sql
COMMIT;
\i /fixtures/migrations/0005_cash.sql
\i /fixtures/migrations/0006_intents.sql
\i /fixtures/migrations/0008_cash_review.sql
\i /fixtures/migrations/0009_readiness.sql
\i /fixtures/migrations/0011_membership.sql
\i /fixtures/migrations/0013_authority.sql
\i /fixtures/migrations/0014_lifecycle.sql
