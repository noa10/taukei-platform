# TK-024 · Supervised fallback rehearsal

Use synthetic cash and a single outlet. Keep the other outlet independent.
This exercise gives no permission to take live payments or open a pilot.

## Stop and account for each attempt

1. Stop new collections and handovers on the affected till. Record the outage
   time, outlet, shift, last verified receipt, opening float and supervisor.
   Set aside a numbered book and record its first and last issued numbers.
2. Enter one row per payment attempt. Keep voided numbers with a reason.
   Record any cash already received or change already given. Preserve the
   original checkout or settlement reference. Never record credentials.
3. Mark missing responses uncertain. Do not recollect, issue change again,
   recreate the checkout, clear storage or treat a missing lookup as a decline.
   Isolate disputed cash and escalate missing or contradictory evidence.
4. After recovery, use the original reference for an authenticated lookup.
   Match the outlet, shift, amount and all receipts to the ledger. Attach
   the disposition to the original number. Keep unresolved entries on hold.

| No. | Time | Channel and original reference | Due / received / change | Status and receipt IDs | Staff / witness |
|---|---|---|---|---|---|
| 001 | | Counter | RM15 / RM20 / RM5 | | |
| 002 | | Table 5 | RM85 / RM85 / RM0 | | |

## Before resuming

Account for every number including voids. Match four distinct receipts to
two payments, the drawer report and CSV. Independently count the drawer.
With RM200 opening float and zero net movements, expect RM300. Stop on
any missing reference, duplicate, unresolved attempt or unexplained variance.
Record actual count, variance, exceptions, supervisor, independent witness
and decision time. Require readiness review after TK-022 and TK-023 pass
before proposing a pilot date.

## Reproduce the software checks

Use the closed-shift offline-return prerequisites in README.md. Run each
fixture separately with the prior worker and a fresh disposable database.

```sh
SITE=a ACTIVE_SHIFT=no CONTROL_SITE=no bash tests/offline-return.sh
SITE=b ACTIVE_SHIFT=no CONTROL_SITE=no bash tests/offline-return.sh
```

A must match both numbered records and block seven negative cases. B must
hold a one-sen shortage. The test generates temporary records and uses
synthetic counts. It does not verify paper custody, physical cash, hardware
or witness approval. Preserve the console results and commit ID for review.
