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

## B0: independently selected, still read-only verified-expiry carrier

B0 is a new opt-in `TAUKEI_STRICT_CATALOG_CASH=enabled` on top of the exact
Stage A test profile. It neither enables cash nor modifies the independently
reviewed A overlay. The process mounts a separate read-only
`StrictCatalogCashController` and health; the same two GET paths and public
response shapes are retained. Every mutation is still absent. No client
expiry input is accepted. In particular the raw bearer is not re-parsed
in a controller and is not sent to SQL.

The existing AuthService verifies HS256 using its timing-safe signature
check, exact claim validation and existing expiry policy. Only for B0 it
records the *verified* epoch expiry on a private WeakMap keyed by the exact
authenticated bearer principal object. The existing guard forwards that
object unchanged. A clone, absent carrier, cookie/nonbearer principal or
malformed/expired value has no strict authority. The getter is read-only,
the carrier adds no public field, and the original token, claims, issuance,
cookie, role and authorization policy are unchanged. The new controller
passes a bounded integer epoch second as a separate SQL parameter; it is
never taken from headers (other than the already authenticated bearer),
query/body, or an unverified decode. The database runtime is the trusted
API-verification boundary, not a defended compromised-runtime scenario.

The private B0 test fixture installs only a separate immutable
`strict_cash` marker after the real Stage A enrollments and after stopping
the earlier API. It keeps the exact A marker/mappings, manifest and source
unchanged. B0 metadata manifest SHA256
`88446d0fbda48ad25412d5f1a06b49a48403b6155c8949cc284bd1f37aea8914`
is derived from the reviewed DDL in PostgreSQL 18.7. Its public readiness
and command functions and private digest helper are pinned in addition to
all prior A and existing helper pins; readiness calls the pinned owner-only
A helper because B0 is also empty and read-only. A future monetary fixture
cannot reuse the A empty-state predicate. Both readiness helpers are pure
nonlocking metadata/row reads. B0 revokes the two A runtime RPC grants and
grants only its own narrow pair; the three pre-existing read/authority
functions remain permitted. Exact five SECURITY DEFINER runtime functions
are independently checked. No legacy grant is restored. A/no flag against B0
and B0 against A/no fixture fail readiness rather than falling back.

SQL checks actual `clock_timestamp()` before the read and again after the
owner-only A authorization/device row-lock waits, returning 401 on crossed
expiry. Invalid/null/range errors are fail-closed. The bounded private real
TLS test deliberately holds a current frozen device row, records an actual
`pg_blocking_pids` waiter while its valid signed short-lived token has not
expired, waits until the actual database clock crosses that exact epoch,
then releases; the read returns 401 and all table and sequence states
remain identical. Readiness itself completes while the row is locked.
The separate longer-timeout test client is loopback-only and scratch
credential-only; it is not a change to the established request helper.
Tests also cover unit verified-carrier provenance, malformed signature/
claims, legacy and Stage A shape, full B0 profile/config/ACL poison and
inverse-mismatch cases, mapped role/peer/revocation/rotation, and mutation
404s. Run `bash tests/bakaris-strict-cash-authority.sh` and
`node --test tests/strict-catalog-cash.test.mjs` after `pnpm build`, plus
the Stage A and original baseline tests.

### Additional mandatory B1/B2 gates (not implemented)

- Classify exact historical replay versus new transition **before inserting
  any mutation authority/permit**; exact replay/lookup never creates an
  authorization record, reopens authority or writes. A new operation may
  have a private current-transaction uncompleted permit after trusted expiry
  and scope/quote checks, distinct from a deferred terminal decision or
  ledger outcome. Pin precise op, scope and stable request/intent IDs,
  checkout ID/idempotency key = rid, both strict quote digest and existing
  helper checkout fingerprint. No GUC, temporary ambient authority or
  client-supplied expiry. Keep pure current actionability separate from
  immutable replay evidence. Expired prepared obligations remain held.
- Re-authenticate current scope and check **actual** signed expiration and
  actual quote expiration after relevant waits and immediately before new
  writes or an authoritative decision. Verify again at the terminal/deferred
  decision; expiry at decision rejects and rolls back. This is an
  authenticated decision-before-expiry boundary, not a claim that a
  PostgreSQL WAL/storage flush has a particular wall-clock completion time.
  Later lookup with renewed and matching authority is not permission to
  collect cash again.
