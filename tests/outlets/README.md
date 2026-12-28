# TK-036 and TK-037 · Outlet access and reporting

Run `bash tests/outlets.sh` from the repository root as a non-root user with PostgreSQL 18 utilities on PATH. Each run starts its own disposable Unix socket cluster. Failures retain diagnostics under /tmp. Only load fixture.sql through the script. It creates synthetic login roles and test data.

The fixture uses PostgreSQL session identities and row-level security. Operator A can record a sale in M/A. The regional manager can combine M/A and M/B. A reader of both outlets lacks permission for the consolidated report. X/A belongs to a different merchant. M/C is outside the manager's grant. All four reuse ticket 7.

For 8 March 2027, the Kuala Lumpur calendar day includes the opening midnight and excludes the following midnight. A contributes 8,500 sen and B contributes 1,500 sen. The test checks both CSV layouts and the sum of the two authorized reports against the combined report in one statement.

Under READ COMMITTED, revocation takes effect for subsequent statements in an open session. A write holding a grant lock finishes before a waiting revocation commits. A write queued behind a revocation must fail. Both orderings must show a blocked backend and consistent sales and event records.

This is a standalone model. Event checks cover database polling only. Production staff sessions, long-running exports, live streams, offline devices and authorization changes during existing snapshots require separate qualification. No production grants, schema or application routes change.
