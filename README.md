# Taukei synthetic local stack

Use Node 24+ and pnpm 10.33.2. Use only disposable synthetic data. Never paste tokens or environment files into evidence.

The browser till uses the same Tauke POS design language as the Tauke website: the shared `tauke-pos.css` components, bundled DM Sans and Fraunces fonts, and the approved receipt wordmark and icon. See `apps/web/README.md` for the pinned design assets and checks.

## Run

### Docker Desktop (Linux containers, Compose v2)

```powershell
git rev-parse HEAD
node scripts/site.mjs a up --build --wait
node scripts/site.mjs b up --build --wait
node scripts/site.mjs a ps
node scripts/site.mjs b ps
node scripts/smoke.mjs
```

`site.mjs` creates `.runtime/a.env` and `.runtime/b.env` with per-site owner/app passwords and JWT keys. The Docker Compose path has not been run in this environment; the native path below is the verified one.

Expect three healthy services per site and two pass lines. Each fresh database starts at order 1. The test uses one checkout ID and key across both sites, checks distinct order IDs, rejects cross-site tokens, races duplicate POSTs, reads back the receipt, checks two conflicts, retires settled and unused keys to verify durable 409 IDEMPOTENCY_KEY_RETIRED behavior and runtime-role denial, waits for worker publication and checks payment grants and rollback across eight tables. Rollbacks consume sequence values. Run on paired fresh volumes before manual sales.

### Native (PostgreSQL 19)

Set `TAUKEI_PG_BIN` to a PostgreSQL 19 `bin` directory containing `initdb`, `pg_ctl`, `postgres`, `psql` and `pg_isready`:

```powershell
$env:TAUKEI_PG_BIN = 'C:\Users\i772\AppData\Local\envkit\services\postgres\19.0\bin'
node scripts/native.mjs doctor
node scripts/native.mjs smoke
```

The smoke command creates disposable A/B clusters (ports 55431/55432), binds API A/B to 3101/3102, starts API and worker, runs the baseline sale checks and the auth/role boundary checks, then stops PostgreSQL and removes the temporary directories. `node scripts/native.mjs up` keeps both stacks running until Ctrl+C.

### Synthetic Bakaris qualification suites

These suites never use a configured database. The PostgreSQL/HTTPS scripts start a private disposable cluster under `/tmp`, scrub inherited environment variables, and clean up on exit. They require PostgreSQL 18+ binaries (`initdb`, `pg_ctl`, `postgres`, `psql`, `pg_isready`), `rg`, `perl`, `openssl` and Node 24+. If `TAUKEI_PG_BIN` is set it must contain all five PostgreSQL binaries and is prepended to `PATH` after validation; the scripts preserve that validated `PATH` across their `env -i` re-exec. Missing or old dependencies fail in preflight before any scratch cluster, container or child process is created. The manager browser suite additionally requires Google Chrome stable at Playwright channel `chrome`'s installed path (`/Applications/Google Chrome.app/Contents/MacOS/Google Chrome` on macOS or `/opt/google/chrome/chrome` on Linux) and the installed workspace dependencies `playwright-core` and `vite` under `apps/web`; preflight verifies Chrome and those modules before starting a scratch cluster. Its browser automation phase receives only its build variables, never synthetic API secrets, database URL or mTLS keys. The Docker SQL suites require Docker with the `postgres:18` image already present locally; they run with `--pull=never --network none`.

`scripts/check-candidate.sh` keeps the standard baseline free of the synthetic PostgreSQL/rg/Perl/Docker dependencies; the existing `web-browser` baseline suites still require Chrome stable. Opt-in synthetic coverage:

| Suite | How it runs | Covers |
|---|---|---|
| `tests/bakaris-synthetic-http.sh`, `tests/bakaris-synthetic-sales.sh` | `TAUKEI_CANDIDATE_SYNTHETIC=1 bash scripts/check-candidate.sh "$EXPECTED_SHA"` (concurrent) | identity/mTLS/host/kitchen/session HTTP boundaries; enrollment/catalog/quote/practice/receipt/reports/worker flow |
| `tests/bakaris-synthetic-manager-browser.sh` | `TAUKEI_CANDIDATE_SYNTHETIC_BROWSER=1 bash scripts/check-candidate.sh "$EXPECTED_SHA"` (concurrent) | live HTTPS manager report/receipt/CSV permissions and cashier scoping plus read-only manager browser journey |
| `tests/bakaris-synthetic-binding.sh`, `tests/bakaris-synthetic-mixed-close.sh`, `tests/bakaris-shift-close-http.sh`, `tests/bakaris-shift-close-journey.sh` | `TAUKEI_CANDIDATE_SYNTHETIC_JOURNEYS=1 bash scripts/check-candidate.sh "$EXPECTED_SHA"` (sequential) | binding drift; mixed sale/report/worker/shift close; close endpoint and readiness triggers; full journey with immutable counts |
| `tests/bakaris-synthetic-db.sh` | manual Docker command | fixture provisioning and foreign identity rejection |
| `tests/bakaris-synthetic-worker.sh` | manual Docker command | worker SQL (`tests/bakaris-synthetic-worker.sql`) |
| `tests/bakaris-shift-close.sh` | manual Docker command | shift-close SQL authority and race checks (`tests/bakaris-shift-close.sql`) |