- Pin exact guard/constraint-trigger definitions, owner and execution
  context including whether owner-owned SECURITY DEFINER is required for
  narrow deferred validation under the runtime role, its fixed search path
  and absence of runtime EXECUTE grants. Exercise the actual runtime
  transaction COMMIT with deferred guards, including intentionally
  unposted/partial outcomes and rollback; owner-only inline assertions do
  not substitute for a runtime COMMIT test. Preserve existing 0003
  scope-population trigger order or use authoritative persisted AFTER joins.
  Verify every checkout/order/line/payment/allocation/receipt/ledger/
  disposition row and exact single inert outbox/print pair, not only
  expected totals; no worker/dispatch processing.
- Use the separate bounded loopback TLS waiter for both real token expiry
  barriers and a real five-minute authoritative quote expiration scenario;
  let the actual test quote expire naturally. Do not override clocks or
  edit immutable expiration. Test same-amount *different cart*/line/sibling
  swaps, altered tender/change, cross-intent/request/checkout and legacy
  path collisions, missing/extra joins, real blocked-PID opposing writers,
  exact prepared/terminal lost replies and rollback. Full public/private
  row and sequence fingerprints; ordinary refusals/replay no gaps;
  nontransactional order/receipt gaps only where demonstrated allocation
  rolled back. Crash-forward sequence evidence is a separate qualification.
- Preserve the exact old 0007/0013 fixed-register behavior and independent
  controls. Historical populated-ledger join cardinality/anti-joins and
  role settings belong the separately restored clone qualification
  (Bakaris owner, PostgreSQL 18.7 adjudication only), not this disposable
  read-only or future B1/B2 lane. Independent fixture ownership, gate
  containment, leaderless groups and failed-stop quarantine are explicit
  cleanup/restore (R4) gates; no stronger failure evidence inferred here.
- C separately requires actual blocked-PID settle/count both orderings,
  pending-intent close refusal, immutable count basis and ±1 variance hold,
  distinct current witness/device with revocation-first vs operation-first,
  full nonmutation fingerprints and exact closed outcome. C is not approved
  or implemented by B0, B1 or B2. No dynamic witness reassignment,
  compromised-runtime, physical cash/print, restore or deployment claim.

B0 requires separate exact-source/log review before any B1/B2 change.

## B1 — typed opening, authoritative quote, immutable prepare

B1 is a separate default-off **disposable synthetic-only** profile:
`TAUKEI_STRICT_CATALOG_PREPARE=enabled` requires the exact A+B0 flags and
three frozen, separately enrolled role/device pairs. Install its exact
`tests/bakaris-strict-prepare-authority.sql` overlay only on the clean
B0 rehearsal database after stopping the API. It adds an immutable stage
marker, private schema and five-function runtime allowlist (three original
health/auth functions plus the new ready/command pair); the previous A/B0
RPC grants are revoked. No old migration or helper changes. An inverse
marker/flag or source/ACL/trigger/schema digest mismatch fails readiness.
B1's own pure readiness evaluates the prior structural/mapping predicates
and exact historical joins, not the A/B0 empty-state helper or current
token/quote expiry. Current revoked or rotated authority is denied in the
operation; existing audit evidence and health are preserved.

Only these routes are mounted, under the existing authenticated `/catalog`
prefix (no-store; actual mTLS, current bearer and frozen mapped device):

- GET catalog, strict/scope and cashier opening/scope.
- POST opening, opening/lookup and opening/reconcile: original exact
  typed expectedScope, intentId, shiftId and integer openingSen. Existing
  immutable COMMITTED/FENCED_NO_OPENING record is authoritative. A previous
  fence makes POST opening conflict; lookup/reconcile returns the exact fence.
  A committed opening is historical evidence, not permission to accept cash.
  No legacy opening, settlement or close routes.
- POST strict/quote: requestId, shiftId, ordered items and five-field
  expectedScope. Only the pinned owner-only station quote helper calculates
  the exact server snapshot. Preserve the source cart, ordered line and
  modifier identities, quantities, MYR amounts and real five-minute expiry
  in immutable companion evidence; strict quote digest includes scope, ID,
  shift, cart and server snapshot. Existing replay never recalculates it.
