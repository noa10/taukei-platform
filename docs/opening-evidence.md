# Synthetic opening intent evidence and atomic disposition

This is a disposable, synthetic-only prototype for authenticated opening intent
evidence, exact lookup, and atomic opening disposition. It is default-off and is
not a production opening workflow or a mobile recovery implementation.

## Gating

`TAUKEI_OPENING_EVIDENCE=enabled` only takes effect when all of the following are
true:

- `NODE_ENV=test`
- `TAUKEI_CASH_LAB=synthetic`
- `TAUKEI_STAFF_CATALOG=enabled`

Production preflight rejects `TAUKEI_OPENING_EVIDENCE` outside `NODE_ENV=test`,
including worker and guest preflight paths. The database table, trigger, and
operations are installed only by `tests/practice-cash-opening.sql` on a
disposable Central practice cluster; `tests/practice-cash.sql` remains the
baseline fixture without opening evidence. Readiness pins:

- the normalized `practice_cash` source digest;
- every required column's `NOT NULL` nullability via `pg_attribute.attnotnull`
  (with `committed_shift_id` pinned as the one nullable explicit column);
- every PK, UNIQUE, CHECK, and foreign-key constraint by name, type, validated
  status, and exact `pg_get_constraintdef` definition (including the
  canonical-shift CHECK and all five FK definitions);
- the live-shift partial unique index by exact `pg_get_indexdef` definition,
  including its `closed_at IS NULL` predicate;
- the immutable trigger by exact `pg_get_triggerdef` definition and flags;
- the immutable trigger function's owner, privileges, settings, and normalized
  source digest;
- the table/function ACLs and related readiness invariants.

Authenticated API requests run these readiness checks before executing a
catalog command, so an altered definition fails closed with `503`. These exact
definitions reflect the tested disposable PostgreSQL version; schema or
PostgreSQL formatting changes require updating the pinned readiness predicates.

## Opening scope read

`GET /api/v1/catalog/opening/scope` is a read-only, default-off scope read on the
same gated surface as the opening endpoints: bearer authentication, enrolled
mTLS, `TAUKEI_STAFF_CATALOG=enabled`, the synthetic practice cash profile and
active opening evidence (`TAUKEI_OPENING_EVIDENCE=enabled` in `NODE_ENV=test`).
Otherwise it fails closed with `404 DISABLED`. Responses carry
`Cache-Control: no-store`.

The route calls `practice_cash(..., 'opening-scope', '{}')`, which derives every
bound field from the current database authentication context after the ordinary
station/device checks: the staff row must be an active eligible cashier bound to
the installation outlet with the current session version, the mTLS fingerprint
must match an enrolled, non-revoked device for that outlet, and witness
exclusions apply. The response contains no bearer token, key, or session secret:

```json
{
  "schemaVersion": 1,
  "installationId": "central",
  "outletId": "outlet-central",
  "staffId": "clerk",
  "sessionVersion": 3,
  "deviceFingerprint": "AA:...:BB",
  "openingEvidenceEligible": true
}
```

`openingEvidenceEligible` means the caller is permitted to attempt or reconcile
opening evidence; it does not guarantee that a new shift can open, that no live
shift exists, or that an intent will commit. The scope branch takes no advisory
locks, performs no business writes, and does not read shifts or intents. Actual
opening and reconciliation still revalidate current authority (including session
rotation and device revocation) under their own locks before disposing an
intent. Invalid JSON arguments, wrong role, wrong site/outlet, witness devices,
revoked or unenrolled devices, and stale sessions are denied with `401
SESSION_REVOKED` or `403 STAFF_FORBIDDEN`.

## Opening authority and disposition

`practice_opening_intents` is the single opening authority; there is no second
status store. Each row is an immutable decision with exact authenticated
binding:

- `site_id`, `outlet_id`, `staff_id`, `session_version`, `device_fingerprint`
- `intent_id` (the original intent)
- `shift_id` (the original requested shift ID)
- `opening_sen` (the exact requested float)
- `decision`: `COMMITTED` or `FENCED_NO_OPENING`
- `canonical_shift`: the reserved canonical shift key
- `committed_shift_id`: the real shift for `COMMITTED`; `NULL` for a fence
- `opened_at`: the shift's opening timestamp for `COMMITTED`, or the decision
  timestamp for a fence