All three opt-in flags share the PostgreSQL 18+ and Node 24+ preflight; `TAUKEI_CANDIDATE_SYNTHETIC=1` runs only the PostgreSQL/HTTPS HTTP and sales suites without Chrome or browser workspace modules, while `TAUKEI_CANDIDATE_SYNTHETIC_BROWSER=1` also runs the browser preflight for `tests/bakaris-synthetic-manager-browser.sh`. The hermetic tests `tests/synthetic-integrated.test.mjs` and `tests/bakaris-synthetic-fixture.test.mjs` run in the default Node suite without PostgreSQL, Chrome or Docker. Manual suites are not invoked by `check-candidate.sh`; run them from the candidate root with `bash tests/<name>.sh`. The synthetic shift-close route is registered only when the complete isolated test profile (`NODE_ENV=test`, `TAUKEI_SYNTHETIC_INTEGRATED=enabled`, `TAUKEI_STAFF_CATALOG=enabled`, `TAUKEI_SYNTHETIC_SHIFT_CLOSE=enabled`, and the `bakaris-synthetic` site/host/loopback settings) is valid; the controller also rechecks that profile on every request and returns `404 DISABLED` if it is ever invoked outside it.

## API and auth boundaries

The API listens under `http://127.0.0.1:3101/api/v1` (A) and `http://127.0.0.1:3102/api/v1` (B). `node scripts/site.mjs a token` prints a one-hour synthetic bearer token for A; substitute `b` for B. The JWT is HS256 `typ=JWT` and requires `sub`, `iss` (`taukei-local-auth`), `aud` (`taukei-api`), `exp`, `iat`, `sv` and `inst` (the installation ID). The JWT lifetime from issuance (`exp - iat`) must not exceed 30 days, regardless of how much time remains at verification. A token issued for A is rejected by B.

The API requires `API_ALLOWED_HOSTS` (comma-separated exact `host[:port]` values). Requests with a missing or unlisted `Host` return `421 HOST_NOT_ALLOWED`. `X-Merchant-Id`, `X-Outlet-Id`, `X-Role`, `X-Staff-Role`, `X-Staff-Id`, `X-Installation-Id`, `X-Forwarded-Host`, `Forwarded` and merchant/outlet/role/staff/installation query overrides return `400 BOUNDARY_OVERRIDE_REJECTED`; extra body fields fail validation with `400 VALIDATION_ERROR`.

The synthetic binding in `db/migrations/0003_auth_boundaries.sql` defines a merchant, outlet, installation host binding and `outlet_memberships`. It is numbered `0003` so TK-005's pending `0002_idempotency_retirement.sql` can merge first; when both branches are combined apply `0001`, seed, `0002` then `0003`. Native setup applies `0002` automatically when that file is present, then `0003`; combined Docker `init.sql` must list both migrations in that order. The owner-only `admin_bind_installation(installation_id, merchant_id, outlet_id, host)` function is used by init/native setup; `taukei_app` has no direct SELECT or DML on `staff`, `shifts`, `web_sessions`, `installations`, `outlet_memberships`, `merchants` or `outlets`, and no EXECUTE on the old `api_create_sale`/`api_get_checkout` functions. Runtime calls are scoped through the new definer functions (`api_authorize_bearer`, `api_create_web_session`, `api_resolve_web_session`, `api_revoke_web_session`, `api_create_sale_scoped`, `api_get_checkout_scoped`, `api_export_sales`).

Every protected call rechecks host, installation, active staff and `session_version`, active membership whose role matches the staff role, and outlet/merchant active state. New sale writes also require an open shift owned by the caller at the outlet. A cashier can read only their own checkout; managers and owners can read same-outlet checkouts. Other outlets, merchants and cashiers get `403 STAFF_FORBIDDEN`/`403 ROLE_FORBIDDEN` where the role boundary rejects the call, or `404 CHECKOUT_NOT_FOUND` for scoped checkout lookups and writes. Inactive staff or stale `sv` returns `401 SESSION_REVOKED`. Sale idempotency requests are bound to the authenticated staff, checkout, merchant and outlet, and the sale-time merchant/outlet scope is snapshotted on the checkout, order and idempotency request by triggers. Shift staff/outlet are frozen, and scope columns are immutable; a replay with a different binding is `409 IDEMPOTENCY_CONFLICT`. Historical checkout lookup, CSV export and exact key replay use the stored sale-time scope and do not join mutable shift scope. A new key targeting a stored checkout that is not authorized for that staff member, shift and scope returns `404 CHECKOUT_NOT_FOUND` before any paid status can be revealed; the owner's own different key on a paid checkout still returns `409 CHECKOUT_ALREADY_PAID`, and an authorized exact replay returns the original receipt without writes.

### Web sessions and CSRF

Bearer JWTs are for mobile/service clients. Browser sessions use an opaque cookie and CSRF protection:

- `POST /api/v1/auth/session` requires a bearer JWT and returns `201` with `{staffId, role, merchantId, outletId, installationId, expiresAt, csrfToken}` plus `Set-Cookie: taukei_session_<installationId>=<token>; HttpOnly; SameSite=Strict; Path=/api/v1; Max-Age=<ttl>`. `Secure` is added when `AUTH_COOKIE_SECURE=true` (the default in production). The raw token is never stored in the database; `web_sessions` stores its SHA-256 hash. Session creation ignores any existing cookie so a valid bearer can reauthenticate past an expired, forged, duplicate or foreign cookie and receive a replacement; it accepts no request body other than an empty JSON object `{}` and rejects other JSON or text bodies with `400 INVALID_SESSION_REQUEST`.
- `GET /api/v1/auth/session` requires the cookie and returns the identity and CSRF token with `Cache-Control: no-store`.
- `DELETE /api/v1/auth/session` requires the cookie and `X-CSRF-Token`; it accepts only an absent or empty JSON-object body, rejects other JSON/text bodies with `400 INVALID_SESSION_REQUEST` before revoking, then revokes the session and clears the cookie.
- Cookie-authenticated unsafe requests (`POST`, `PUT`, `PATCH`, `DELETE`) must send `X-CSRF-Token`. Missing returns `403 CSRF_REQUIRED`; wrong returns `403 CSRF_INVALID`.
- On protected data routes and `GET`/`DELETE /api/v1/auth/session`, sending both a bearer token and the session cookie returns `400 AMBIGUOUS_AUTHENTICATION`. `POST /api/v1/auth/session` is the safe-reauthentication exception described above. A cookie token is not accepted as a bearer JWT, and a JWT is not accepted as a session cookie.

`AUTH_SESSION_TTL_SECONDS` defaults to `28800` (8 hours; range `60..86400`). Expired, revoked, staff-version-stale, role-drifted, inactive-membership or inactive-staff sessions are rejected on every request. `AUTH_COOKIE_SECURE` defaults to `true` when `NODE_ENV=production`, otherwise `false`. The bearer issuer/audience can be overridden with `AUTH_ISSUER`/`AUTH_AUDIENCE`.

After `corepack pnpm build`, `node --test tests/auth/session-cookie.test.mjs` checks the Secure/HttpOnly cookie attributes and the `AUTH_COOKIE_SECURE` defaults without a live stack. `scripts/auth-checks.mjs` exercises live native HTTP/API and direct SQL boundary checks, including safe bearer reauthentication past invalid cookies, strict session-create and session-delete body rejection, canonical foreign checkout GET in both directions with both stores snapshotted, per-row snapshots around rejected reads/writes, request-binding replay denials, immutable sale-time scope triggers and historical lookup/CSV/replay after a deliberately drifted shift scope.

### Sales, checkout recovery and role-scoped export

POST `/api/v1/sales` with a valid bearer token or web session cookie, `Idempotency-Key` (16-200 characters), and this body:

```json
{"checkoutId":"replace-me","shiftId":"shift-synthetic-001","items":[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}],"payment":{"method":"cash","tenderedSen":2000}}
```

Expect `201`, total 1500 sen and change 500. Persist the checkout ID, body and key before sending. After a lost response GET `/api/v1/checkouts/{checkoutId}` with the same identity. If unresolved, retry the identical request with the original key; stop on `409` and reconcile. For a retired key, a valid POST returns `409 IDEMPOTENCY_KEY_RETIRED` even when GET still recovers the original receipt. For active keys, a changed payload or replay under a different staff, checkout or outlet binding returns `409 IDEMPOTENCY_CONFLICT`; a different key against the same staff member's paid checkout returns `409 CHECKOUT_ALREADY_PAID`. Unauthorized reads or writes of another outlet's, merchant's or cashier's stored checkout are hidden as `404 CHECKOUT_NOT_FOUND` or `403 STAFF_FORBIDDEN` as appropriate.

`GET /api/v1/reports/sales.csv` is manager/owner only; a cashier gets `403 ROLE_FORBIDDEN` and a guest or other-outlet/merchant caller is rejected. Rows are limited to the authenticated installation's merchant/outlet sale-time scope and returned as `text/csv; charset=utf-8` with `Content-Disposition: attachment`, `Cache-Control: no-store` and formula-neutralized cells. The auth/session and reports routes are internal implementation routes, not part of the frozen outside contract.

### Reconcile a Kuala Lumpur business day

Managers and owners can request `GET /api/v1/reports/sales?businessDate=2026-12-31` for the settled sale count and totals in sen (`totalSen`, `tenderedSen`, `changeSen`). Use the same date on `GET /api/v1/reports/sales.csv?businessDate=2026-12-31` to inspect the matching orders and receipts. Omitting the date exports all visible sales on the CSV route. The summary requires a date. Invalid dates return HTTP 400.

Both routes use the business date stored at sale time. A day starts at midnight in Asia/Kuala_Lumpur and ends just before the next midnight. Retrying a committed sale keeps its original business date.

Run `node scripts/native.mjs smoke` after the build on fresh disposable installations. The TK-007 checks set the SQL sale clock to one millisecond before local midnight, exactly midnight and one second later for the retry. They compare the original receipt, settled ledger, daily summary and CSV on both sites.

### Mobile resumable checkout (TK-004)

The synthetic Flutter debug client lives under `apps/mobile`. It saves the immutable checkout attempt and original idempotency key in SQLite before POST, restores the same staff scope and looks up the original checkout after restart, and requires explicit confirmation before resending only after a typed `CHECKOUT_NOT_FOUND`. See `apps/mobile/README.md` for the offline analyzer and fake-transport tests and for the virtual-device restart procedure.