- POST strict/prepare and strict/lookup: intentId, requestId, shiftId,
  quoteFingerprint, totalSen, tenderedSen, changeSen and expectedScope.
  Require the exact existing authoritative committed opening and frozen quote,
  current matching identity, valid shift, unchanged quote hash and integer
  tender/change arithmetic. The stored ordered helper basket, expected lines
  and distinct helper checkout fingerprint bind a possible **future** exact
  settlement to the original request ID; no sales helper is invoked here.
  Exactly one immutable PREPARED intent ever per B1 outlet. No release,
  automatic reprice, no-cash or rebind, even when its quote expires.
  Every preparation/history response says `cashAcceptanceAvailable:false`
  and `settlementAvailable:false`. An expired prepared record remains held
  and readable under current matching authority (scope/generation unchanged);
  a new unprepared expired quote is refused. Absence is incomplete evidence,
  not an irreversible no-prepare decision. Current quote/shift/hold status
  is separate from the frozen evidence. B2 must separately review any change
  to the B1 one-ever invariant permitting multiple completed histories.

Canonical identities share a cross-operation registry, including opening
intent and shift even when fenced, quote request and preparation intent.
A site-constant advisory gate serializes absent rows and competing writers;
the original helper keys are acquired before current SQL auth locks. The
verified B0 bearer expiration is checked using actual `clock_timestamp()`
after waits and before new writes; no client expiry or clock override.
Exact already-recorded operations classify before creating any permit and
perform no business writes. For a new transition, a private xid8 permit
and distinct terminal bind exact scope/body/expiry. New inserts into each
allowed table require a current uncompleted matching permit. Existing
opening decisions, shifts, station quotes and B1 evidence are append-only
in this profile. Owner-owned, fixed-search-path deferred constraint
triggers check precise terminal cardinality/anti-joins and actual expiry
at the real COMMIT decision. Incomplete permits fail even under runtime
COMMIT. This is decision-before-expiry, not a wall-clock WAL flush claim.
All sales, payment, allocations, receipts, legacy intents, outbox, print,
worker, drawer, count, release, witness and settlement state stay empty;
there is no cash acceptance UI or API.

Run after build: `node --test tests/strict-catalog-prepare.test.mjs` and
`bash tests/bakaris-strict-prepare-authority.sh`, as well as previous A/B0,
opening profile and compatibility rehearsals. The B1 fixture uses actual
private PG18.7/mTLS, real blocked-PID ordering and runtime COMMIT, natural
quote expiry with and without a hold, real short-lived signed bearer,
revocation/rotation and exact changed/unchanged row fingerprints. The
ordinary sequence oracle includes actual CACHE=1, last_value and is_called;
no allocation helper is reached in B1. No privileged configuration edits
or clock override qualify a result. Retained fixture failure is a blocker
to investigate, not an instruction to delete another cluster. B2 atomic
ledger settlement and C witnessed reconciliation remain separate approvals;
none of this is a live, physical, signing, publication or restore claim.

## B2a — fresh sibling active-claim authority, still no settlement

B2a is a separate **disposable synthetic pre-settlement** flag
`TAUKEI_STRICT_CATALOG_SETTLEMENT=enabled`. The name does not authorize
settlement. It requires the exact A+B0 flag set and frozen host/installation/
device mapping; the B1 flag and B1 schema/functions must be absent. Apply
`tests/bakaris-strict-settlement-authority.sql` only on a new clean enrolled
B0 fixture after stopping that API. Never apply to an existing B1 database,
even with no intents. B1's one-ever constraint, immutable records, guards,
readiness and source remain unchanged; no migration or rewrite of B1.
A populated B1 synthetic fixture is independently checked intact after the
rejected B2a cutover.

B2a mounts only the same narrow authenticated typed opening, catalog,
strict quote, prepare and lookup routes. Both cash-acceptance and settlement
permission flags remain false, with no synthetic eligibility claim. It
has no settle route, ledger, paid outcome, or active-claim release operation.
The new private `strict_settle` overlay has an independent B2a marker,
pinned metadata, helper dependencies, guard definitions and exactly five
runtime SECURITY DEFINER functions (three base functions plus the B2a
ready/command pair; A/B0 procedure grants remain revoked). Unapproved flag/
marker/metadata/owner/ACL/trigger drift fails readiness; no fallback.
Readiness is pure MVCC checks, historical evidence rather than active
staff/quote expiry. Pre-overlay and B2a marker refuse any legacy durable
retirement tombstone, old cash/finance/kitchen/print/manager or worker
state, and no price or print device authority.

