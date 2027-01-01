# Typed integrated POS versus strict drawer authority

**Negative compatibility probe, not strict drawer or production acceptance.**
The integrated catalog day and the strict drawer rehearsal are different
authorities. A simulated shift close is not a witnessed drawer count.
Do not expose a legacy sale endpoint, remove a guard, loosen a readiness pin,
or import an historical ledger in order to make the integrated test green.

## Reproducible local evidence

On a clean integrated candidate, with frozen dependencies and PostgreSQL 18+
available, run:

```sh
pnpm build
timeout -k 90 180 bash tests/bakaris-strict-compat.sh
```

This script scrubs inherited database, TLS and application configuration,
initializes its own private UNIX-socket cluster and uses a fresh loopback HTTPS
port, disposable TLS identities and synthetic catalog products. It cannot
target an existing outlet, persistent gateway or A/B database. It provisions the
opening fixture but **does not provision the synthetic shift-close function or
any strict drawer authorities**.

The test creates the same typed practice day: RM200 opening, three direct
authenticated catalog settlements RM13, RM13 and RM11.50; verifies the actual
receipt/order/checkout/payment/allocation/line joins; verifies exact opening
lookup and current manager/owner sales reports; and checks that the missing
drawer route and strict readiness rejection are nonmutating. The RM237.50
number is arithmetic only. One owner uses a distinct allowed synthetic TLS
certificate and a separate bearer identity; this is not a physical witness.

Finally, the test installs only the original, unmodified 0007 guard inside
that same disposable cluster as a negative compatibility experiment. An
already-committed receipt remains exact; a new valid catalog quote cannot
settle. A direct runtime invocation confirms the guard is the source of the
409, not just a controller validation refusal. Full public-table row hashes
and sequence state are compared for each expected no-write window. Successful
and refused sale rows are independently counted. The cluster and private test
credentials are cleaned up; safe hashes remain in the outer test log.

A passing run ends **STRICT COMPATIBILITY GAP CONFIRMED**, not strict
acceptance. It deliberately does not test actual drawer counts, count races,
variance holds, witness resolution, print custody, or a persistent restore.

## Why the bridge is not a flag change

1. `apps/api/src/app.module.ts` registers CatalogController, a restricted
   integrated read/report/kitchen surface and optional synthetic count route
   for the staff-catalog profile; the full CashController lives in the
   mutually exclusive non-catalog branch. The actual strict
   `/cash/drawer/:id` guard in `cash.controller.ts` requires strict mode,
   the synthetic drawer rehearsal flag, allowed TLS and manager/owner before
   invoking `api_drawer`. Simply enabling a flag cannot register that
   route. Registering the entire CashController would also expose unrelated
   legacy cash mutations. Do not do either.
2. `db/bootstrap/outlet.sql` installs the catalog/station bootstrap
   and the selected earlier migrations, not 0007, 0010, 0012 or 0015–0020.
   The strict readiness check in `database.service.ts` requires the exact
   `api_drawer` signature, owner relationship and 0020 wrapper hash, as well
   as the applicable strict table-lab protections. The integrated practice
   fixture has neither `drawer_events` nor the strict ledger, count basis,
   or wrapper. Adding flags fails readiness rather than granting authority.
3. In `tests/practice-cash-opening.sql`, the practice sale uses an
   authenticated device-bound quote and calls `api_create_sale_scoped` to
   write the scoped financial records. It does not prepare a strict
   `cash_intents` row. Migration 0007 requires such a row at checkout
   insertion, additionally fixes cash-intent preparation and settlement to
   the old RM15 one-item register basket with nasi lemak and extra ayam.
   The integrated RM13/RM11.50 cart cannot pass that contract. No
   fabricated intent or disabled trigger is an acceptable adapter.
4. The legacy strict table-lab migrations carry a separate ledger, posting
   and hold triggers, count basis and independent proposal/resolution/
   retirement audit. 0015 explicitly requires a fresh drawer fixture or
   deliberately authorized historical import, verifies complete historical
   payment/receipt/allocation relationships, and posts one ledger row per
   channel/payment. 0016–0020 preserve witnessed decisions and immutable
   evidence, not just totals. These are not installed or certified by the
   practice fixture. The negative probe does not run that migration chain.

## Smallest sound next implementation packet (design, not execution)

Coordinate with the existing restore and operational-integrity owners first.
Do not amend the legacy fixed register authority or provision production.
Use a *new explicitly selected, test-only dedicated strict integration
profile* with independently pinned fixture/readiness and exactly the permitted
catalog and drawer operations, and no synthetic-close helper:

- **Cash authority first:** an authenticated pre-cash prepare operation must
  persist a stable checkout/request ID, authoritative quote/basket
  fingerprint, exact tender/amount and installation/outlet/staff/device/
  shift binding. The payment must consume that exact prepared intent under
  the same locks used by idempotency and drawer closure. Keep unresolved cash
  held until exact settlement/receipt or an independently authorized
  no-cash disposition; status-only refusals are not proof. Use a separate
  validated generic-cart guard for this profile; retain the exact legacy
  0007 fixed-register contract in its own profile.
- **Ledger and drawer:** qualify a compatible strict ledger/posting fixture
  with one immutable row for each exact payment and source, independently
  verify payment/receipt/allocation/line/site/shift joins, and preserve the
  existing hold/count-basis/witness/retirement semantics or an independently
  reviewed equivalent. Add only a narrowly gated drawer
  read/count/movement/proposal/witness/report surface, not the whole legacy
  CashController. Apply migration-owner, source/ACL/trigger pins and profile
  mismatch tests. A count uses an immutable observed revision and event ID
  and the same settlement/hold authority; no alternate path to close or
  bypass a hold. A manager's count and independent current owner witness
  are distinct, with revocation, scope and concurrency checks.
- **Acceptance:** on a fresh disposable candidate with the above authority,
  reproduce exactly the 3-sale RM237.50 day. Assert the strict ledger's
  three counter entries and exact joins, expected/actual count and one
  immutable audit record; lose a real count reply and replay the same
  event; race different event IDs/count and actual concurrent settlement
  with database barriers; reject stale observation, altered amount, wrong
  actor/outlet/device and revoked authority with full row/sequence
  fingerprints. Separately test both +1 and -1 sen mismatch with durable
  hold, denial of new openings or cash while held, and current independent
  witness resolution with immutable original basis. Require fixture/profile
  default-off and refusal when required objects/pins are absent. Only after
  separate approval may independently witnessed physical cash, print custody,
  external retained-media restore and the actual enrolled signed device
  qualify the pilot.

No part of this document authorizes a migration, spending, deployment, real
cash, or a synthetic proof being promoted into a live approval.