For a live synthetic response-loss check, `node scripts/native.mjs up --mobile-proof` adds loopback-only proxies at `127.0.0.1:3181` and `127.0.0.1:3182`. They forward to the real disposable APIs, let the sale commit, verify one order, payment, allocation, receipt, outbox event and checkout request, then drop only the successful response. The fixture is test-only and is not enabled by plain `up` or `smoke`. Signed physical-device testing and production auth storage remain separate.

## Frozen contract and scope

`openapi/taukei-v1.json` and the generated TypeScript/Dart clients remain the frozen PR #1 snapshot (canonical LF SHA-256 `b60b7995871bc5b77ca58d0da1854155075debbec795c79b9ff8e89b64bd9cb6`). The new `/auth/session` and `/reports/*` routes are internal and excluded from that frozen spec and client snapshot; contract regeneration is a separate step. `/docs` continues to expose only the frozen health/sales/checkout contract. Existing generated sales/checkout callers must use a token carrying the required `inst` claim (the token printed by `site.mjs` now does); reissue existing synthetic tokens after deployment.

The slice uses a synthetic pre-opened shift, fixed RM15 menu fixture and local counter. Physical devices, Supabase Auth/Storage, WebSocket delivery, manager reconciliation UI, shift opening, menu management, production reporting/printing, backups and Docker Compose verification remain outside this slice. The existing web till in `apps/web/src/controller.ts` still stores its bearer token via the `localStorage` adapter in `apps/web/src/main.ts`; the HTTP-only session-cookie/CSRF boundary is implemented and API-verified, but the browser till has not been migrated to cookies. Cookie transport checks here run over local HTTP; real HTTPS transport and physical-device mobile secure storage have not been run. `scripts/auth-checks.mjs` covers host, installation, membership, role, outlet, shift, bearer/cookie, CSRF, safe reauthentication, expiry/revocation, replay binding, sale-time scope history, row-value snapshots and scoped CSV checks; it runs from `smoke.mjs` and `native.mjs`.

## Cleanup

For Docker: `node scripts/site.mjs a down` and `node scripts/site.mjs b down`; add `-v` only to erase disposable site data. Keep `.runtime` while reusing volumes. For failures inspect `node scripts/site.mjs a logs --tail 50 api worker db` locally. Do not deploy this fixture.

## TK-008 isolated restore drill

After the native prerequisites and build, run `node scripts/native.mjs restore` with matching PostgreSQL tools including pg_dump. Use synthetic data only. The command creates disposable A/B clusters, runs baseline sales, then runs the restore drill instead of the longer auth suite.

The drill checks installation, host, port, database and data directory, exercises swapped-target rejection, and dumps A to memory (16 MiB fixture limit). It creates a new database named restore_a on A's cluster. It never replaces either live database. While the restore transaction is open, B must acknowledge a new RM15 sale before A commits. The drill compares restored counts, payment digest, manager export and B's previous payments. An additional A receipt committed after backup must remain visible only on the original A.

The TK-008 JSON line reports milliseconds. The loss window is bounded from dump start to simulated incident just after the extra sale. Recovery runs from that incident through target verification, restore, concurrent B sale and reconciliation. This measures database recovery on an intact cluster with existing roles. It excludes host replacement, traffic cutover and production-scale backup storage. Normal native cleanup removes both disposable clusters.

### Strict synthetic checkout rehearsal

Use `node scripts/native.mjs smoke --kitchen --intents --strict-cash` on disposable databases.
The legacy compatibility and kitchen probes run before cutover. The test populates both sites with
a legacy receipt, a released intent and a pending intent, rolls back the migration transaction,
checks the existing release, then commits migration 0007 and tests replay and rejection.
Use `node scripts/native.mjs up --strict-cash --mobile-proof` for interactive tests.
Native and Docker defaults apply 0006, 0008 and 0009 in compatibility mode. The optional native
`--strict-cash` flag adds 0007. Apply 0008 before updating clients, including installations that
already applied 0007. Do not remove the strict guards from an upgraded database.

Strict mode supports only the synthetic register basket (one RM12 Nasi Lemak Ayam with RM3 Extra Ayam).
Prepare the exact sale with POST /api/v1/cash/intents and the same token, key and body before tender.
Stop on any error. A manager must stop all tills and independently verify no cash changed hands before
release. A prompt can become stale while open. After accepting cash, a failed recheck means keep cash
separate, stop the till and reconcile. Never take payment again to clear the screen.

Keep the upgraded database and local journals together. Stop writes before recovery. Preserve holds,
releases and receipts, reconcile devices and verify replay and rejection on a restored copy before
resuming. An application downgrade can ignore local evidence. Do not remove the guards, reset local
storage or restore a stale snapshot over later payments. The transaction rehearsal does not qualify
production rollback or independent cluster recovery.

### Recovery checks for the fixed register