A site-constant advisory gate plus the legacy request/checkout keys in
fixed order serializes new typed operations; potential mutations take the
retirement table SHARE lock and recheck empty state before new permits.
The verified B0 bearer expiry, exact current scope and independently bound
merchant, actual quote times and immutable ordered source remain required
after waits. B2a's strict quote digest has a separate domain from B1 and
from the unchanged legacy helper checkout fingerprint. Immutable intents
and a separate `active_claims` primary key (site/outlet) reserve one
unresolved intent. Insert the exact claim from the inserted immutable
prepare row in the same tx. Its actual NEW key/transaction/scope must
match the current PREPARE permit and real intent, not a client assertion;
deferred real COMMIT validates exact per-transition cardinality and the
global prepared-intent/claim bijection. Claims never update or delete in
B2a, including expired preparations. Exact replay/lookup is permit-free.
No ledger or financial rows exist in this profile and no active claim is
ever terminally released.

Run `tests/bakaris-strict-settlement-authority.sh` on a private, disposable
PG18.7 cluster with real synthetic TLS, plus its `retired-before`,
`retired-after`, `prepare-expiry`, and `b1-marker` modes. These are
separate scratch fixtures. Run the original B1 and earlier guard/profile
regressions without modifying those fixtures. Sequence equality uses both
actual CACHE=1 and last_value/is_called; no sequence allocations are
permitted by B2a. Missing-claim-with-complete-terminal and actual NEW
claim mismatch must fail integrity without writing; an otherwise matching
second unresolved claim must fail the outlet primary key; first mTLS prepare
and complete runtime PREPARE deferred COMMIT both deny when the genuine
verified bearer expires behind the respective real decision boundary.

### B2b mandatory amendments (design/validation only; not implemented here)

- Independent post-sale join: persisted `order_items.unit_base_price_sen`
  excludes modifiers, whereas raw receipt response `unitPriceSen`
  includes selected modifier prices. Raw receipt response does not
  include receipt_number or payment_id: verify both against the exact
  persisted receipt/payment joins, not fabricated or extra DTO fields.
  Outbox payload createdAt is canonical UTC milliseconds from the
  persisted microsecond sale time; validate the known exact representation,
  not incorrectly equate unrounded instants. Original 0014 route trigger
  produces exactly one destination-pinned kitchen revision-0 placeholder
  (NULL event_id/stage/event_payload); pending outbox and unclaimed print
  pair are inert, never publish/process/dispatch. Pin exact old helper/
  scope-fill/guard definitions and order, every new explicit row association,
  actual NEW/OLD/current permit checkout pending→paid and claim insert/
  delete marks, no legacy helper bypass. Owner-only unposted failure,
  complete ledger+terminal but retained claim XOR, missing ledger,
  extra mark/incorrect association and actual successful runtime COMMIT
  must be discriminating separate deferred-validation cases without
  disabled triggers.
- Re-price and compare exactly under selected product, modifier,
  product-modifier membership and outlet-product row locks before any
  allocating helper call. Same-total live menu-change while active hold
  is a separate fixture/control case, no reprice/rebind/release. Historical
  immutable ledger validation does not consult today's menu, authentication
  or quote expiry; current authorized receipt lookup becomes unavailable
  if old scope revoked/rotated, with structural health ready. Actual
  committed historical replay after real quote expiry and changed current
  menu, including while a later hold exists, must return exact prior
  receipt with no permit/sequence changes.
- Pin both accounting sequence owner, default target, type, start,
  increment, min/max, cycle, CACHE=1 and absence of runtime usage/update
  grants; live last_value/is_called separate. First aborted allocation
  can change is_called only, so prove actual observed allocation and
  separate ordinary pre-helper refusal/replay equality, no inferred
  crash-forward or independent restore. Late settlement bearer or quote
  expiry and COMMIT must roll back every durable posting/ledger/release.
  Multiple immutable histories and one unresolved claim, exact old
  receipt replay while a later hold exists, plus both actual blocked-PID
  commit/rollback orderings are required before B2b acceptance.
- Historical populated ledger anti-joins/role restoration on independent
  PG18.7 clone, process ownership/leaderless cleanup and failed-stop
  quarantine, crash-forward/independent restore, C witnessed count/
  pending-intent close/no-cash release, physical equipment and production
  authorization remain separate held gates.

