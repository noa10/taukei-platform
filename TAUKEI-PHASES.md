# Taukei development and acceptance plan

Proposed sequence for the local candidate, 27 December 2026. Each phase requires new evidence on the selected commit. Keep all fixtures synthetic and disposable. No release or deployment is implied.

## T69 · Review the candidate

Platform #44 and #45 merged into main e97cd03. [Re-review 6520058427](https://github.com/noa10/taukei-platform/pull/45#pullrequestreview-6520058427) covers the earlier stack only. The integrated candidate requires a fresh review.

The local candidate replays the 7af489c series onto #45 and includes 19f0fb2 for the [open P3](https://github.com/noa10/taukei-platform/pull/45#discussion_r5065212881). Strict API readiness checks the 0020 drawer body and settings. The disposable closed B return drill reinstalls 0019 and requires 503, then restores 0020 and requires 200. Future intentional changes to this wrapper must update the LF-normalized body digest in DatabaseService and the downgrade test together.

The candidate needs a separate review. Use the following matrix to qualify its exact head. The native Windows W01 record covers a historical checkout.

| Candidate check | Evidence to retain | Remaining reviewer check |
|---|---|---|
| PostgreSQL stop verification | drill-cleanup.test.sh and status 3 plus absent PID file | WSL post-stop unknown status |
| Ambiguous exit 127 | Same suite, child status and group cleanup | WSL child spawn failure |
| Concurrent retirement | T67.1 reported two identical 201 receipts, one archive and changed reason 409 | Repeat on selected tree with delayed insert |
| Kitchen live state | kitchen-heartbeat.mjs hides the board before authenticated heartbeat and on foreign scope | Native browser recovery |
| Failed scratch removal | Cleanup suite and non-success on 130/143 with cleanup failure | WSL retained evidence |
| Immutable triggers | T67.1 reported independent 503 then 200 after restoring each trigger | Confirm both on disposable PG |
| Equal revision and disappearance | stream-drift.test.mjs exercises compiled controller with synthetic rows | Verify live stream on restored PG |
| APK path substitution | android-release-pair.test.sh uses stand-ins | Keep signed artifact verification separate |
| Windows controller path | browser-upgrade.mjs resolves aliases and requires one transform | Native Chrome and Edge on exact candidate |

### Native Windows handoff

Use clean separate worktrees for the candidate and previous checkout. Run from the candidate root after fetching both commits. Record Windows build, browser versions, Git settings and Node/pnpm versions. Use the full candidate SHA from the review handoff. Do not use a moving branch as the expected value.

```powershell
$expected = Read-Host 'Full reviewed candidate SHA'
$previous = Read-Host 'Absolute path of the previous repository root'
git worktree add --detach $previous 1bd4b7fe824299f95f377af9d148921909bd9248
if ($LASTEXITCODE) { throw 'Previous checkout failed' }
pnpm install --frozen-lockfile
if ($LASTEXITCODE) { throw 'Install failed' }
pnpm build
if ($LASTEXITCODE) { throw 'Build failed' }
node tests/verify-upgrade.mjs $expected $previous chrome msedge
if ($LASTEXITCODE) { throw 'Browser acceptance failed' }
node --test tests/kitchen/stream-drift.test.mjs
if ($LASTEXITCODE) { throw 'Kitchen stream gate failed' }
```

Preserve both browser outputs, SHAs and controller blob IDs. Require the original checkout ID, no second sale submission, and a held late receipt. Repeat with a junction path and preserve the checkout line endings. Track issue #19 separately for live A/B installation switching. The browser upgrade harness uses simulated API responses.

### WSL and host checks

With timeout supporting -k on PATH, after the frozen install run `bash scripts/check-candidate.sh "$EXPECTED_SHA"` to run the build and the standard concurrent suites (web, web-browser, cleanup, android, node, rc). It records separate private logs and collection times under the printed temporary directory. Archive redacted results before temporary files expire. The standard baseline requires Chrome stable for the existing web-browser suites, but does not require PostgreSQL, rg or Perl.

