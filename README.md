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

Expect three healthy services per site and two pass lines. Each fresh database starts at order 1. The test uses one checkout ID and key across both sites, checks distinct order IDs, rejects cross-site tokens, races duplicate POSTs, reads back the receipt, checks two conflicts, retires settled and unused keys to verify durable 409 IDEMPOTENCY_KEY_RETIRED behavior and runtime-role denial, waits for worker publication and checks payment grants and rollback across eight tables. Rollbacks consume sequence values. Run on paired fresh volumes before manual sales.

## Browser handoff

Use `http://127.0.0.1:3101/api/v1` for A and port `3102` for B. Check `/health/ready` and `/docs` under that prefix. See `openapi/taukei-v1.json`. Proxy requests through the local web server. Keep `.runtime` secrets off the client. `node scripts/site.mjs a token` prints a one-hour synthetic bearer token for A. Substitute `b` for B. Never paste tokens or environment files into evidence.

POST `/sales` with JSON, `Authorization: Bearer <token>` and `Idempotency-Key` set to a fresh UUID. Replace the sample checkout ID with another UUID. Persist both IDs and the body before sending.

```json
{"checkoutId":"replace-me","shiftId":"shift-synthetic-001","items":[{"productId":"nasi-lemak-ayam","quantity":1,"modifierIds":["extra-ayam"]}],"payment":{"method":"cash","tenderedSen":2000}}
```

Expect HTTP 201, total 1500 sen and change 500. After a lost response GET `/checkouts/{checkoutId}` with the same authorization. If unresolved retry the identical request with the original key. Stop on 409 and reconcile; `IDEMPOTENCY_KEY_RETIRED` on POST is final even when GET still recovers the original receipt. Report the SHA, OS, service health and sanitized test results in the private PR.

## Cleanup and scope

Use `node scripts/site.mjs a down` and repeat for B. Add `-v` only to erase disposable site data. Initialization runs on empty volumes. Keep `.runtime` while reusing volumes. For failures inspect `node scripts/site.mjs a logs --tail 50 api worker db` locally.

This experiment uses local PostgreSQL, synthetic staff tokens and a worker that logs events. Windows verification, web retry UI, Supabase Auth and Storage, backups, generated clients and WebSocket delivery remain separate checks. Do not deploy this fixture.