## B2b: fresh sibling synthetic atomic posting

This is **not an upgrade of B1 or B2a**. The only new opt-in is
`TAUKEI_STRICT_CATALOG_POSTING=enabled` with the exact Stage A+B0 test
profile, both B1/B2a flags absent (including empty values), and their
schemas/commands absent. The fixture is freshly enrolled, stopped B0 on
the private disposable cluster; its cutover refuses prior business data
or retirement history. The marker `opening-quote-prepare-post-b2b-v1`
and schema `strict_post` are independent. No old migration, helper,
fixture bytes or authority are rewritten. Production, guest, worker,
legacy cash, drawer, witness, release, print-claim and dispatch routes
remain unavailable here. Only the former typed strict routes plus
`POST /api/v1/catalog/strict/settle` are mounted. This accepts exactly
the same frozen body as prepare (intent, request, shift, quote digest,
integer total/tender/change, expected authenticated scope), never a
client-supplied token expiry or receipt/payment identifier.

The current mapped bearer and real mTLS peer determine the server
installation/outlet/staff/session/device and merchant. The fixed outlet
gate and ordered original request/checkout locks serialize both fresh
and competing operations. Retirement is checked while holding the
relation SHARE lock. For a new settle, exact PREPARE and active claim
must already exist. Before a permit or allocation, lock the existing
selected product, outlet membership, modifier and product/modifier
association rows in deterministic order. Compare the entire ordered
selected snapshot including name, category, base, modifier identities/
prices, quantity and bigint totals; equal total does not permit a changed
cart. Missing selected rows deny; this static fixture is not an
absent-range lock proof for arbitrary external catalog writers. Recheck
current authenticated context and real clock after waits, before writes,
after the unchanged owner-private practice helper, and on deferred
runtime COMMIT. The trusted runtime boundary is not a defense against a
compromised owner or DB runtime connection.

Only exact matching active prepare can invoke the original practice
helper once, with checkout and idempotency key equal to request ID.
Its fingerprint is distinct from the immutable strict quote digest.
Current synthetic-attempt eligibility is conditional, never permission
to accept cash or a guarantee that a later call succeeds. Both
cashAcceptanceAvailable and settlementAvailable are always false.
Expiry or changed menu holds the preparation; no automatic repricing,
release, no-cash outcome, migration or rebinding. Exact prepare, lookup
or settle after COMMITTED reads the original immutable receipt directly,
with no permit/helper/allocation or contemporary menu/quote check.
Current authentication and exact original scope remain required; a
later different hold cannot change prior committed history.

The permit binds the current transaction, scope, frozen body, real
verified bearer expiration and quote expiry. Ledger binds the original
PREPARE transaction separately from the SETTLE transaction and all
persisted finance identities, amount, two fingerprints, receipt and
actual order/payment/receipt/event associations. Only the exact current
claim can be deleted after the immutable posting in the same transaction.
Historical PREPARE validates the original actual claim-insert mark, not
the continued presence of the claim. Every prepared intent is exactly
one unresolved claim XOR a complete committed ledger. Per-row guards
are after the original scope-fill/legacy guards; the actual order
AFTER mark precedes the unchanged route trigger. Actual OLD+NEW checkout
pending-to-paid, actual OLD claim deletion with its original prepare
transaction, ordered line identities, and all financial/ledger/print
row marks are checked as exact sets. Deferred constraints under the
actual runtime role independently reject missing terminal, missing
ledger, retained claim XOR or incorrect marks/associations. No disabling
triggers. All durable state rolls back together; the original claim
remains held if the transaction fails.

The separate relational oracle checks exact joins, cardinality and
anti-joins. Stored base unit price excludes modifiers; raw unitPrice
includes them. Raw receipt omits payment ID and receipt number; obtain
those from independent persisted joins. Outbox is pending with one
canonical millisecond UTC order.updated rev1 event, not dispatched.
There is one unclaimed print pair and exactly one scoped inert kitchen
revision-0 placeholder with NULL event/stage/payload. Neither represents
a physical output or downstream worker acceptance. Health verifies
historical structure and pinned grants, exact function/trigger metadata
and both accounting sequences (owner/default target/type/start/
increment/min/max/cycle/CACHE=1). Last value/is_called are separate
observations; normal refusals and replay change neither. Allocations
from actual rolled-back helper transactions may survive nontransactionally;
each such gap must be observed during the transaction and compared
after rollback, including first is_called-only. No inferred crash
allocation or reset. WAL settings are observed in the disposable
writer (synchronous_commit, fsync, full_page_writes); a deliberately
lost response after logical COMMIT is not a crash/power-loss proof or a
claim about storage flush timing. Physical dispatch, independent restore,
historical populated ledger upgrade, process-containment qualification,
C witnessed drawer/reconciliation/no-cash and production remain separate.

