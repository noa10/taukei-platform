# Taukei cashier till

This is the browser slice for TK-003: one synthetic RM15 cash sale, saved before transmission, with original-receipt recovery after a lost response. It talks only to the existing API and shared contracts.

## Design language

The till follows the approved Tauke POS design language from the website's `design.md`, not a separate platform theme. `src/tauke-pos.css` is an unchanged copy of the website's `public/tauke-pos.css`; `src/styles.css` imports it first and adds only till layout. The page uses the shared cream, ink, pandan and mint tokens, DM Sans for register controls and Fraunces for editorial headings, with the shared 48px targets, pill actions, 8px fields, 16px tickets and reduced-motion fallbacks.

Both fonts are bundled locally from `src/fonts/` so the till does not depend on a font CDN; their license texts are in `public/licenses/`. The approved receipt wordmark (`public/tauke-receipt-logo.svg`) replaces the previous seal and wordmark treatment, and the approved receipt icon (`public/tauke-receipt-icon.svg`) is the favicon. The old palette, gradients, shadows and stamp styling are removed. The restyle does not change amount validation, storage, idempotency or recovery behaviour. `src/ui-config.test.ts` pins the shared stylesheet, font and SVG hashes and checks that the HTML uses the approved assets and shared controls.

## Run against the two native installations