The canonical shift key is derived server-side from the authenticated scope and
the requested shift ID:

```
<site>:canonical-shift:<outlet>:<staff>:<lowercase requested shift ID>
```

This reserves both the original intent (`PRIMARY KEY(site_id, intent_id)`) and
the canonical shift (`UNIQUE(site_id, canonical_shift)`), and also keeps the
requested shift ID unique (`UNIQUE(site_id, shift_id)`). A `COMMITTED` decision
must have `committed_shift_id = shift_id`; a `FENCED_NO_OPENING` decision must
have `committed_shift_id IS NULL`. A named CHECK re-derives `canonical_shift`
from `site_id`, `outlet_id`, `staff_id`, and `lower(shift_id)` on every insert.
Opening, reconciliation, lookup, and legacy guards also re-derive the stored
canonical, decision, and `opened_at` bindings on read, including explicit
`decision IS NULL` and `opened_at IS NULL` guards: a malformed row (including a
stored canonical with the wrong case) fails closed instead of being bypassed or
returned as a decision, even if a schema constraint such as `NOT NULL` was
weakened. `taukei_app` has no direct table mutation grants, and
the immutable-row trigger rejects every update and delete with SQLSTATE `55000`.

A fence prevents delayed or alternate-ID opening of that original intent or
canonical shift, including alternate intents using the same shift ID (case
insensitive) and the same intent using an alternate shift ID. A wholly new
intent with a wholly new shift ID is a new attempt and is not a blanket
actor-level no-opening proof. Once a shift is actually closed, a later new
intent/shift ID may open legitimately.

## Opening commit

`POST /api/v1/catalog/opening` accepts exactly:

```json
{
  "intentId": "<lowercase UUID>",
  "shiftId": "<id>",
  "openingSen": 0,
  "expectedScope": {
    "installationId": "central",
    "outletId": "outlet-central",
    "staffId": "clerk",
    "sessionVersion": 3,
    "deviceFingerprint": "<canonical uppercase colon-separated SHA-256 fingerprint>"
  }
}
```

The API derives installation, outlet, staff, session version, and device
identity from the authenticated bearer session and the verified TLS client
certificate. Copy exactly the five bound fields from the authoritative
`GET /opening/scope` response into the tokenless persisted intent before
submission. Do not include `schemaVersion`, `openingEvidenceEligible`, bearer
tokens or credentials. Every typed opening, lookup and reconciliation request
must carry that same captured expected scope, including retries and recovery;
never replace it with a new scope after rotation or a different device login.

The supplied scope is an equality precondition, not identity authority. Missing,
malformed or extra fields are rejected at the API with `400 INVALID_REQUEST`.
A well-formed scope that differs from the independently authenticated TLS/DB
identity is refused with `403 STAFF_FORBIDDEN`. The database compares the exact
JSON object itself and revalidates the installation, host, staff session version,
active membership and enrolled non-revoked device both before acquiring business
locks and after their waits before any decision or mutation. Lookup makes the
same initial comparison without acquiring business locks. A scope refusal is
not a proof that any earlier ambiguous opening did not commit.

Opening and reconciliation share the same lock order for the authenticated scope,
intent, and requested shift:

1. cashier opening scope: `site:open:<actor>`
2. original intent: `site:opening:<intentId>`
3. requested shift: `site:opening-shift:<shiftId>`

After all waits the database re-runs station/device authentication and
`taukei_auth_context` before reading or writing decisions. For a new intent the
database refuses if any decision already reserves the canonical shift or the
requested shift ID. It then inserts the shift and the immutable `COMMITTED`
decision in one transaction, with `committed_shift_id = shift_id` and
`opened_at = shift.opened_at`. A unique constraint plus a separate partial
unique index enforce one live shift per cashier/outlet scope.

An exact replay returns `200` with the typed committed response only while the
committed shift is still open. If the shift is already closed, replay fails
closed with `409 REQUEST_INCOMPLETE`; it never reopens or edits a shift. A
legacy shift without evidence, or a shift owned by another cashier, is
unresolved and is not adopted.

## Unauthorized reconciliation fence

