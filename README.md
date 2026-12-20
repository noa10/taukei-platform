# Taukei W01 backend smoke test

Use Node 24+ and Docker Desktop with Linux containers and Compose v2. Run from the repository root in PowerShell or a POSIX shell. Use only disposable synthetic data. No host PostgreSQL or pnpm installation is needed.

```powershell
git rev-parse HEAD
node scripts/site.mjs a up --build --wait
node scripts/site.mjs b up --build --wait
node scripts/site.mjs a ps
node scripts/site.mjs b ps
node scripts/smoke.mjs
```

Expect three healthy services per site and the two baseline pass lines. Each fresh database starts at order 1. The baseline test uses one checkout ID and key across both sites, checks distinct order IDs, rejects cross-site tokens, races duplicate POSTs, reads back the receipt, checks two conflicts, waits for worker publication and checks payment grants and rollback across eight tables. Rollbacks consume sequence values. Run on paired fresh volumes before manual sales.

## Retry and retirement checks

Migration `0002_idempotency_retirement.sql` adds owner-only key retirement. In the native path, `scripts/retry-checks.mjs` runs after the baseline smoke test and proves:

- a changed fingerprint returns 409 `IDEMPOTENCY_CONFLICT` without ledger or request changes;
- a pre-commit outbox failure leaves zero sale rows, and an identical single retry creates one settlement;
- two different keys racing a fresh checkout produce one sale, while later keys return 409 `CHECKOUT_ALREADY_PAID` without a new request row;
- after an interrupted response, a first Node client process persists the checkout ID, key and body before the intercepted requests, saves the original per-site receipts after the intercepted 201s, then exits before restart. The native adapter restarts A's API, worker and PostgreSQL on retained data while B stays up. A second fresh Node process reads only the saved intent and races identical retries; B is then restarted on retained data and a third fresh process races again. Every response matches the saved original receipt for its site, with one payment, receipt, order and request per site and one published outbox event for ticket intent. The test checks that the originating intent was persisted before the request, that all three client PIDs are distinct, and that A's request, ledger counts and order/receipt sequences are unchanged by replay;
- an unused key retired on A returns 409 `IDEMPOTENCY_KEY_RETIRED` after restart, checked under the same per-key advisory lock after basic input checks, exact replay and fingerprint checks, and before staff, shift, pricing or checkout validation, checkout creation, financial or outbox writes, or sequence consumption. A's sale rows, key row and order/receipt sequences stay unchanged after rejection and after B uses that key independently;
- an exact replay of a retired committed key returns its original receipt without writes; a changed fingerprint on that key still returns 409 `IDEMPOTENCY_CONFLICT`.

Only the migration owner can call `admin_retire_idempotency_key(key, now())`; the runtime role has no retirement table privileges. `scripts/smoke.mjs` runs only the baseline Docker smoke; the TK-005 restart and retirement suite uses native restart metadata and is not part of the Docker path. `scripts/native.mjs smoke` runs the baseline smoke and the TK-005 suite against disposable Windows/Linux PostgreSQL clusters and restarts the local API, worker and PostgreSQL cluster on its retained data directory. Native restarts use bounded shutdown of every app child, verified PostgreSQL ownership and retained cluster data; an unresolved app-child exit closes its parent pipes, unrefs it, does not mark it exited, and retains the affected fixture without stopping PostgreSQL or deleting files. Native launch failure listeners also cover piped stdout/stderr errors and route them into the same abort and verified-cleanup path. Focused self-checks exercise retry-client pipe errors, invalid reply shapes, unconfirmed exit with on-disk workspace retention, confirmed exit with on-disk workspace removal, self-check stuck-child cleanup, and unresolved native app-child release. Docker restart and existing-volume upgrades were NOT RUN here because the Docker CLI was unavailable and are not supported by the smoke command. Docker initialization applies migration 0002 only to fresh volumes; an existing W01 volume does not automatically apply it, so the owner must migrate it explicitly before relying on retirement enforcement. Worker logs verify that the worker processed each site-local order once; a published outbox job proves durable ticket intent, not physical kitchen delivery. Local rollbacks and injected failures can consume sequence values; they do not create sale rows.

## Browser handoff

Use `http://127.0.0.1:3101/api/v1` for A and port `3102` for B. Check `/health/ready` and `/docs` under that prefix. See `openapi/taukei-v1.json`. Proxy requests through the local web server. Keep `.runtime` secrets off the client. `node scripts/site.mjs a token` prints a one-hour synthetic bearer token for A. Substitute `b` for B. Never paste tokens or environment files into evidence.

POST `/sales` with JSON, `Authorization: Bearer <token>` and `Idempotency-Key` set to a fresh UUID. Replace the sample checkout ID with another UUID. Persist both IDs and the body before sending.

```json
{"checkoutId":"replace-me","shiftId":"shift-synthetic-001","items":[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}],"payment":{"method":"cash","tenderedSen":2000}}
```

Expect HTTP 201, total 1500 sen and change 500. After a lost response GET `/checkouts/{checkoutId}` with the same authorization. If unresolved retry the identical request with the original key. Stop on 409 and reconcile. Report the SHA, OS, service health and sanitized test results in the private PR.

## Cleanup and scope

Use `node scripts/site.mjs a down` and repeat for B. Add `-v` only to erase disposable site data. Initialization runs on empty volumes. Keep `.runtime` while reusing volumes. For failures inspect `node scripts/site.mjs a logs --tail 50 api worker db` locally.

This experiment uses local PostgreSQL, synthetic staff tokens and a worker that logs events. Windows verification, web retry UI, Supabase Auth and Storage, backups, generated clients and WebSocket delivery remain separate checks. Do not deploy this fixture.