The recorded browser evidence for this slice used the Windows launcher and PostgreSQL lifecycle from `feat/tk-001-native-windows` commit `9b7de7c25de9fadbdd6203f1a3b73a1808a41071` (PR #4) overlaid on the PR #5 base `9785fc7864b976a9ff0dedea595d5884ac0eb3d6`. The overlay changes only the API listen host and worker heartbeat path, not the sales API, migrations or contracts. That commit is the evidence fixture pin, not a claim that the latest fixture branch head is identical. This is historical evidence, not the current integrated setup. For the integrated candidate use its own native launcher, migrations and cash intent/shift endpoints at the exact candidate SHA (CHECKOUT-INTENTS.md); keep the disposable fixture open and note its directory paths.

```powershell
$env:TAUKEI_PG_BIN = '<path to the PostgreSQL 19 bin directory>'
Set-Location '<path to the patched native worktree>'
node scripts/native.mjs up
```

In this worktree, install with the pinned package manager. Use Corepack because the globally installed pnpm major does not accept this lockfile.

```powershell
corepack pnpm install --frozen-lockfile
corepack pnpm --filter @taukei/contracts build
```

Start Site A in one terminal and Site B in another. Both variables are required for dev and preview: the API target is the origin the till calls, and `VITE_TAUKEI_INSTALLATION_ID` is the installation this origin is allowed to serve. Only the two approved synthetic target/installation pairs below are accepted. A missing value, an arbitrary upstream, a path or credentials in the target, or a target/installation mismatch fails startup instead of silently proxying.

```powershell
# Terminal A — open http://127.0.0.1:5173
$env:TAUKEI_API_TARGET = 'http://127.0.0.1:3101'
$env:VITE_TAUKEI_INSTALLATION_ID = 'a'
corepack pnpm --filter @taukei/web exec vite --host 127.0.0.1 --port 5173 --strictPort

# Terminal B — open http://127.0.0.1:5174
$env:TAUKEI_API_TARGET = 'http://127.0.0.1:3102'
$env:VITE_TAUKEI_INSTALLATION_ID = 'b'
corepack pnpm --filter @taukei/web exec vite --host 127.0.0.1 --port 5174 --strictPort --bypass-lock
```

Open the matching origin, paste that site's disposable one-hour `cashier.token` from the native output into the staff-session field, and pay the displayed RM15 fixture with RM20. Tokens and `.runtime` files stay out of the browser bundle, source control and evidence. The Vite `/api` proxy exists only for local development; the production bundle calls its own HTTP(S) origin.

## V3 safety model

- **Backend identity.** Every till origin must have `VITE_TAUKEI_INSTALLATION_ID`. Before loading state, `GET /api/v1/health/ready` must report that installation and brand. The first accepted health response pins that origin to the installation; later responses naming another installation are rejected, as is a missing or corrupt pin. A missing pin configuration disables the till.
- **Scoped persistence.** Checkout, receipt, token and pin records use `taukei.cashier.v3:` keys. State and token keys include both the normalized origin and installation ID. Receipts remember the brand captured at payment time, not the brand currently returned by health. Any unresolved or corrupt v1/v2 till state blocks the till; older builds' records are never guessed into a site.
- **Verified staff session.** The till checks the synthetic cashier, merchant, outlet, installation and open shift through GET /api/v1/cash/shift/shift-synthetic-001 before a fresh sale. Held receipts use GET /api/v1/auth/identity so a closed shift does not prevent historical lookup.
- **Durable intent.** Before `POST /api/v1/sales`, the till saves the origin, installation, brand, checkout ID, idempotency key, normalized request and tendered amount. Two requests to the same form are guarded in memory; tabs sharing the origin and installation use the Web Locks API. If Web Locks is unavailable, the till reports the lock failure and disables payment and recovery. There is no storage-lease fallback.
- **No reply is not permission to apply a receipt.** A lost, timed-out or malformed response leaves the saved payment in `Checking payment`, blocks another collection and offers an authenticated original-checkout check.
- **Identity before receipt.** The POST reply is held as the pending intent's `originalReply`, never displayed. The till then performs `GET /api/v1/checkouts/{checkoutId}` with the same staff session. Basket, line quantities, modifiers, tendered amount, the quoted RM15 total (`totalSen === 1500`) and integer totals must match, and the POST reply and lookup must be the same receipt, sale and order before the receipt replaces the pending record. A different total or basket is a reconciliation discrepancy, not a receipt.
- **Conflicts stay reconciled.** HTTP 400/409/422, a malformed or mismatched reply, or a saved 201 whose authenticated lookup has no original record does not produce a receipt. A saved reply is never discarded: that lookup case moves to a durable `reconciliation` hold while preserving `originalReply`, and no retry POST is offered. This includes older V3 records that already contain a saved reply. `Payment needs review` never clears merely because a later lookup finds something, and `Retry saving receipt` goes through the same guarded finalizer so it cannot bypass the hold. A same-key retry is offered only in the till session that created the saved checkout, when there is no saved reply and no unsaved receipt, and the failure is a typed HTTP 404 (`kind: "http"`, `status: 404`, `code: "CHECKOUT_NOT_FOUND"`), not a matching error code on another status or a transport error. After a cold reload, every loaded pending checkout is lookup-only: a typed 404 or another empty lookup goes to reconciliation instead of reopening POST, even if the persisted record is only an older `checking` state because receipt and hold writes failed.
- **Crash boundary.** If a tab dies while the POST result is unknown, the persisted `sending` record cannot prove whether it was safe to apply. On reload it moves to manager reconciliation without displaying a receipt. If the original 201 reply itself was safely persisted before the crash, reload can finish the authenticated identity check and show that receipt.
- **Unsaved receipts are recoverable.** If the final receipt write fails, the receipt stays on screen as unsaved, another sale is blocked, and the till can retry saving the receipt or check the original checkout. A storage refresh, recovery, or reconciliation transition preserves that unsaved receipt in memory and keeps New Sale blocked. If an authenticated lookup for a visible receipt returns no record, the receipt stays visible on a reconciliation hold and Retry saving receipt is disabled. If persisting that reconciliation hold fails, the till keeps the hold and the visible receipt in memory, treats storage refreshes as still locked, and refuses to clear the hold through Retry saving receipt or the receipt finalizer. An unrelated receipt-only record from another tab neither clears that hold nor unlocks New Sale; only a persisted reconciliation for the same checkout or a receipt matching its exact recorded reply resolves it. A corrupt storage read preserves any visible receipt and locks the till. Retrying the save rechecks the saved intent under the lock; a queued New Sale reset only clears the exact receipt it displayed. A failed safety transition locks the current tab in memory; if an unsaved receipt was visible, it remains visible and non-actionable while locked. A persisted `sending` checkpoint with no saved reply is never automatically promoted to a receipt, including after reload. A cold reload cannot see an in-memory unsaved receipt; the loaded pending record is lookup-only, so an empty lookup holds it for reconciliation and never re-enables POST or the cash prompt.

Legacy records and unknown storage keys are not silently cleared by this slice. The integrated manager view supports an audited no-cash release for matching pre-confirmation records only (CHECKOUT-INTENTS.md). A manager release blocks settlement on the server. Dismissing the cash prompt leaves the till held for manual reconciliation, even after release. Conflicting pre-cash evidence and cash-confirmed/legacy attempts remain held. Real authentication and physical cash handover remain outside the verified synthetic slice.

## Checks

```powershell
corepack pnpm --filter @taukei/web typecheck
corepack pnpm --filter @taukei/web test
corepack pnpm --filter @taukei/web build
```

The unit tests cover cash parsing and formatting, scoped storage and endpoint pins, legacy blocking, token acceptance timing and storage failure, cancelled token checks, verification invalidation before persistence and before POST, save-before-send, API timeout/stalled-body/network handling, POST/lookup identity comparison including the quoted RM15 total, receipt and checkout shape checks, typed-404-only same-key retry, cold-reload lookup-only recovery, older saved replies and non-404 errors, conflict behavior, crash recovery boundaries, cross-tab serialization, guarded unsaved-receipt recovery including repeated write failures, corrupt reads, missing lookups, unwritten reconciliation holds across refreshes and unrelated receipts from other tabs, stale startup and Retry Save operations, stale-reset protection, persistence failures, fail-closed missing Web Locks, explicit Vite target/installation validation for every serving command and the inert pre-JavaScript token and cash forms.

The browser checks require Microsoft Edge (`msedge`) installed on the machine (Playwright launches the installed `msedge` channel), Node.js 24, PostgreSQL 19, and both real sites running with the matching installation IDs above. Tokens are passed only through process environment variables.

```powershell
$env:TAUKEI_E2E_URL = 'http://127.0.0.1:5173'
$env:TAUKEI_E2E_URL_B = 'http://127.0.0.1:5174'
$env:TAUKEI_E2E_TOKEN = '<one-hour Site A token>'
corepack pnpm --filter @taukei/web e2e
```

`e2e` drops the real 201 reply before the browser receives it, checks the persisted intent and blocked UI, reloads to recover the identical original receipt through authenticated lookup, proves repeat reload has no extra POST/GET, presses submit twice while the request is gated, then delays the real response beyond the eight-second client timeout and recovers after reload. Desktop and 390px screenshots are written to `%TEMP%\taukei-cashier-e2e` by default.

`e2e:concurrency` runs two tabs on Site A and requires one POST and one shared receipt, then opens a separate context with `navigator.locks` removed and proves payment and storage remain disabled.

`e2e:installation` uses the real Site A and Site B origins in one browser context. It drops and recovers Site A's checkout, pays independently on Site B, then returns to Site A to recover its original receipt. Site B never looks up Site A's checkout; Site A does. Set `TAUKEI_E2E_TOKEN_A`, `TAUKEI_E2E_TOKEN_B` and, if needed, `TAUKEI_E2E_URL` / `TAUKEI_E2E_URL_B`.

## Kitchen board (TK-011)

The kitchen board is the Vite multi-page entry `kitchen.html` plus `src/kitchen.ts`, `src/kitchen-board.ts`, `src/kitchen.css` and the self-hosted assets under `public/kitchen`. Its internal API routes are excluded from the frozen OpenAPI contract.

- `GET /api/v1/kitchen/tickets` returns the authoritative snapshot for the signed-in staff member's installation, merchant and outlet scope. Access requires both normal staff authentication and an explicit `kitchen_access` grant.
- `GET /api/v1/kitchen/stream` is a same-origin SSE stream. It emits `ready`, then `order.updated` frames with an event ID matching the `id:` field. It re-authenticates on refresh, background heartbeats and reconnect, and closes with `access-ended` when the session is revoked or the staff version changes.
- `POST /api/v1/kitchen/tickets/{orderId}/advance` accepts only `{ "revision": current }` and queues the next outbox revision for that explicit cook action. A stale or simultaneous action returns `409 TICKET_REVISION_CONFLICT`, and an out-of-scope or unknown order returns `404 TICKET_NOT_FOUND`. The API never prints, collects payment or changes the sale ledger.

Migration `0004_kitchen.sql` creates the private `kitchen_access` and `kitchen_tickets` tables. The trigger on new orders pins the destination installation and scope. Publication, projection and the outbox notification commit together. Revisions 1, 2 and 3 map to `queued`, `preparing` and `ready`. Exact duplicate publication is a no-op, stale revisions are ignored, and a changed body at the same revision raises `TICKET_REVISION_CONFLICT`.

The browser signs in through the existing HTTP-only session cookie and CSRF flow, keeps the bearer token only in memory, rejects foreign installation or outlet metadata before rendering, applies only higher revisions and rebuilds from REST after a disconnect or reconnect. It clears the board immediately when access ends.

Checks:

```sh
corepack pnpm build
node --test tests/kitchen/reconnect.test.mjs
node scripts/native.mjs smoke --kitchen
```

`smoke --kitchen` runs disposable A/B PostgreSQL fixtures. It covers rollback before commit, worker crash/reclaim and exact redelivery, duplicate and older frames, quiescent REST snapshots, simultaneous advance conflicts, conflicting event bodies, forged `pg_notify` payloads, cross-installation and role denials, cookie and staff-version revocation disconnect, and unchanged payment, receipt and print counts. The assertions inspect the real database, API, projection and compiled board.

For the real-browser check, keep `node scripts/native.mjs up` running and note the printed `a disposable directory` path. Start a loopback Vite server for A with `TAUKEI_API_TARGET=http://127.0.0.1:3101` and `VITE_TAUKEI_INSTALLATION_ID=a`, then run `node apps/web/tests/kitchen.mjs` with `TAUKEI_TEST_SITE_DIR` set to that disposable directory path and `CHROMIUM_BIN` set to an installed Chromium headless shell. The test signs in, creates a real synthetic sale, advances it through queued/preparing/ready, reloads, re-subscribes, revokes the cookie without a board request, and asserts one visible copy, no token leakage in storage, no unexpected writes, no page errors and zero `window.print` calls.

## Contract readback

- `POST /api/v1/sales` returns `201` for a commit or same-key/fingerprint replay; `apps/api/src/sales.controller.ts` documents this as "Sale committed or original result replayed". The API stores and replays the response from `checkout_requests.response` in `db/migrations/0001_sales_authority.sql`. Migration `0002_idempotency_retirement.sql` keeps durable retired keys that take precedence on POST (`409 IDEMPOTENCY_KEY_RETIRED`) while GET still resolves a settled checkout's original receipt.
- `GET /api/v1/checkouts/{checkoutId}` maps to `api_get_checkout` and returns the stored checkout response only for the owning active staff member (or a manager), or typed `CHECKOUT_NOT_FOUND`. It is an authenticated read of the authority record, not a browser cache.
- `SaleReceiptLineResponseDto.unitPriceSen` includes selected modifiers; `lineTotalSen` is what the receipt displays. The till validates these integer-sen fields without changing the shared contracts or API.

## Deliberate gaps

This slice does not open a shift, edit a menu, expose a reporting endpoint, deliver WebSockets, implement Supabase Auth/Storage, or verify Docker Compose. The menu, counter and open shift are local synthetic fixtures; the browser starts with a pre-opened shift fixture. The cashier screen and its storage are not a manager reconciliation tool. Payment authority and receipt truth come only from the running API; reporting remains a database/API concern outside this frontend slice.

## Practice shift and private RC role checks

With Chrome installed, build and serve the synthetic Site A preview from the repository root. The shift suite intercepts all API traffic and needs no backend or staff credentials.

```sh
VITE_TAUKEI_INSTALLATION_ID=a pnpm --filter @taukei/web build
TAUKEI_API_TARGET=http://127.0.0.1:3101 VITE_TAUKEI_INSTALLATION_ID=a pnpm --filter @taukei/web preview --strictPort
```

In another terminal, run `pnpm --filter @taukei/web e2e:shift`. Keep the preview on `http://127.0.0.1:4173`.

Run `pnpm --filter @taukei/web e2e:rc-roles` only against a private, disposable synthetic Site B RC gateway reachable at `http://127.0.0.1:45174`. Chrome is required. Start with a fresh fixture and run the cashier browser recovery suite (`pnpm --filter @taukei/web e2e`, which uses Microsoft Edge) with `TAUKEI_E2E_URL=http://127.0.0.1:45174`, `TAUKEI_E2E_INSTALLATION=b`, `TAUKEI_E2E_SITE=B`, and a disposable Site B cashier token in `TAUKEI_E2E_TOKEN`. Wait for the resulting three MYR 15.00 sales to appear as queued kitchen tickets for the same outlet and Kuala Lumpur business date. The role check advances one ticket to ready and checks MYR 45.00 in manager sales, so use a fresh fixture for each run.

Supply the matching Site B kitchen and manager tokens through the `RC_KITCHEN` and `RC_MANAGER` process environment variables. Load the short-lived tokens from private files or a secret manager and scope them to the test process. Keep token values out of the repository, command history, and logs.

## Manager sales and receipt checks

Open **Manager sales** from the till or visit `/manager.html`. Set
`VITE_TAUKEI_INSTALLATION_ID` to the approved site at build time as well
as when running the dev server. Use the matching disposable installation’s
`manager.token` from `node scripts/native.mjs up`. Keep that file private.
The dashboard keeps its credential in memory only and clears it on sign-out,
when hidden, or after five minutes.

Sales and CSV use the selected Kuala Lumpur business date. They are separate
reads, so refresh if sales arrive during export. Checkout ID search spans dates.
Use the ID shown on the interrupted till, not an order or receipt number.
An exact receipt reference enables a separate manager or owner confirmation with a reason. POST /api/v1/cash/confirm stores one decision per paid checkout. Identical retries by the same actor succeed. Conflicting evidence stays on hold. A match does not verify
physical cash handover or clear a device hold. A missing record may mean
access was denied. Keep the payment on hold and investigate with the cashier.

For the browser test, run the web dev server on port 5197 with the approved
site A target. Set SITE_A and SITE_B to the two disposable directories printed
by the native launcher. From apps/web run `node tests/manager.mjs` with Chrome
installed. Setup makes one synthetic sale. The test also records one explicit manager confirmation.

For an installation that only exposes the read-only manager API, build or serve
the web app with `VITE_TAUKEI_MANAGER_MODE=read-only`. This keeps the daily
sales report, CSV export and scoped receipt lookup, but hides the cash drawer,
cash count, hold warning and all confirmation or release controls. Lookup never
calls the legacy cash review or intent routes. Leave the variable unset (or
`legacy`) to preserve the existing manager behaviour; a defined empty or other
value locks the page. Read-only mode deliberately leaves any pre-existing
legacy `drawer-pending:<installation>` localStorage entry untouched as recovery
evidence; it never reads, acts on or clears it, and keeps the drawer and
reconciliation controls hidden. The client UI is not an authorization boundary:
the API must omit the legacy cash, intent, review and drawer routes and enforce
report and receipt roles and outlet scope. Report, CSV and receipt responses
are `Cache-Control: no-store`.

For browser checks from apps/web with Chrome installed:
- `node tests/manager-readonly.mjs` runs the mocked read-only contract.
- `node tests/manager-mode-gate.mjs` verifies empty and unsupported modes fail
  closed.
- `node tests/manager-drawer.mjs` keeps the existing legacy drawer contract.
- From the repository root, `./tests/bakaris-synthetic-manager-browser.sh` runs
  a disposable private PostgreSQL, HTTPS/mTLS API and built read-only bundle,
  exercising the real manager report, CSV and receipt lookup plus cashier
  denial. It builds with Vite `mode: 'synthetic-test'`; the exact synthetic
  staff identity and host are allowed only by that test-only Vite build guard.
  Never use this mode for a production bundle. In `scripts/check-candidate.sh`,
  `TAUKEI_CANDIDATE_SYNTHETIC=1` runs the synthetic HTTP/sales suites without
  browser dependencies, while `TAUKEI_CANDIDATE_SYNTHETIC_BROWSER=1` runs this
  manager browser suite.

### Typed synthetic practice opening journal

For a synthetic practice build the **Open a practice shift** action now requires
an enabled opening-evidence server and a fresh authenticated `/catalog/opening/scope`
response. It never falls back to the legacy `/catalog/open` POST when the new
profile is disabled. The browser persists a versioned, tokenless intent under
its station Web Lock before submission. Recovery checks that exact intent with
fresh matching scope; a refusal or unknown result remains held. Only an explicit
reconciliation after an incomplete exact lookup can request a durable fence.
Legacy/unreadable storage is held for manager review. A committed, currently
open decision can continue; a closed or fenced decision cannot start checkout.
Existing sale recovery remains a separate path, including ordinary Connect.
The presence of any saved sale quote, pending key or amounts key (even an empty
value), or an unreadable sale journal, blocks a new practice opening; none is
cleared by this guard.

Each typed opening, lookup and reconcile POST now carries the exact saved
intent ID, shift ID, float and expectedScope (installation, outlet, staff,
session version and uppercase SHA-256 device fingerprint). The scope is an
equality precondition, not authentication authority. The server must reject a
valid expectedScope that differs from the current authenticated binding before
writes and after serialization waits. The browser does not replace the saved
scope, clear a journal on a status-only refusal, or fall back to legacy open.
The disposable real mTLS test switches from a valid scope on one enrolled
certificate to another enrolled certificate for the first opening POST: it
requires a 403, unchanged shift/intent/finance rows and sequences, the original
journal held without checkout, and explicit recovery only on the original
scope. It does not qualify a persistent gateway or physical release build.

From the repository root, after the frozen dependency install, run `pnpm build`,
`pnpm --filter @taukei/web typecheck`, `pnpm --filter @taukei/web test`,
`(cd apps/web && pnpm exec node tests/station-open.mjs)` and
`bash apps/web/tests/station-opening-live.sh`. The last probe creates its own
private disposable PostgreSQL cluster, test TLS identities and loopback API;
it checks actual server decisions against independent database rows and real
Chromium browser recovery. It must never use existing outlet or gateway data.
The default-off/no-practice browser path and legacy server contract remain
separate. The old UI released its first exact fresh record after a complete
legacy `/open` refusal (400/403/409), but that is not a typed disposition.
Typed requests retain even a first status-only refusal until exact current
lookup or an explicitly requested fence; no automatic replay or legacy fallback.
With `CATALOG_TLS_TEST=yes CASH_BROWSER_TEST=yes bash tests/enroll.sh`, the
legacy server's `/open` races, exact replay and no-write refusal snapshots are
checked independently. The `PRACTICE_SALE=yes` browser scenario explicitly
uses its preopened legacy shift: the new typed UI first receives a real 404
scope response, sends neither opening POST, then uses ordinary Connect to
exercise the existing sale, lost reply, receipt, concurrency and cleanup gates.
This is not qualification of the removed legacy opening UI. Build the Central
synthetic bundle first with `VITE_TAUKEI_INSTALLATION_ID=central
VITE_TAUKEI_STAFF_HOST=pos.example.org VITE_TAUKEI_CASH_LAB=synthetic`.

For the separate integrated typed synthetic day, run
`bash tests/bakaris-shift-close-journey.sh --typed-day` after `pnpm build`. It
requires private PostgreSQL 18+, Chrome and real test mTLS enrollment; opens
RM200 through the typed browser, recovers a committed opening and lost sale
reply, verifies three sales totaling RM37.50 against actual finance, receipt,
kitchen revision, manager JSON/CSV and simulated RM237.50 close records. A
separate zero-sale shift proves a one-sen variance hold. It does not qualify
physical cash or strict witnessed drawer reconciliation. No live sales or
production qualification are implied.