Run `node scripts/native.mjs smoke --kitchen --intents --strict-cash --restore-strict`
with matching PostgreSQL tools including pg_dump and free loopback port 55433.
For a second run, build the trusted prior revision (1bd4b7f) in a separate
checkout with dependencies installed. Set TAUKEI_PREVIOUS_DIST to its absolute
apps/api/dist path. The harness executes both old entrypoints from this directory.
It stops them per site after the abort check, commits 0008, installs 0009 and
starts the current processes before replay. Run the normal smoke separately for
readiness fault injection. With the previous build configured, append `--installed-strict` to the smoke command above.
This starts with populated 0006, commits 0007, settles a prepared sale under
strict rules, then aborts and reapplies 0008. The API restarts at cutover. The test
checks receipt replay, denial of unprepared sales, audit records, both sequences
and runtime privileges. This rehearses transaction rollback on disposable
databases. It does not downgrade a committed schema or a mobile app.

Both installations reuse the same checkout IDs and keys to test isolation. Each
runs both forced orderings and ten concurrent settlement/release attempts.
The additional restore step deliberately disables the disposable A application login
and disconnects its sessions. Worker login failures are expected during this interval.
It restores into a separate local cluster without application traffic, checks receipt
replay, rejects released and unprepared sales, and compares selected table snapshots
and both allocation sequences. Record exactly which tables and checks passed, including
paid-confirmation audits and retired-key fences when verified. This does not exercise
live failover, independent hardware or a return to the original site.

Cash preparation accepts only the fixed RM15 basket, even in compatibility mode.
Unsupported legacy pending intents require manual reconciliation; their stored fingerprint
alone does not establish the basket shape or settlement authority. A scoped intent GET
is a reconciliation read, not approval to take cash or settle a legacy attempt.
Before showing a cash prompt, persist the original checkout, key, body and verified
preparation revision. Recheck that revision and record cash custody before settlement.
A release can still happen while a prompt is visible. Stop all tills before release.
A dismissed or interrupted handover stays held even after release; retain the journal
and quarantine uncertain cash for manager review. Keep a durable protective hold
through receipt inspections and contradictory evidence. A failed write, interrupted
inspection or uncertain custody cannot authorize Paid, change or another collection.
An uninterrupted verified comparison can discharge a temporary inspection hold; a
later matching receipt cannot erase contradictory evidence.
Older clients cannot interpret the new markers. Do not downgrade or erase journals.
A live session may offer one explicit same-key retry only after a verified typed miss
and matching prepared revision; a restarted till is lookup-only.

These are synthetic acceptance rules, not a real-cash qualification. Require populated
0008 upgrade and rollback checks in compatibility and strict modes, actual persistence
fault and restart coverage for malformed or conflicting responses, and observed
physical-device handover and signed-device acceptance. A host SQLite experiment does
not establish mobile filesystem durability. Real TLS, deployment and production
rollback remain separate gates.

### Existing synthetic volumes and readiness

Kitchen readiness checks the canonical PostgreSQL trigger definition for
`publish_ticket` and the installed routing, destination, publication and
projection functions. Each must have the outbox table owner, the expected
execution mode and search path, and no direct execute grant to the app.
The API compares SHA-256 of the UTF-8 function body (between the dollar
quotes, retaining leading and trailing newlines, CRLF converted to LF)
against migration 0004 for publication and projection and 0014 for routing
and destination. Update these constants with any intentional function change.
Even equivalent formatting changes or PostgreSQL deparser changes can cause
503. Verify a clean installation and a restore before upgrading PostgreSQL.
Use the disposable native smoke test to check readiness and worker recovery.


Docker initialization runs once. Keep the same project name, volume and credentials.
Stop traffic, drain the outbox, stop API and worker, and take an owner backup.
Verify restoration in isolation before proceeding. Check the installation, bound
host, migration history and strict policy against independent records. If unknown
or partially applied, keep writers fenced. Never reinitialize a populated volume.

For a verified 0008 volume missing 0009, from the project root with the original
site environment and Compose project selected, run once as the migration owner.

```sh
docker compose -f infrastructure/docker/compose.yaml exec -T db \
  psql -X -v ON_ERROR_STOP=1 -U postgres -d taukei -f /fixtures/migrations/0009_readiness.sql
```

For a populated 0009 installation, keep traffic fenced and API and workers stopped. Back up and verify the restore first. Check the migration record and inspect `SELECT tgname FROM pg_trigger WHERE tgrelid='public.outlet_memberships'::regclass AND tgname='membership_rotation';`. Only for a confirmed pre-0011 schema, run once as owner from the matching checkout with the original project and environment selected.

```sh
docker compose -f infrastructure/docker/compose.yaml exec -T db \
  psql -X -v ON_ERROR_STOP=1 -U postgres -d taukei -f /fixtures/migrations/0011_membership.sql
docker compose -f infrastructure/docker/compose.yaml exec -T db \
  psql -X -v ON_ERROR_STOP=1 -U postgres -d taukei -f /fixtures/migrations/0013_authority.sql
docker compose -f infrastructure/docker/compose.yaml exec -T db \
  psql -X -v ON_ERROR_STOP=1 -U postgres -d taukei -f /fixtures/migrations/0014_lifecycle.sql
```

Confirm the membership_rotation and staff_rotation triggers are enabled and each staff session version advanced once. Reissue credentials for the resulting versions and confirm previous credentials fail. The CLI examples assume version 2 on fresh fixtures. Never replay 0011 on an initialized site. For conflicting migration history or earlier draft versions, keep the site fenced pending a reviewed forward migration.