`tests/bakaris-strict-posting-authority.sh` creates an isolated PG18
cluster and scrubbed real mTLS API and verifies the fresh sibling.
Default full mode exercises three independent synthetic postings,
first committed response deliberately dropped, exact historical replay,
actual blocked-PID commit/rollback orderings and later hold. Separate
modes isolate complete runtime COMMIT failures, actual internal
selected-row and natural quote/bearer expiration boundaries, revocation
and rotation ordering, operation-first selected-menu lock, previous
populated B1/B2a marker refusal and legacy tombstones. Test-only fixtures
use real clock and deliberately record no live cash or physical proof.

### B2b canonical session serialization

All B2b-only functions pin `TimeZone=UTC` and
`DateStyle=ISO, YMD`, alongside the already pinned search path. This
covers the public dispatcher and readiness, historical ledger/mark
reconstruction, actual OLD/NEW mark and checkout comparison, and the
deferred COMMIT guard. The original helper inherits the dispatcher
settings; its source and all earlier profiles remain untouched. A
public function's settings are restored on return, so its pin alone
does not establish the deferred constraint's serialization. Private
functions have independent pins in the metadata digest; public
ready/command settings also have explicit exact metadata checks in
both guarded API readiness and the private database's runtime gate.
An altered or absent canonical setting fails closed.

The `canonical` disposable mode explicitly posts under UTC/ISO YMD,
then uses separate actual current runtime connections with
Asia/Kuala_Lumpur and SQL, DMY, recording their settings before/after
each RPC and after COMMIT. Historical prepare, lookup and settle
must return identical JSON bytes, readiness true and no row or
sequence changes. Actual new quote, prepare and settlement under
the alternate caller settings must retain canonical UTC timestamps
and ISO business date, commit successfully through the deferred guard,
and replay exactly from either session. Reversible private mark and
public dispatcher/readiness setting drift must refuse readiness,
including the raw runtime gate; restoration must change no business
rows or accounting sequences. No global or production settings change.

## C01: authoritative provisional whole-shift basis, read only

C01 adds **one drawer read only**. It is not a count, balance approval,
variance resolution, witness, shift closure, recount, movement,
no-cash declaration, release, daily report or production cash
authority. Those require separate reviewed stages. This test profile
retains the exact already-qualified B2br synthetic posting operations
solely for producing disposable observations.

The default-off flag `TAUKEI_STRICT_CATALOG_DRAWER_READ=enabled`
requires the existing exact A+B0 private synthetic profile; B1, B2a
and POSTING flags (including empty values) are absent. Start with a
new, freshly enrolled, stopped fixture: install unchanged B2br and
verify its exact private contract and public routines/grants. All
nine business tables in strict_post (permits, terminals, identities,
openings, quotes, intents, active_claims, ledger, write_marks) and
public business history must be empty. No installation of the C01
overlay on populated B2br history or existing C marker. Create only
the immutable `strict_drawer_read` marker
`whole-shift-basis-read-c01-v1` and new private/public functions.
No B2br source, protected table, constraint or trigger is changed.

Within that fresh fixture revoke runtime EXECUTE on the old B2br
ready/command pair while preserving them as exact owner-private
functions. Runtime gets exactly the base three plus the new C01
ready/command definer pair. The C01 wrapper explicitly whitelists and
delegates the prior B2br operations without exposing the old raw grant.
C01 needs the exact old B2br source/proconfig/metadata and the new
marker/hash/grants; old profiles must reject the presence of the C01
marker and cannot use the revoked old grants. An absent marker,
unexpected grant or metadata change fails closed. All new functions
fix canonical UTC/ISO YMD. No production, guest, worker, old drawer,
legacy cash or added mutation controller is enabled.