Optional synthetic Bakaris suites are opt-in and preflight PostgreSQL 18+ (respecting `TAUKEI_PG_BIN`), `rg`, `perl`, `openssl` and Node 24+ before starting anything. The manager browser suite also preflights Google Chrome stable at Playwright channel `chrome`'s installed path (`/Applications/Google Chrome.app/Contents/MacOS/Google Chrome` on macOS or `/opt/google/chrome/chrome` on Linux) and the installed `apps/web` workspace dependencies (`playwright-core` and `vite`); its browser phase receives only its build variables, not API secrets, the database URL or mTLS keys:

- `TAUKEI_CANDIDATE_SYNTHETIC=1` runs `tests/bakaris-synthetic-http.sh` and `tests/bakaris-synthetic-sales.sh` concurrently without Chrome or browser workspace dependencies.
- `TAUKEI_CANDIDATE_SYNTHETIC_BROWSER=1` runs `tests/bakaris-synthetic-manager-browser.sh` concurrently.
- `TAUKEI_CANDIDATE_SYNTHETIC_JOURNEYS=1` runs `tests/bakaris-synthetic-binding.sh`, `tests/bakaris-synthetic-mixed-close.sh`, `tests/bakaris-shift-close-http.sh` and `tests/bakaris-shift-close-journey.sh` sequentially.
- The Docker SQL suites (`tests/bakaris-synthetic-db.sh`, `tests/bakaris-synthetic-worker.sh`, `tests/bakaris-shift-close.sh`) remain manual; see the README synthetic suite table.

A manual baseline sequence follows.

Use a separate clean Linux filesystem checkout. Record distro, WSL version, filesystem, line endings, bash, Perl and PostgreSQL versions. Match the same full SHA. Preserve output outside scratch.

```sh
set -eu
test "$(git rev-parse HEAD)" = "$EXPECTED_SHA"
test -z "$(git status --porcelain)"
pnpm install --frozen-lockfile
pnpm build
pnpm --filter @taukei/web test
bash tests/drill-cleanup.test.sh
bash tests/android-release-pair.test.sh
node --test tests/synthetic-integrated.test.mjs tests/bakaris-synthetic-fixture.test.mjs tests/drill-alert.test.mjs tests/recovery-budget.test.mjs tests/kitchen/*.test.mjs
```

For the two-hop restore follow the README rollback procedure using separate trusted prior builds. Require both writer fences, unchanged control-site payments, correct retirement replay and no unaccounted process or cluster. Record scratch retention on failure. Never count a macOS pass as WSL evidence.

### Mobile regression gate

Run from apps/mobile after flutter pub get. The SQLite tests use a temporary host database, synthetic authentication and a second connection. The loopback TLS exercise runs separately.

```sh
set -eu
flutter test --no-pub
flutter test --no-pub --dart-define=TAUKEI_TRANSPORT=mtls test/transport_sqlite_test.dart test/upgrade_test.dart
dart analyze lib test
cd ../..
bash tests/mobile-tls.sh
```

## T70 · Close recovery and integration gaps

- API and mobile owners should enforce enrolled transport on the server even for an older client or empty journal. Test loss of enrollment, revocation, wrong site, power interruption before and after commit, disk exhaustion and rollback. A held sale permits only an authenticated lookup. No new POST, change instruction, printing or deletion.
- Operations should demonstrate independent synthetic alert delivery with a durable destination, duplicate suppression, key rotation, revocation and an escalation deadline. Keep the unsigned local clock separate from verified receipt evidence. Acknowledgement never releases a failed run.
- Reviewers should map each open thread to exact evidence, obtain tghbrk's approval of the selected tree and check current ancestry again. Stop for explicit merge authorization. Re-run gates after any change to the integration tree.

## T71 · Rehearse a complete service shift

Use two synthetic outlets. Start with menu and QR ordering, move through kitchen preparation, then settle at the till and exercise simulated printing and drawer close. Interrupt each transition and replay the same command. Require one settlement, matching allocations and receipt, a consistent kitchen projection, no duplicate print, and unchanged outlet B. Reconcile totals against export and archive a redacted evidence set.

## T72 · Rehearse recovery under load

Agree recovery time and data-loss targets before testing. Fence writers, restore and return while the other outlet continues service. Record each elapsed time, sequence watermark, outbox backlog, alert receipt and operator response. Stop on divergence or missed deadlines. Preserve the source and evidence for investigation.

## T73 · Pilot decision