Older installations need the reviewed 0008 upgrade first. Preserve 0007 where
installed. Do not run competing migrations. On failure leave services stopped,
inspect the transaction and verify the schema before retry. Rebuild both services.
Workers now require API_ALLOWED_HOSTS including the canonical bound host.
Check readiness, fresh worker heartbeat, original receipt replay and unchanged
payment counts before allowing more synthetic writes. Readiness does not prevent
direct API calls. Keep traffic fenced separately. Loss of the entire optional
strict policy cannot be distinguished from compatibility mode by this probe.

For recovery, stop both processes, disable the source runtime login, verify zero
sessions, dump, and fence source connections from a maintenance database. Restore
into a fresh cluster with restricted roles. Compare ledger, outbox and sequences
before starting replacement processes. Return by repeating the procedure with
the latest writer into another fresh cluster. Never reopen a stale writer.

Android remains a loopback debug fixture. A missing remote checkout after a stored
receipt requires manager reconciliation even after a subsequent match. Preserve
the journal and change evidence. Never clear app data to release a hold. External
TLS, trusted device enrollment, secure session custody and witnessed cash/change
reconciliation remain prerequisites for any live pilot.

### Synthetic device and cash checks

For a standalone API rehearsal, supply all four environment variables together.

- TAUKEI_MTLS_KEY and TAUKEI_MTLS_CERT point to the PEM server key and certificate chain.
- TAUKEI_MTLS_CA points to a dedicated client CA PEM.
- TAUKEI_MTLS_PINS contains comma-separated colon-delimited SHA256 leaf fingerprints for this installation. Obtain each from a separately verified client certificate with `openssl x509 -in device.crt -noout -fingerprint -sha256`, taking only the value after the equals sign.

Keep keys out of source control. With any of these variables present incomplete configuration stops startup. With none present the existing HTTP mode remains. Bind API_HOST to 127.0.0.1 for testing. TLS 1.3 requires a trusted client certificate, and each request requires an enrolled fingerprint including health and docs. Staff access still requires normal credentials. To remove a device remove its pin and restart all listeners, terminating old sessions. Stop the service if no enrolled devices remain. Never clear all variables to revoke access.

Run `bash tests/device.sh` after `pnpm build` with OpenSSL 3. This standalone test exercises the device gate. See T43 below for Compose and Android fixtures.

The manager daily cash check compares counted net sales cash with the selected outlet day's recorded cash sales. Refresh after stopping sales and exclude float and other movements. The count clears on report reload or lock. There is no persisted count, drawer close, custody transfer or payment adjustment.

### T43 synthetic acceptance

The API defaults to loopback. The Compose network uses an explicit container bind with a loopback-only published port. For Linux use a non-root Docker user with Compose v2, OpenSSL 3, Node 24+ and free port 13491. From the repository root run `bash tests/rotate.sh`. This builds one image, uses disposable projects sequentially and removes their volumes. It requires registry access and generates temporary certificates outside the build context. Never use existing store data or credentials.

The protected overlay requires TLS, a separate probe certificate, strict quote guards and migration 0010. The drill initializes 0008 and 0009, then applies 0007 and 0010 before starting the API and worker. Use the base Compose file alone for compatibility testing. The protected mode checks schema and permissions before authenticated requests and worker mutations. Health checks do not guarantee continuous availability or exactly-once delivery.

Fresh Compose and native installations include `0011_membership.sql` and `0013_authority.sql`. Stop writers and workers during upgrade. Existing unpaid attempts without a recorded staff generation stay on hold for manager review. Never retry them as new sales. Back up and restore `intent_authority` alongside `cash_intents`. The table lab migration (0012) is optional. Migration 0010 is optional for drawer rehearsals. Role and activation changes advance the staff session version. Reissue credentials after revocation. Use fresh disposable databases for these revised draft migrations.

With `TAUKEI_DRAWER=synthetic`, managers can GET a shift snapshot or POST an event at `/api/v1/cash/drawer/{shiftId}` over enrolled TLS with a bearer token. Use a unique UUID eventId, installationId, kind, integer amountSen and a reason of 8–240 characters. Include the opaque `observed` value from the latest GET in every new event. After a stale snapshot conflict, refresh and verify the drawer before creating another event. A movement uses a signed amount. A count uses a nonnegative amount and closes the shift, including when a discrepancy places it on hold. Retry only the identical event. The expected total includes opening float, settled cash net of change and movements. The browser's daily sales comparison remains separate. The optional table lab requires a manager proposal and a separate owner witness to resolve a discrepancy without reopening the counted shift. New-shift workflow and witnessed physical custody remain outstanding.

For the Flutter loopback test run `bash tests/mobile-tls.sh` after Flutter dependencies are installed and port 3101 is free. Build from apps/mobile with `flutter build apk --debug --dart-define=TAUKEI_TRANSPORT=mtls`. This debug client loads ca.crt, till.crt and till.key from device-a or device-b under its private database directory according to TAUKEI_INSTALLATION. It locks on missing enrollment. Use only disposable test keys. This file-based fixture does not provide hardware-backed enrollment. No keys are bundled. Release builds remain disabled.

The restore check stops both writers, fences the runtime login and compares a second database on the same PostgreSQL cluster. It also exercises `scripts/menu-preview.sql` against changed catalog data and checks historical lines. The preview runs in a read-only transaction and cannot enable ordering. Cross-host recovery with independent custody of current revocations and menu publication are separate work.