Exactly `POST /api/v1/catalog/strict/drawer/read` accepts
`{shiftId,expectedScope}`, no query options. Only a current mapped
manager or owner (authenticated bearer plus the distinct enrolled
mTLS device) from the same server-derived site, outlet, merchant and
current staff generation may read the original cashier's shift.
The exact typed COMMITTED opening and shift must match; lookup never
guesses a site, shift alias or missing evidence. Auth and real
verified expiry are checked after waits and immediately before
return. A historical basis can remain structurally healthy when a
particular manager loses present access.

C01 explicitly uses READ COMMITTED before its first guarded-query
readiness statement; other profiles retain their existing behavior.
The raw C01 command denies unsupported isolation levels. The
volatile drawer read takes the same B2br outlet advisory gate before
current auth and shift locks, checks readiness again after waiting,
and reads the newly visible committed state. The read itself creates
no permit, terminal, business row or allocation. Under an otherwise
default-REPEATABLE-READ application connection, a waiting read must
see the settlement decision that actually committed before its gate
became available, not a stale pre-gate snapshot.

The basis is the **whole shift**, not a KL business-date report.
Each original immutable ledger row and its exact scope and receipt
identity, cash payment, allocation, order/items, checkout, request
and practice receipt association are retained in stable canonical
order, using actual persisted rows. B2br exact guards, historical
ledger invariants and inert kitchen/outbox/print assertions remain
required. Independent money joins, cardinality and anti-joins reject
partial or orphaned sets. Opening float plus actual settled cash
sales is expected drawer cash; movement is explicitly zero because
C01 has no movement authority, and tender less change must equal
the cash sale. Money aggregation uses checked integer sen, not a
date-filtered sales total. The canonical basis includes exact
observed ledger cardinality; its SHA256 is domain separated and
bound to actual identities and evidence, not just count or amount.
`observedRevision` returns the basis cardinality and digest, not a
sequence or persisted count. While an active claim remains unresolved
the returned known-money basis is incomplete; even an otherwise
complete basis is provisional, never evidence that cash was counted.
Count, witness, closure, cash acceptance and settlement availability
are always false on this drawer read.

The disposable C01 harness verifies an actual B2br-generated whole
shift (RM200 opening plus RM13, RM13, RM11.50 = RM237.50 expected),
exact independent arrays/digest, equal-total distinct receipt
identities, real blocked-PID settlement/read commit and rollback
order, read-first blocking a new settlement, current actor/device and
signed expiry after waiting, unsupported raw isolation and actual
node-pg alternate default isolation, canonical session bytes, and
exact full row/sequence fingerprints. Previously populated B2br
fixtures refuse C01 overlay rather than being converted. A fresh
fixture may still have historical receipt replay through the narrow
prior op whitelist. No physical output, witnessed intervention,
cash count, variance threshold, settlement of unresolved intent,
or actual shift closure is established here.

### C02 — disposable immutable drawer count (not closure)

The distinct default-off `TAUKEI_STRICT_CATALOG_DRAWER_COUNT=enabled`
profile requires the exact Stage A/B0 test flags, fixed loopback synthetic
site, and a **new pristine stopped C01 fixture**. Never install it on an
existing populated fixture. The reviewed C01 and B2br SQL and historical
profiles are unchanged. C02 removes the old C01 runtime RPC grants in
this fresh fixture and pins those functions as owner-private. It uses
the unchanged private C01 basis and owner-private B2br dispatcher, not
the old C01 RPC whose readiness requires its original runtime grants.

Only two additional routes are exposed: `POST /catalog/strict/drawer/count`
and `POST /catalog/strict/drawer/count/lookup`. The exact request is
`{countId, shiftId, countedSen, observedRevision, expectedScope}`.
The ID is a canonical lowercase UUID; count is integer sen 0..2147483647;
the revision is the C01 schema version, ledger cardinality and canonical
SHA256 basis. No client expected amount, difference, actor override,
expiry or reason. Only the currently authenticated mapped **manager**
with the exact original scope may submit or recover a count. The mapped
owner remains an observer; neither actor has witness acceptance.

The global outlet gate serializes all candidate count and synthetic
posting transitions. A fresh RC statement after the wait rechecks the
server identity, signed bearer expiry, mapped device and immutable
whole-shift basis. Active prepared intent, changed revision, cross-kind
ID or unexpected state refuses before any count permit or terminal.
Count is a single guarded transaction with one immutable permit and
one immutable terminal, including full basis, prior exact B2br
append-only permit-set digest, verified original scope, amount and
server decision time. Deferred guards independently check the exact
association, complete state, unchanged financial basis, absence of
any competing posting and current auth/expiry before actual COMMIT.
No new sequence allocation. Exact retry/lookup returns stored receipt
after matching current authority; a missing response or lookup refusal
does not prove absence. Historical validation does not require old
sessions to remain live.