`POST /api/v1/catalog/opening/reconcile` accepts the same exact payload. Only an
authenticated synthetic cashier with the enrolled device can call it. It uses
the shared locks and post-wait revalidation described above, and is gated by
the same synthetic/default-off profile as `/opening`.

- If an exact `COMMITTED` intent exists, committed history wins: reconcile
  returns `200` with `decision: "COMMITTED"` and `status: "open" | "closed"`
  from the real shift, even when the shift is already closed. It never fences
  over a committed intent.
- If an exact `FENCED_NO_OPENING` intent exists, exact replay returns the same
  fence response.
- If the intent exists with a mismatched authenticated binding, reconcile fails
  closed with `409 REQUEST_INCOMPLETE` (indistinguishable from absence). A
  changed shift ID or float fails with `409 IDEMPOTENCY_CONFLICT`.
- If the intent is absent but a decision already reserves the canonical shift or
  requested shift ID, reconcile fails with `409 IDEMPOTENCY_CONFLICT`; it never
  overwrites or fences over existing history.
- If the requested shift ID already exists as a shift, or the cashier has a
  live shift in the outlet, reconcile fails closed with `409 REQUEST_INCOMPLETE`
  because legacy or unrelated history is unresolved.
- Otherwise reconcile inserts only an immutable `FENCED_NO_OPENING` row with
  `committed_shift_id = NULL`, the canonical shift key, original shift ID,
  exact float, and authenticated binding. It creates no shift, order, payment,
  receipt, checkout, or other financial change.

Response shapes:

```json
{"installationId":"central","outletId":"outlet-central",
 "staffId":"clerk","sessionVersion":1,
 "deviceFingerprint":"<sha256 client-certificate pin>",
 "intentId":"...","shiftId":"...","openingSen":50000,
 "openedAt":"<database timestamptz JSON>","practice":true,
 "decision":"FENCED_NO_OPENING","status":"FENCED_NO_OPENING"}
```

Committed opening and reconciliation return the same identity, intent, float,
`openedAt`, and practice fields with `"decision":"COMMITTED"` and
`"status":"open"` or `"status":"closed"`. `openedAt` equals the persisted
`practice_opening_intents.opened_at` (and the shift `opened_at` for a committed
opening). For `FENCED_NO_OPENING`, `openedAt` is the stored decision timestamp
at which the fence was persisted, not the opening time of any shift; no shift
exists for that decision.

## Exact lookup outcomes

`POST /api/v1/catalog/opening/lookup` accepts the same exact payload. It is
strictly read-only: it performs a plain `SELECT` with no advisory locks, writes,
or scope reservation, and never commits, clears, abandons, fences, or repairs
anything. The station/device and `taukei_auth_context` SHARE locks still apply
during authentication. Lookup does not block or reserve against a concurrent
opening/reconciliation; a returned outcome is authoritative only for the exact
binding observed at that read, and a concurrent decision may become visible
after it commits. It returns `200` only when the stored intent matches
the authenticated identity, exact payload, and stored binding invariants:

- Committed decision: returns the typed committed response
  `{installationId,outletId,staffId,sessionVersion,deviceFingerprint,intentId,shiftId,openingSen,openedAt,practice,decision:"COMMITTED",status}`
  with `status: "open"` while the real shift is open and `status: "closed"` once
  it is closed.
- Fenced decision: returns `200` with
  `{installationId,outletId,staffId,sessionVersion,deviceFingerprint,intentId,shiftId,openingSen,openedAt,practice,decision:"FENCED_NO_OPENING",status:"FENCED_NO_OPENING"}`.

Failure is closed:

- `409 REQUEST_INCOMPLETE`: no intent row exists, OR the row exists but its
  authenticated outlet/staff/session/device binding differs from the caller, OR
  the stored canonical/decision/`opened_at` bindings are malformed. The
  response is intentionally identical to absence to avoid an existence oracle
  for another identity's intent.
- `409 IDEMPOTENCY_CONFLICT`: the exact intent exists, but the supplied shift ID
  or opening amount differs.
- `403 STAFF_FORBIDDEN`: the database rejects the authenticated session,
  station device, role, or outlet before lookup.
