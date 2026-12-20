# Taukei cashier till

This is the browser slice for TK-003: one synthetic RM15 cash sale, saved before transmission, with original-receipt recovery after a lost response. It talks only to the existing API and shared contracts.

## Run against the two native installations

Start the Windows A/B fixture from the patched native worktree in a separate terminal. Keep it open and note the printed disposable directory paths.

```powershell
$env:TAUKEI_PG_BIN = 'C:\Users\i772\AppData\Local\envkit\services\postgres\19.0\bin'
Set-Location C:\dev\taukei-win-001
node scripts/native.mjs up
```

In this worktree, install with the pinned package manager. Use Corepack because the globally installed pnpm major does not accept this lockfile.

```powershell
corepack pnpm install
corepack pnpm --filter @taukei/contracts build
```

Start Site A in one terminal and Site B in another. Both variables are required: the API target is the origin the till calls, and `VITE_TAUKEI_INSTALLATION_ID` is the installation this origin is allowed to serve.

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
- **Verified staff session.** A pasted token is held only in memory while a read-only authenticated `GET /api/v1/checkouts/auth-probe-*` checks it. Only a typed `CHECKOUT_NOT_FOUND` confirms acceptance, and only then is the token persisted. Rejected or storage-failed credentials cannot authorize a sale.
- **Durable intent.** Before `POST /api/v1/sales`, the till saves the origin, installation, brand, checkout ID, idempotency key, normalized request and tendered amount. Two requests to the same form are guarded in memory; tabs sharing the origin and installation use the Web Locks API. If Web Locks is unavailable, the till reports the lock failure and disables payment and recovery. There is no storage-lease fallback.
- **No reply is not permission to apply a receipt.** A lost, timed-out or malformed response leaves the saved payment in `Checking payment`, blocks another collection and offers an authenticated original-checkout check.
- **Identity before receipt.** The POST reply is held as the pending intent's `originalReply`, never displayed. The till then performs `GET /api/v1/checkouts/{checkoutId}` with the same staff session. Basket, line quantities, modifiers, tendered amount and integer totals must match, and the POST reply and lookup must be the same receipt, sale and order before the receipt replaces the pending record.
- **Conflicts stay reconciled.** HTTP 400/409/422, an identity mismatch, or a lookup with no original record does not produce a receipt. `Payment needs review` never clears merely because a later lookup finds something. A same-key retry is offered only after the authenticated lookup returns typed `CHECKOUT_NOT_FOUND` for an otherwise valid saved payment.
- **Crash boundary.** If a tab dies while the POST result is unknown, the persisted `sending` record cannot prove whether it was safe to apply. On reload it moves to manager reconciliation without displaying a receipt. If the original 201 reply itself was safely persisted before the crash, reload can finish the authenticated identity check and show that receipt.
- **Unsaved receipts are recoverable.** If the final receipt write fails, the receipt stays on screen as unsaved, another sale is blocked, and the till can retry saving the receipt or check the original checkout. A failed safety transition locks the current tab in memory. A persisted `sending` checkpoint with no saved reply is never automatically promoted to a receipt, including after reload.

Legacy records and unknown storage keys are not silently cleared by this slice. A manager reconciliation workflow and real authentication remain outside the browser slice.

## Checks

```powershell
corepack pnpm --filter @taukei/web typecheck
corepack pnpm --filter @taukei/web test
corepack pnpm --filter @taukei/web build
```

The 51 unit tests cover cash parsing and formatting, scoped storage and endpoint pins, legacy blocking, token acceptance timing and storage failure, save-before-send, API timeout/stalled-body/network handling, POST/lookup identity comparison, receipt and checkout shape checks, same-key retry and conflict behavior, crash recovery boundaries, cross-tab serialization, editable receipt recovery, persistence failures and fail-closed missing Web Locks.

The browser checks need both real sites running with the matching installation IDs above. Tokens are passed only through process environment variables.

```powershell
$env:TAUKEI_E2E_URL = 'http://127.0.0.1:5173'
$env:TAUKEI_E2E_URL_B = 'http://127.0.0.1:5174'
$env:TAUKEI_E2E_TOKEN = '<one-hour Site A token>'
corepack pnpm --filter @taukei/web e2e
```

`e2e` drops the real 201 reply before the browser receives it, checks the persisted intent and blocked UI, reloads to recover the identical original receipt through authenticated lookup, proves repeat reload has no extra POST/GET, presses submit twice while the request is gated, then delays the real response beyond the eight-second client timeout and recovers after reload. Desktop and 390px screenshots are written to `%TEMP%\taukei-cashier-e2e` by default.

`e2e:concurrency` runs two tabs on Site A and requires one POST and one shared receipt, then opens a separate context with `navigator.locks` removed and proves payment and storage remain disabled.

`e2e:installation` uses the real Site A and Site B origins in one browser context. It drops and recovers Site A's checkout, pays independently on Site B, then returns to Site A to recover its original receipt. Site B never looks up Site A's checkout; Site A does. Set `TAUKEI_E2E_TOKEN_A`, `TAUKEI_E2E_TOKEN_B` and, if needed, `TAUKEI_E2E_URL` / `TAUKEI_E2E_URL_B`.

## Contract readback

- `POST /api/v1/sales` returns `201` for a commit or same-key/fingerprint replay; `apps/api/src/sales.controller.ts` documents this as "Sale committed or original result replayed". The API stores and replays the response from `checkout_requests.response` in `db/migrations/0001_sales_authority.sql`.
- `GET /api/v1/checkouts/{checkoutId}` maps to `api_get_checkout` and returns the stored checkout response only for the owning active staff member (or a manager), or typed `CHECKOUT_NOT_FOUND`. It is an authenticated read of the authority record, not a browser cache.
- `SaleReceiptLineResponseDto.unitPriceSen` includes selected modifiers; `lineTotalSen` is what the receipt displays. The till validates these integer-sen fields without changing the shared contracts or API.

## Deliberate gaps

This slice does not open a shift, edit a menu, expose a reporting endpoint, deliver WebSockets, implement Supabase Auth/Storage, or verify Docker Compose. The menu, counter and open shift are local synthetic fixtures; the browser starts with a pre-opened shift fixture. The cashier screen and its storage are not a manager reconciliation tool. Payment authority and receipt truth come only from the running API; reporting remains a database/API concern outside this frontend slice.
