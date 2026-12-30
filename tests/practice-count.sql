-- Independent count for the disposable three-sale Central fixture.
\ir practice-ledger.sql
BEGIN TRANSACTION READ ONLY;
SELECT pg_temp.reconcile(:'counted'::bigint);
COMMIT;