### Printer recovery rehearsal (TK-019)

Run `pnpm --filter @taukei/web test:rehearsal` with Node 22.22 or newer and Chrome.
The isolated SQLite spool in `apps/web/rehearsal/printer.mjs` accepts synthetic
order.updated identifiers for one outlet. Use a separate local file per outlet.
No live worker subscription, staff authentication or printer configuration is enabled.

A connection failure before sending leaves a job queued. Before writing any bytes
the connector durably switches it to review. An interrupted send stays there across
restart. Check the paper before requesting a copy. A successful write records sent,
which only confirms transport. Each manual copy requires a fresh request UUID,
operator and reason. Retry that same request ID if its result is unknown.
The loopback test prints identifiers only. Physical ESC/POS behavior, real outlet
routing, operator authorization and witnessed reconciliation remain outstanding.

### Offline worker rollback and return rehearsal

Use a disposable development host with PostgreSQL 18 tools on PATH, OpenSSL, Bash, Node 24 and a built API. Build the previous worker in a separate checkout of dc41c24 with its own frozen dependencies. Run from this checkout's root with port 13757 free.

```sh
export PRIOR_WORKER=/absolute/path/to/previous/apps/api/dist/worker.js
SITE=a bash tests/offline-return.sh
SITE=b bash tests/offline-return.sh
```

Each run creates three temporary clusters on private Unix sockets. It stops the synthetic API, disables database login and checks for remaining app sessions before each dump. It restores into a new cluster, compares 27 tables and two sequences, rotates the database password and checks that the prior password fails. The enrolled API must return identity successfully. The previous worker drains pending and abandoned publishing events before the current worker starts. Both workers publish the same structured event bodies, including attempts, as the expected outbox rows. Wait for process exit before switching workers because a stop request can leave a claimed batch in progress.

The default runs use closed shifts. This exercises synthetic database credentials and outbox publication only. It does not establish concurrent site availability, a new target sale, physical delivery or production failover. Keep a discrepancy held if the proposing manager loses access. Preserve the proposal for audit.

For an open-shift rehearsal, keep both local ports 13757 and 13758 free and use the same PRIOR_WORKER as above.

```sh
CONTROL_SITE=yes SITE=b DRILL_PORT=13758 bash tests/offline-return.sh
```

B keeps an independent API and database running while the harness samples an authenticated receipt lookup and commits new sales on B. A's returned checkout identifiers must remain disjoint from B's payments and receipts. This is a planned offline move with downtime on A. Successful B samples cannot establish uninterrupted availability between probes. The simulation does not test a physical printer or certify production recovery time.

Prior worker provenance is supplied by the caller. Record the checkout commit and build log separately. The printed path and digest identify the file, but two revisions can build the same entrypoint. The drill checks enrolled staff identity and compares each structured publication with its pending event. It pins the API to loopback. A failed stop retains the private scratch directory and fails the drill. Inspect logs locally, confirm every child and cluster has exited before removing it, and never upload the temporary keys.

The active drill preserves one sale, an unpaid prepared checkout and a handover sale. A fourth sale's response is dropped after preparation; its checkout must be readable on the restored target before replaying the same key and body returns the original result without a second payment. Changed replay data must conflict. A deliberately stale worker claimant must be refused while another claimant owns the event, and the abandoned publication must be reclaimed after its claim expires. On the back hop, an unpaid checkout must block a drawer count. Committing it clears the hold and the final count balances.

The kitchen subscribes before the cutover worker publishes both orders and compares full event bodies to the snapshot. On return a new stream confirms readiness and heartbeat while REST recovers all four tickets. The browser requires a fresh snapshot and authenticated heartbeat within six seconds or hides the board and retries. The drill times each fenced dump through authenticated API checks and separately times SSE readiness and the verified REST snapshot from the same start. DRILL_LIMIT_MS defaults to 30000 for all three local measurements. Use a positive integer of at most nine digits. Fractional elapsed milliseconds round up. Exceeding it prints an alert and fails the drill. These are not production recovery guarantees.

### Rehearse application rollback on the current schema

Build both entrypoints from the same trusted checkout of c42adda. Keep migration
0018 through 0020 applied. The shell harness requires Perl POSIX setsid. With the same local prerequisites as above, run the following
in a fresh shell with a private writable directory outside the drill scratch tree.

```sh
export PRIOR_API=/absolute/path/to/c42adda/apps/api/dist/main.js
export PRIOR_WORKER=/absolute/path/to/c42adda/apps/api/dist/worker.js
export DRILL_ALERT_DB=/absolute/private/path/drill.sqlite
ACTIVE_SHIFT=yes CONTROL_SITE=yes SITE=b DRILL_PORT=13758 bash tests/offline-return.sh
node tests/drill-alert.mjs list a
node tests/drill-alert.mjs list b
```

Optional Telegram test notifications require POSIX file permissions. Use
macOS or Linux, including a WSL Linux filesystem with the Linux Node runtime.
Native Windows Node cannot validate these mode bits and rejects the hook.
Start a private chat with a dedicated
bot. Store its token and numeric chat ID as JSON strings in fields `token` and
`chatId` in an owner-only file (mode 0600) outside the checkout. Set
`TAUKEI_DRILL_TELEGRAM_FILE` to its absolute path in the drill shell before
starting. Each recorded failure triggers one marked message with site, phase
and run ID. Check Telegram before retrying an uncertain delivery. Keep the
signed acknowledgement workflow. A host outage requires an independent monitor
because the cleanup hook runs on the drill host.

