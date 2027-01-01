# Dedicated strict catalog, Stage A (read only)

**Local synthetic qualification only. This is not a payment or drawer
authority yet.** All financial operations, typed/legacy opening, quote and
prepare, settlement, count, release, witness, printing, worker and legacy cash
mutations are deliberately unavailable in Stage A.

## Exact profile and provision boundary

The default-off `TAUKEI_STRICT_CATALOG=enabled` profile requires exact
`NODE_ENV=test`, `TAUKEI_SYNTHETIC_INTEGRATED=enabled`,
`TAUKEI_STAFF_CATALOG=enabled`, `TAUKEI_CASH_LAB=synthetic`,
`TAUKEI_OPENING_EVIDENCE=enabled`, installation `bakaris-synthetic`, host
`pos.bakaris-synthetic.test`, loopback API, real mTLS with three distinct
canonical certificate fingerprints, and no old drawer/strict/table-lab,
synthetic close, owner-prices or clock-override flags. Guest and worker reject
this selection. The server mounts only health, `GET /api/v1/catalog` and
`GET /api/v1/catalog/strict/scope`. No POST route is mounted. The strict scope
returns the current server-derived installation, outlet, staff, session
version, verified TLS fingerprint and role; no credentials.

The test fixture performs baseline enrollment through real TLS, under the
existing owner authority, for three separately authorized certificates;
then stops the baseline API before installing the strict overlay. The
overlay requires an empty monetary, opening and quote state in the exact
disposable site. Its marker and actor/device role mapping are frozen by
immutable statement triggers, with explicit unique keys and foreign keys.
No runtime mapping edit or provisioning/reassignment endpoint exists. This is
not certification of a production enrollment or witness assignment procedure.
Current role, staff generation and enrollment revocation are rechecked by
the dispatcher. An admin can revoke a device or rotate a staff session;
the frozen mapping is not rewritten. A database owner able to alter schema
or controls is inside the trust boundary, not a defended adversary.

The strict readiness branch uses the same existing readiness protections and
helper source pins, but narrows effective runtime SECURITY DEFINER grants to:
`api_authorize_bearer`, `api_installation_ready`, `synthetic_site_ready`,
`strict_catalog_command`, and `strict_catalog_ready`. The raw legacy cash,
station, practice, checkout, reports, session, kitchen and worker functions
are not executable in this profile. Original functions and migrations,
including 0007/0013 legacy register protections, are unchanged. The private
strict schema is not usable by runtime or PUBLIC; the two new public RPCs
have exact owner, language, security mode, volatility, search path, source
hash and ACL checks. Manifest digest
`ebc5139735469226d39d7d32078fb73ad86dd44893f5e878915bfe5f05fffa9c`
is derived from the reviewed fixture DDL on disposable PostgreSQL 18.7,
not learned from a candidate database at startup. It pins sorted relation,
column/default/type, constraint, index, trigger and private-function metadata.
The ready helper and digest/immutable trigger helpers have independent source
pins. Readiness also verifies the exact stored marker and certificate set,
absence of incompatible authorities and empty Stage A financial state. The
ready helper is a pure nonlocking catalog/row inspection, not an auth or
business operation. The authenticated read uses normal authorization/device
SHARE locks and no business writes. Requests use guardedQuery pre/post checks.

The strict flag with the old fixture fails readiness, and the strict marker
with the flag absent fails readiness; no fallback. The strict fixture is
separate from every existing ordinary/typed practice profile. This is not a
historical upgrade or migration path.

## Tests and evidence

From a frozen-install checkout, `pnpm build`, then:

```sh
node --test tests/strict-catalog-profile.test.mjs tests/production.test.mjs tests/synthetic-integrated.test.mjs tests/bakaris-synthetic-fixture.test.mjs
timeout -k 90 180 bash tests/bakaris-strict-authority.sh
timeout -k 90 180 bash tests/opening-profile-matrix.sh
timeout -k 90 180 env -i PATH="$PATH" HOME="$HOME" LC_ALL=C bash tests/opening-evidence.sh
```

The strict profile test uses private Unix-socket PostgreSQL, scrubbed
environment, ephemeral loopback HTTPS, disposable real enrollments, no
synthetic shift close and no persistent/other installation access. A real
holder updates a mapped device row but rolls back; health must return before
the holder is released. Direct runtime permission tests, wrong-role/peer,
host, bearer, revocation and stale-generation denials, mutation path 404s,
profile mismatches, extra legacy/PUBLIC grants, mapping schema privileges,
altered column/trigger/helper pins, pin-set mismatch and exact restored
state are tested. All public and private strict table rows and all sequence
states are fingerprinted; temporary fixtures are cleaned. No strict money
operation or simulated count is tested in Stage A.

## Mandatory independently reviewed Stage B amendment gates

**Not implemented here.** Before a new approved authority/mutation stage:

- Recheck the approved design and exact touched-file scope. Carry the
  server-verified JWT expiration as trusted immutable request context;
  reject expiry with the actual database/server clock *after every relevant
  lock wait* before any authority decision. No client-supplied expiry, clock
  override, mutable test-token workaround or old-token replay. If that
  requires an auth.service change, request separate scoped approval first.
- The fresh generic intent is not the fixed RM15 legacy cash intent.
  Preserve all old guard/migration semantics and prohibit direct helper
  execution. Pin both the strict quote digest (authoritative scope including
  generation, cart and immutable snapshot, exact amount/tender/change and
  real expiry) and the reviewed private settlement helper's canonical
  checkout-request fingerprint. Checkout ID and idempotency request key are
  the same stable request UUID (rid); an alternate intent/request is not a
  replay. Prior immutable evidence returned on recovery is distinct from
  current permission to take cash or initiate work. A lost response,
  expiration or revocation cannot erase or rebind a prepared obligation.
- Order the profile's fixed site/outlet gate before SQL authority row locks;
  re-authenticate expected scope, token validity and device after waits; all
  participating opening/prepare/payment/no-cash/count operations share
  consistent locking. Keep one unresolved intent/hold and no automatic
  abandonment. Implement only reviewed generic guards, without bypassing
  the legacy fixed register condition. Preserve existing scope-population
  trigger order or validate final scoped persisted rows explicitly.
- Atomically join exact checkout/order/lines/payment/receipt/allocation and
  immutable scheme-specific ledger + disposition. Exact joins and deferred
  commit guards must cover **all** financial/ledger rows, with no partial or
  duplicate completion even on rollback or direct legacy invocation. Verify
  core outbox and print-pair creation exactly once but leave them inert;
  worker, print dispatch, hardware and all processing stay disabled in this
  phase. Account for expected nontransactional sequence gaps only after a
  demonstrable allocation/rollback, never as payment or receipt authority.
- Use real expiry (no clock override/immutable edits), explicit real PG
  holder/waiter barriers with both winner orderings, live revocation/expiry
  and strict no-write fingerprints for all controls, financial rows and
  sequences. Separate current decision rights from historical receipts and
  keep unresolved/no-cash uncertainty held. A later strict count, variance
  proposal and separate current owner/device witness must bind immutable
  basis; no privileged witness reassignment or compromised-runtime claim.

Proceed only after the Stage A exact-source/log review and explicit next
stage authorization. No production, physical cash, signed hardware,
persistent database, deployment, push or live authority derives from this
document or test.
