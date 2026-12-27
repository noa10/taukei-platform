# Single-outlet pilot review

**Current decision — defer.** This is a rehearsal worksheet. A passing
software check cannot authorize opening, real cash, deployment or expansion.
Keep completed records privately with the supervisor. Commit no names,
credentials, production exports or customer data here.

## Production sequence

Use [the board](https://app.zenhub.com/workspaces/bakaris-6b2433de0828f9002019e12d/board)
for scheduling and [the issues](https://github.com/noa10/taukei/issues) for
acceptance. An in-progress item can have unfinished prerequisites.

| Priority | Stories | Evidence before advancing |
|---|---|---|
| Foundation | TK-001–003, 005–008, 011 | Closed baseline covers isolated installations, sale contract, web recovery, replay, role boundaries, reporting, restore and kitchen recovery. Repeat affected tests on the selected build. |
| First blockers | TK-012 → 004 | Named device owners, signing access and physical Android and iPhone lost-response recovery through reboot. Track the iPhone hold in issue 46. |
| Investment | TK-009 → 010 | Compare costs under equal peak load, document gaps, and obtain a recorded funding decision. |
| Release | TK-013 → 014 | Reproduce release, rotate access and qualify signed builds on both platforms. |
| Orders | TK-015 and 016 → 017 | Preserve menu history, rotate QR sessions and witness Table 5 through Ready. |
| Settlement | TK-018 → 020, plus TK-019 → 021 | Settle once, recover printer jobs and reconcile drawer. Both printer and drawer gates precede the RM100 rehearsal on each OS. |
| Continuity | TK-022 and 023 → 024 | Witness alerts, restore limits and signed rollback, then numbered fallback and resumption review. |
| Pilot | TK-025 → 026 | Approve one outlet separately and supervise through signed close. |

After TK-026, prioritize pickup (TK-027–030), then payments (031–033).
Restricted offline cash (034–035) and multi-outlet controls (036–037) are
separate later tracks. None is permission to expand the pilot.

## Review handoff

Record the candidate commit, server and client versions, supported OS matrix,
review URL and reviewer decision. Check tghbrk's approval against the selected
tree and recheck ancestry before any separately authorized merge. Retest after
tree changes. Stop on stale reviews, unexplained discrepancies or missing evidence.

## TK-025 · Opening worksheet

Copy into the private shift record. Leave the decision at **defer** until
each check has an accountable person and independent evidence.

| Check | Record before opening |
|---|---|
| Scope | Outlet, shift ID, approved time window, server SHA, supported client versions and device IDs |
| Authority | Signed authorization reference, approver, scope and expiry, funding decision, review and TK-021 through 024 results |
| Coverage | Named operator, independent witness, trained staff roster and training evidence, incident contact and rollback owner |
| Equipment | Till, kitchen display and printer models and builds, connectivity, paper and power checks, successful test receipt |
| Fallback | Numbered book ID, first and last forms, custody, spare supplies, outage and escalation procedure |
| Cash | Float by denomination, independent recount, discrepancies and both signatures |
| Decision | Defer or authorized opening, responsible supervisor, time and evidence references |

Stop for an expired approval, missing owner, unsupported build, untrained
staff, broken equipment, incomplete fallback materials or any float difference.
Recheck after a shift, device, personnel or build change.

## TK-026 · Supervised close worksheet

This pilot fixture is cash-only. Web and counter describe order origin.
Require cash tender evidence for both. Defer other tenders and refunds for
separate reconciliation. Never add card or QR receipts to physical cash.

Keep the supervisor present from opening through handover. Freeze new
collections at close and retain the original ledger, manager report and CSV.
Record in integer sen.

| Record | Value or evidence reference |
|---|---|
| Same outlet, shift, builds and supervising staff | |
| Opening float and independent count | |
| Web sales and counter sales, by payment reference | |
| Cash in and out, signed amount, reason, actor and event ID | |
| Expected cash = opening + web + counter + net movements | |
| Independent counted cash and variance = counted − expected | |
| Ledger, report, CSV, receipts and numbered book reconciled | |
| Each exception, evidence, disposition and reviewer | |
| Operator and witness signatures, times and reconciliation ID | |

Hold for any variance, missing evidence or uncertain payment, print or
handover. Preserve the original count. Investigate and repeat under fresh
approval after a failed close. A signed close still needs a separate decision
before expansion.

Run `node --test tests/pilot-rehearsal.test.mjs` for synthetic checks.
The fixtures simulate evidence references. They cannot authenticate a person,
validate a signature, inspect a device or measure physical cash.

## Feasibility and funding worksheet

Use the same peak orders per minute, simultaneous tills, kitchen streams,
retention, recovery targets and support hours for both estimates. Record
the peak source and measurement window. Use RM per month and attach dated
quotes or invoices. Mark missing inputs unknown and leave the decision on hold.

| Cost | Dedicated outlet | Shared service | Evidence |
|---|---|---|---|
| Compute including peak headroom | | | |
| Database, storage and I/O | | | |
| Backup retention and restore drills | | | |
| Support hours × loaded hourly rate | | | |
| Other recurring charges including transfer | | | |
| Monthly total at the same peak | | | |

Record one-time devices, enrollment and implementation costs separately.
Use dedicated compute as the planning baseline. Before recommending sharing,
attach contention measurements during restore, outlet isolation checks,
recovery results and operator review. Record each gap, owner and revised
estimate. Block on duplicate charges, data leakage, unresolved money, failed
restore or missing physical device proof. The funding owner records go,
hold or stop and the dated scope of any implementation approval. Neither
a cost comparison nor a funding decision authorizes a live shift.

Use the same candidate and trace for both trials. Record completed sales per
minute, p95 and p99 response times, error counts and outlet B's baseline and
during-restore results. Check for duplicate payments and missing receipts.
Keep hardware, database versions, credentials policy, dataset size and run
duration comparable. Identify unmeasured inputs instead of extrapolating
hosting costs from local timings.

The [funding record](https://github.com/noa10/taukei/issues/20) supports Web
and Android first in principle. The [iPhone follow-up](https://github.com/noa10/taukei/issues/46)
remains separate. Retain the two-platform criteria until an explicit scope
decision changes them.

### What the fixture comparison proves

The tests retain separate in-memory copies of the supplied opening approval
and witnessed close. They check the opening window against an injected clock,
bind roles and equipment to the opening, and match unique receipt allocations
to each cash payment. Deliberately invalid fixtures must fail even when copied
into the reference inputs. A second set of tests changes the observed data
after capture. A forged but internally consistent original is outside these
checks. Keep independent originals and verify actual identities, training,
signatures, enrolled devices and the report source before operational review.