Expected cash uses immutable opening plus exact joined settled cash.
Variance is counted minus expected. Zero records
`BALANCED_PENDING_WITNESS`, any nonzero amount (including ±1 sen)
records `VARIANCE_HOLD`. Both are permanent synthetic drawer holds in
this increment, retain the open shift, and prevent new opening, fencing,
quote, prepare or settlement. Previously committed sale receipt replay
remains byte-exact historical evidence, not current actionability.
Current drawer read exposes the hold and disables further count attempts;
dynamic quote and opening-scope eligibility explicitly reflect the hold.
Witness, count correction, closure, release, movements, report,
physical cash and production remain unavailable. This protects the
tested API/runtime role; a trusted database owner is outside the
security boundary, including deliberately regranted private functions.
Logical commit/lost response is not a host-loss or storage durability proof.

### C03 — disposable balanced count witness evidence (not closure)

This test-only profile is a separate opt-in
`TAUKEI_STRICT_CATALOG_DRAWER_WITNESS=enabled` with exact A/B0 flags,
fixed loopback synthetic installation and three independently mapped
test identities. The harness constructs a fresh private C02 fixture
from scratch, uses the unchanged authorized API to create an actual
synthetic day and one immutable count, verifies the private data
directory and stops the C02 server before installing C03. This controlled
scratch construction is the fresh-provenance evidence; matching SQL
shape/digests alone cannot prove arbitrary old data came from it.
No generic populated migration or privileged-owner authenticity claim.
C02/B2br source and old profiles remain unchanged. C03 seals the old
runtime dispatcher grants; the older C02 guards depend on their own
previous grants and are not bypassed. No new C02 count or posting route
is mounted. Exact existing opening, paid-intent and count **lookups**
are available only through their old matching current scope and
historical contract. The C03 API has one new state transition,
`POST /catalog/strict/drawer/witness`, and an exact recovery lookup.

The owner view exposes immutable count/basis evidence, actual count ID,
shift, expected and counted sen, variance, observed revision, frozen
prior B2br permit-set digest, and server-computed proposal SHA256 over
the exact canonical C02 count and permit rows. The typed witness request
is exactly `{witnessId,countId,shiftId,observedRevision,
countProposalFingerprint,priorPermitSetDigest,expectedScope}`. The
witness ID and count ID are distinct canonical UUIDs. The server never
accepts client amounts, role or expiry as authority.

Only a balanced count may receive `BALANCED_WITNESSED`. A current
owner with verified bearer expiry and the matching enrolled TLS peer
must be a different mapped staff identity **and device** from the
original count manager and historical cashier. Under the same outlet
gate the manager's recorded role, staff generation, membership and
mapped non-revoked enrolled device must still be current, locked and
checked again at the actual deferred commit decision. This does not
replay or fabricate a manager bearer, and a naturally expired old
bearer alone does not invalidate an otherwise-current mapping. It is
synthetic actor continuity, not evidence of a real human's attendance
or a dynamically reassigned witness. Known manager authorization
denials leave the held current state visible with witness eligibility
false. Unexpected database errors fail closed.

One new immutable permit and attestation terminal are tied to the
actual transaction, verified owner scope/expiry, frozen count
proposal/revision/prior permit set and distinct cashier/manager
scopes; insert and deferred guards enforce exact integrity. A new
witness cannot rewrite any prior row or allocate a sequence. No
additional witness is accepted. Historical exact lookup/replay
requires the original witness's current matching owner scope and
returns the stored canonical receipt, not fresh actionability;
subsequent manager revocation cannot erase accepted history. Current
owner rotation/revocation or peer mismatch does not rebind it.
Historical readiness does not require former authorization to stay
live.

Nonzero variance remains untouched. The shift remains open, the count
and drawer stay held, and all new posting, count, closure, release,
variance resolution, movements, no-cash and reports remain disabled.
No physical witness, actual operation, power-loss/restore or
persistent/production qualification is implied. A trusted privileged
database owner and compromised runtime remain outside this boundary.