The first restored cluster runs the prior API and worker. The return cluster runs
the current pair and replays the sale committed by the prior API. Do not use
3d45a51 for the current kitchen client. Its stream lacks authenticated heartbeat
events. The active drill checks scope and heartbeat before replay on each restored API. This rehearsal covers checkout and publication compatibility only.

Run `bash tests/rehearse-alerts.sh` with the same built API, prior pair,
PostgreSQL tools and OpenSSL 3 or newer. Reserve local port 13757.
This isolated exercise corrupts a disposable dump and then runs a separate
restore with a live placeholder that never starts serving requests. Require
both cut-backup and cut-service alerts after cleanup. Each alert must pass
delivery, independent inbox inspection, synthetic acknowledgment and offline
receipt verification. The script generates temporary keys and deletes its
journals and keys on exit. Keep its console results with the candidate SHA.
This exercises local processes only. An operator still needs to witness
real transport, review the alert and confirm response time against agreed
limits. A cleanup alarm takes priority if a child cannot be stopped cleanly.

The optional SQLite journal records one row per site run after preflight.
A null finish time requires investigation. Nonzero status indicates a failed
run. Before starting a drill with local acknowledgement, configure both
DRILL_OPERATOR_PUBLIC_KEY and DRILL_SOURCE_PUBLIC_KEY with distinct trusted
Ed25519 public PEM files. Leave both unset for recording only. The run pins
both public keys. Keep the same pair available for verification. Use disposable
synthetic identities only. Use a separate trusted pair for each deployment.
For each signature, independently check the site, run and failure against the
original evidence before signing the exact output bytes including the newline.
Never blindly sign journal data. The following commands use raw signature files.

```sh
node tests/drill-alert.mjs source a "$RUN_UUID" > failure.json
# The drill source signs failure.json externally to produce source.sig
node tests/drill-alert.mjs challenge a "$RUN_UUID" source.sig > challenge.json
# The operator signs challenge.json externally to produce operator.sig
node tests/drill-alert.mjs ack a "$RUN_UUID" operator.sig > receipt.json
node tests/drill-alert.mjs verify a "$RUN_UUID"
node tests/drill-alert.mjs offline a "$RUN_UUID" receipt.json
```

For a synthetic receiver rehearsal, transfer only the exact challenge file
to a separate test process before operator signing. Configure its own
trusted DRILL_OPERATOR_PUBLIC_KEY and DRILL_SOURCE_PUBLIC_KEY, unset
DRILL_ALERT_DB and point DRILL_INBOX_DB at a dedicated absolute SQLite
path in a private directory. Run
`node tests/drill-alert.mjs deliver a "$RUN_UUID" challenge.json`.
A verified first delivery prints Delivered. An identical retry prints
Duplicate without changing the first receipt time. Conflicting content
for a stored run fails. Delivery never acknowledges or clears the failure.
On the receiver, run
`node tests/drill-alert.mjs inspect a "$RUN_UUID" > reviewed.json`.
Only proceed on exit zero. This rechecks the stored challenge against both
trusted keys and the expected site and run. Compare the failure with independent
evidence before externally signing the exact reviewed.json bytes. Return the
signature to the journal host for the ack and verify steps above.
The inbox clock is unsigned. This local exercise leaves network transport,
operator receipt and escalation timing unverified.

The v2 operator challenge includes the source signature. Runs predating dual
pinning stay listed. Do not retroactively assign a source key. Verify any
existing signed exports separately with their original trusted pair. The
local acknowledgement timestamp is unsigned metadata. Identical retries return the same
receipt. Offline verification requires both independently trusted public keys
and no database. It authenticates the failure and acknowledgement, not delivery,
time, staff revocation, or recovery success. Failed runs stay failed.
Protect the file with host permissions. Run `node --test tests/drill-alert.test.mjs`
to check failure, scope and duplicate handling.

For a recorded browser upgrade run, use the [phase checklist](TAUKEI-PHASES.md).
For a quick local check run from apps/web with Chrome installed.
Set TAUKEI_PREVIOUS_WEB to the absolute apps/web directory of trusted revision
1bd4b7f and run `node tests/browser-upgrade.mjs`. The test builds both controllers
with the current toolchain, restarts Chrome using a temporary profile, and
uses simulated API responses. A missing checkout followed by a late receipt
must remain under reconciliation.

### Inspect a held HTTP checkout after a debug mTLS upgrade

Only after confirming the same synthetic installation and provisioning its
test enrollment, add `--dart-define=TAUKEI_UPGRADE_HTTP=true` to the mTLS
debug build. Preserve the original app data. Without this option legacy HTTP
rows stay blocked. Sign-in verifies the cashier and installation before a
conditional write changes the origin and adds a persistent lookup-only flag.
A mismatched or damaged row must stay blocked. Even a successful receipt
lookup requires manager reconciliation. Never clear the journal, downgrade,
repeat collection or retry settlement to release this hold. This exercise does
not establish installed Android upgrade support or server downgrade protection.