- `404` when opening evidence is not enabled.

Legacy shifts and historical rows without an intent row remain unresolved:
lookup fails closed and never guesses or adopts them.

## Session rotation and lookups

Rotating a staff session makes the old bearer token fail with `401`. The new
session has a different bound `session_version`, so lookup, opening, or
reconciliation of an old-session intent fails closed with
`409 REQUEST_INCOMPLETE`, identical to absence; it cannot recover, fence, or
alter the old row. A fresh intent under the rotated session works normally.
There is no cross-session recovery path in this prototype.

## No blind clearance

A network failure, timeout, or later `403`/`409`/5xx response to `/opening`
still does **not** by itself prove the transaction did not commit. The
authoritative resolutions are exact authenticated lookup and, when no decision
exists and no conflicting history is present, explicit reconciliation to an
immutable `FENCED_NO_OPENING` decision. If lookup returns `OPEN`, `CLOSED`, or
`FENCED_NO_OPENING`, that is authoritative for the exact binding. If lookup
fails closed, or if reconciliation returns `409`, the caller must not infer
"not committed", must not silently switch intent/shift IDs, and must not
blindly clear its draft. Absence or `REQUEST_INCOMPLETE` remains fail-closed
and is not proof of non-commitment.

## Legacy `/catalog/open`

The legacy `/catalog/open` flow remains available while opening evidence is off
and on. It takes the cashier scope lock, revalidates the device and
authenticated context after waiting, and rejects with `409 REQUEST_INCOMPLETE`
if any decision reserves its canonical shift or requested shift ID, including
case variants and malformed stored rows. It also rejects a requested shift ID
that case-insensitively aliases a different stored historical shift, so an
ambiguous legacy row can neither produce a false fence nor admit an alias
opening. It creates no intent evidence, so its shifts remain legacy and
unresolved by `/opening/lookup` and `/opening/reconcile`.

## Verified barriers and limits

The disposable test covers two-session opening-first and fence-first cases with
both commit and rollback outcomes: blocked opening after a fence commits cannot
create a shift; blocked reconciliation after an opening commits returns
`COMMITTED`; blocked reconciliation after an opening rolls back becomes the
fence winner; and blocked opening after a fence rolls back opens normally.
It also covers exact replay, changed float/shift ID, alternate intent and case
variants, response loss plus closed history, read-only lookup, snapshot checks
that fencing and failed attempts make no financial/shift changes, legacy
isolation, forged rows, ACLs, and immutability.

Revocation evidence is covered in both directions for opening and
reconciliation:

- revocation commits first: waiting opening fails `403` with no shift/intent;
  waiting reconciliation fails `403` with no shift/decision;
- opening commits first: concurrent revocation waits, then applies, leaving
  `shift=1`, `intent=1`, `revoked=true`;
- fence commits first: concurrent revocation waits, then applies, leaving
  `shift=0`, `fence=1`, `revoked=true`.

Malformed/altered-schema evidence:

- an owner-inserted malformed fence with uppercase stored canonical/shift and a
  same-named weaker CHECK is rejected by readiness (`/health/ready` `503`) and
  authenticated catalog requests (`503`); direct runtime calls re-derive the
  binding and reject opening, reconciliation, lookup, and legacy open with
  `REQUEST_INCOMPLETE`, with no shift or snapshot change;
- replacing the constraint with a same-named weaker CHECK, changing the partial
  index predicate, adding trigger arguments, or altering the immutable trigger
  function body each makes readiness return `503`, and restoring the exact
  definition returns `200`;
- dropping `NOT NULL` from required columns or dropping a foreign key makes
  readiness return `503`, and restoring them returns `200`;
- with `decision NOT NULL` dropped, an owner-inserted row with `decision NULL`
  is still rejected by lookup, opening, reconciliation, and legacy guards with
  `REQUEST_INCOMPLETE` and causes no shift or financial change;
- with `opened_at NOT NULL` dropped, an owner-inserted `FENCED_NO_OPENING` row
  with `opened_at NULL` is rejected by readiness (`503`) and by lookup, opening,
  reconciliation, competing-decision, and legacy guards with
  `REQUEST_INCOMPLETE`, with no shift or financial change; restoring the column
  returns readiness to `200`.