Prepare a supported build matrix, rollback owner and incident contact. Obtain separate authorization before signed builds, hardware, real cash or production. Require witnessed installed upgrades, disconnect recovery, paper custody and drawer reconciliation before a pilot decision. Deployment remains a separate decision.

### Single-outlet operator rehearsal

Use disposable test data. Record the server commit, installed client build, outlet, operator, witness, device and printer model. Retain redacted journal, receipt, print-job and ledger identifiers. A host fixture alone cannot qualify an installed build.

| Exercise | Required observation |
|---|---|
| Reconcile the shift | RM200 opening plus RM85 web and RM15 counter gives RM300. Compare the ledger, drawer report and CSV. |
| Interrupt checkout after commit | Reopen and recover the original receipt through authenticated lookup. No second settlement, cash collection or change handover. |
| Interrupt count before and after submission | Reopen and verify the original count evidence. Replay the same command and confirm one count. |
| Count RM299.99 in a separate run | The one-sen shortage remains on hold after restart. Verify independent authorized reconciliation. |
| Disconnect the mock printer before send, mid-write and after send before acknowledgement | Preserve the job. Never automatically resend an uncertain delivery. Require an authorized copy with actor, reason, distinct request ID and copy marker. Compare payment and drawer records. |
| Switch outlet, revoke credentials or downgrade with a held checkout | Reject incompatible access and preserve the journal without creating a sale. |

Stop on any unexplained difference or uncertain payment, journal, cash, change or print state. Retain evidence for manager review. Record operator and witness decisions separately. Signing, physical tests and production require separate authorization.

Strict drawer readiness expects the same migration owner for public.payments, public.installations, public.drawer_events and the drawer function. Verify the installation owner against the deployment record before testing. The consistency check cannot detect coordinated reassignment of all four objects.

Run `bash tests/drawer-owner.sh` from the repository root as a non-root user
with PostgreSQL 18 client and server tools and OpenSSL on PATH. This standalone
gate uses a disposable local socket-only cluster. Require exit zero after the
wrong-site, individual and coordinated owner drift, missing object and runtime
role checks. Inspect private diagnostics on failure before removing the stopped
cluster. Run this gate separately from the fast candidate checks.

Before the strict drawer rehearsal, select the intended cluster and database.
Set RECORDED_DB, RECORDED_SITE (installation ID), RECORDED_MERCHANT (merchant ID),
RECORDED_OUTLET (outlet ID) and RECORDED_OWNER (exact role name) from the
independent deployment record. Run
`psql -X -v expected_db="$RECORDED_DB" -v expected_site="$RECORDED_SITE" -v expected_merchant="$RECORDED_MERCHANT" -v expected_outlet="$RECORDED_OUTLET" -v expected_owner="$RECORDED_OWNER" -f scripts/check-drawer-owner.sql`.
Stop on any failure. Never derive the expected value from the database being
checked. This read-only check catches coordinated ownership drift at check
time. It cannot detect a compromised database administrator or a recreated
role with the same name.

### Supervised practice printer recovery

Use a single local journal per physical printer. For a new protected rehearsal pass
a separate persistent SQLite file as `witness` to `lanStation`. Keep both files
and their rollback journals outside the producer restore set. Use `create` only
during first provisioning. Version 54 journals remain separate and cannot be
upgraded by supplying an empty file. Missing, stale or inconsistent copies
require a supervised hold. Never restore both copies or recreate the station
to clear a hold. A coordinated rollback of both files is undetectable locally.

After the sender is stopped, inspect each slip separately. Only recover the stop
acknowledgement from a closed attempt. Confirm exactly one complete matching
slip in paper-unverified state. Record missing, partial, duplicate or uncertain
paper with `dispute`. A dispute holds the route even after a late acknowledgement.
Preserve both files for manager review. No automatic retry or unlock exists.
The operator label is a local rehearsal record. Production still requires
authenticated independent inspection and an external recovery record.

For a new version 65 practice station supply both `witness` and `anchor` paths.
Keep the anchor on durable local storage outside both printer and producer
restore sets. Retain its rollback journal. Every mutation advances a random
generation there before committing the two printer files. An interruption
between commits intentionally blocks further use. Preserve all files and
inspect paper and server records under supervision. Never reset a generation
or copy a stale anchor to resume printing. Existing version 64 stations stay
on their original files. This check cannot detect a rollback of all three
files, malicious edits or loss of the entire host.
