# Taukei synthetic local stack

Use Node 24+ and pnpm 10.33.2. Use only disposable synthetic data. Never paste tokens or environment files into evidence.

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

Expect three healthy services per site and the two baseline pass lines. Each fresh database starts at order 1. The baseline test uses one checkout ID and key across both sites, checks distinct order IDs, rejects cross-site tokens, races duplicate POSTs, reads back the receipt, checks two conflicts, waits for worker publication and checks payment grants and rollback across eight tables. Rollbacks consume sequence values. Run on paired fresh volumes before manual sales.

## Retry and retirement checks

Migration `0002_idempotency_retirement.sql` adds owner-only key retirement. In the native path, `scripts/retry-checks.mjs` runs after the baseline smoke test and proves:

- a changed fingerprint returns 409 `IDEMPOTENCY_CONFLICT` without ledger or request changes;
- a pre-commit outbox failure leaves zero sale rows, and an identical single retry creates one settlement;
- two different keys racing a fresh checkout produce one sale, while later keys return 409 `CHECKOUT_ALREADY_PAID` without a new request row;
- after an interrupted response, a first Node client process persists the checkout ID, key and body before the intercepted requests, saves the original per-site receipts after the intercepted 201s, then exits before restart. The native adapter restarts A's API, worker and PostgreSQL on retained data while B stays up. A second fresh Node process reads only the saved intent and races identical retries; B is then restarted on retained data and a third fresh process races again. Every response matches the saved original receipt for its site, with one payment, receipt, order and request per site and one published outbox event for ticket intent. The test checks that the originating intent was persisted before the request, that all three client PIDs are distinct, and that A's request, ledger counts and order/receipt sequences are unchanged by replay;
- an unused key retired on A returns 409 `IDEMPOTENCY_KEY_RETIRED` after restart, checked under the same per-key advisory lock after basic input checks, exact replay and fingerprint checks, and before staff, shift, pricing or checkout validation, checkout creation, financial or outbox writes, or sequence consumption. A's sale rows, key row and order/receipt sequences stay unchanged after rejection and after B uses that key independently;
- an exact replay of a retired committed key returns its original receipt without writes; a changed fingerprint on that key still returns 409 `IDEMPOTENCY_CONFLICT`.

Only the migration owner can call `admin_retire_idempotency_key(key, now())`; the runtime role has no retirement table privileges. `scripts/smoke.mjs` runs the baseline Docker smoke and auth checks; the TK-005 restart and retirement suite uses native restart metadata and is not part of the Docker path. `scripts/native.mjs smoke` runs the baseline smoke and the TK-005 suite against disposable Windows/Linux PostgreSQL clusters and restarts the local API, worker and PostgreSQL cluster on its retained data directory. Native restarts use bounded shutdown of every app child, verified PostgreSQL ownership and retained cluster data; an unresolved app-child exit closes its parent pipes, unrefs it, does not mark it exited, and retains the affected fixture without stopping PostgreSQL or deleting files. Native launch failure listeners also cover piped stdout/stderr errors and route them into the same abort and verified-cleanup path. Focused self-checks exercise retry-client pipe errors, invalid reply shapes, unconfirmed exit with on-disk workspace retention, confirmed exit with on-disk workspace removal, self-check stuck-child cleanup, and unresolved native app-child release. Docker restart and existing-volume upgrades were NOT RUN here because the Docker CLI was unavailable and are not supported by the smoke command. Docker initialization applies migration 0002 only to fresh volumes; an existing W01 volume does not automatically apply it, so the owner must migrate it explicitly before relying on retirement enforcement. Worker logs verify that the worker processed each site-local order once; a published outbox job proves durable ticket intent, not physical kitchen delivery. Local rollbacks and injected failures can consume sequence values; they do not create sale rows.

## Native (PostgreSQL 17–19)

Set `TAUKEI_PG_BIN` to a PostgreSQL 19 `bin` directory containing `initdb`, `pg_ctl`, `postgres`, `psql` and `pg_isready`:

```powershell
$env:TAUKEI_PG_BIN = 'C:\Users\i772\AppData\Local\envkit\services\postgres\19.0\bin'
node scripts/native.mjs doctor
node scripts/native.mjs smoke
```

The smoke command creates disposable A/B clusters (ports 55431/55432), binds API A/B to 3101/3102, starts API and worker, runs the baseline sale checks, retry checks and the auth/role boundary checks, then stops PostgreSQL and removes the temporary directories. `node scripts/native.mjs up` keeps both stacks running until Ctrl+C.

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

Expect `201`, total 1500 sen and change 500. Persist the checkout ID, body and key before sending. After a lost response GET `/api/v1/checkouts/{checkoutId}` with the same identity. If unresolved, retry the identical request with the original key; stop on `409` and reconcile. A changed payload or replay under a different staff, checkout or outlet binding returns `409 IDEMPOTENCY_CONFLICT`; a different key against the same staff member's paid checkout returns `409 CHECKOUT_ALREADY_PAID`. Unauthorized reads or writes of another outlet's, merchant's or cashier's stored checkout are hidden as `404 CHECKOUT_NOT_FOUND` or `403 STAFF_FORBIDDEN` as appropriate.

`GET /api/v1/reports/sales.csv` is manager/owner only; a cashier gets `403 ROLE_FORBIDDEN` and a guest or other-outlet/merchant caller is rejected. Rows are limited to the authenticated installation's merchant/outlet sale-time scope and returned as `text/csv; charset=utf-8` with `Content-Disposition: attachment`, `Cache-Control: no-store` and formula-neutralized cells. The auth/session and reports routes are internal implementation routes, not part of the frozen outside contract.

## Frozen contract and scope

`openapi/taukei-v1.json` and the generated TypeScript/Dart clients remain the frozen PR #1 snapshot (canonical LF SHA-256 `b60b7995871bc5b77ca58d0da1854155075debbec795c79b9ff8e89b64bd9cb6`). The new `/auth/session` and `/reports/sales.csv` routes are internal and excluded from that frozen spec and client snapshot; contract regeneration is a separate step. `/docs` continues to expose only the frozen health/sales/checkout contract. Existing generated sales/checkout callers must use a token carrying the required `inst` claim (the token printed by `site.mjs` now does); reissue existing synthetic tokens after deployment.

The slice uses a synthetic pre-opened shift, fixed RM15 menu fixture and local counter. Physical devices, Supabase Auth/Storage, WebSocket delivery, manager reconciliation UI, shift opening, menu management, production reporting/printing, backups and Docker Compose verification remain outside this slice. The existing web till in `apps/web/src/controller.ts` still stores its bearer token via the `localStorage` adapter in `apps/web/src/main.ts`; the HTTP-only session-cookie/CSRF boundary is implemented and API-verified, but the browser till has not been migrated to cookies. Cookie transport checks here run over local HTTP; real HTTPS transport and physical-device mobile secure storage have not been run. `scripts/auth-checks.mjs` covers host, installation, membership, role, outlet, shift, bearer/cookie, CSRF, safe reauthentication, expiry/revocation, replay binding, sale-time scope history, row-value snapshots and scoped CSV checks; it runs from `smoke.mjs` and `native.mjs`.

## Cleanup

For Docker: `node scripts/site.mjs a down` and `node scripts/site.mjs b down`; add `-v` only to erase disposable site data. Keep `.runtime` while reusing volumes. For failures inspect `node scripts/site.mjs a logs --tail 50 api worker db` locally. Do not deploy this fixture.