## Owner/superuser trust boundary

The prototype enforces default-off gating, runtime-role ACLs, immutable
triggers, exact readiness pins, and malformed-row read validation, but it cannot
defend against a hostile PostgreSQL owner/superuser. Such a role can bypass or
remove constraints/triggers, alter functions, disable readiness-relevant
objects, or insert well-formed forged decisions. Readiness detects schema
alterations on authenticated API paths, and read-time re-derivation rejects
malformed rows even if constraints were bypassed; both fail closed rather than
admitting an unverified opening. Direct database calls made as `taukei_app`
bypass the API readiness guard, though they still hit function-level ACL and
read-time validation. Treat database ownership/superuser access as inside the
trust boundary.

## Combining with the integrated synthetic profile

This prototype can coexist with the isolated synthetic-integrated profile
(`TAUKEI_SYNTHETIC_INTEGRATED=enabled` and, optionally,
`TAUKEI_SYNTHETIC_SHIFT_CLOSE=enabled`), but never at the same time as practice
cash outside `NODE_ENV=test` or on a production-shaped site. The four supported
practice fixtures are selected by flag combination, and readiness pins exactly
one digest:

| Profile | `TAUKEI_STAFF_CATALOG` | `TAUKEI_CASH_LAB` | `TAUKEI_OPENING_EVIDENCE` | `TAUKEI_SYNTHETIC_INTEGRATED` | `practice_cash` digest |
| --- | --- | --- | --- | --- | --- |
| Central baseline | `enabled` | `synthetic` | unset | unset | `8814d03caff25a7d9b15c6e8f12890b729f46db98fd5d4c1e007b5b6ed05420b` |
| Central opening | `enabled` | `synthetic` | `enabled` | unset | `03a3bcbdefbb28513450e66045bc8ff91cdd322738575e39af8c4d189d953558` |
| Integrated baseline | `enabled` | `synthetic` | unset | `enabled` | `97ad37ca1dfa64164be41ab220d02d8f1c06df56cd849bd402c706edb4d06325` |
| Integrated opening | `enabled` | `synthetic` | `enabled` | `enabled` | `e1a4cb11f08895ca5e790db6bb6a49475e727e7e5123a40c2a6055b1874449e3` |
| Integrated no-practice | `enabled` | unset | unset | `enabled` | none (no `practice_cash` function or grant) |

`tests/opening-profile-matrix.sh` exercises all four practice profiles on fresh
disposable clusters, checks `200` readiness for each, checks mismatched fixture
selection fails readiness with `503` for every profile, and checks the
integrated no-practice profile reaches `200` readiness without `practice_cash`
or `practice_opening_intents` objects.

`TAUKEI_SYNTHETIC_SHIFT_CLOSE=enabled` selects the synthetic shift-close RPC for
either integrated row and does not change the `practice_cash` digest. Opening
evidence still requires `NODE_ENV=test`, `TAUKEI_STAFF_CATALOG=enabled`, and
`TAUKEI_CASH_LAB=synthetic`, including in worker preflight. The integrated
profile additionally requires the exact synthetic site configuration
(`INSTALLATION_ID=bakaris-synthetic`, `API_HOST=127.0.0.1`, single allowed host
`pos.bakaris-synthetic.test`). Any malformed or orphaned flag fails startup
closed, and guest processes reject all three flags.

This combined source tree is a modular union: the opening controller and
tables/functions retain the reviewed behavior, with `tests/opening-evidence.sh`
adapted to install the split opening fixture and assert the typed opening
response (`decision`, authoritative identity fields, and persisted `openedAt`).
A readiness literal typo for `practice_opening_intents_session_version_check`
was corrected so sealed schema definitions match `pg_get_constraintdef`. The
integrated controller,
manager/read-only web surface, and synthetic site guards are the imported
integrated set. `tests/production.test.mjs` pins both guard sets. No new
migration was added, and no production enablement is implied.

Not implemented: mobile persistence/retry/recovery, real operator escalation
tooling, cross-session recovery, migration of legacy shifts, production
enablement, or a blanket prohibition on a wholly new intent with a new shift ID
after a fence. This prototype is not tested mobile end to end and is not a
production opening workflow.
