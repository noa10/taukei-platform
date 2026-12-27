# Table service rehearsal

Run `pnpm --filter @taukei/web rehearsal` with Node 24 or later. Open the private staff link from the terminal on this computer. The server listens only on 127.0.0.1 port 5198. Do not share or forward it. By default each restart clears the practice database and rotates access.

1. Assign Table 5 and open the guest link in its new tab. The QR encodes the same loopback link and is only for desktop rehearsal.
2. Choose four Nasi Lemak Ayam with Extra Ayam. Review RM60 and send once. Watch the kitchen advance the unpaid ticket through Preparing and Ready. Refresh My tickets to reconnect.
3. Edit a price or availability in Menu. Previous tickets retain their original lines. Pending quotes must be reviewed again. Discounts apply per unit in sen. Each extra can be selected once.
4. Rotate the table for another party. Earlier links stop working. Ending access never settles a ticket.
5. Use Drawer to rehearse a shortage against a separate RM200 practice float. Recount and reopen the review. The timeline preserves every reason. This has no authority over a shift or a register.

Run `pnpm --filter @taukei/web test:rehearsal` with Chrome installed. The tests exercise disposable SQLite databases, server-side totals, stale edits, expired access, retries after a lost reply and browser reconnects. Retry protection covers the same order key retained in the same tab. Clearing storage or starting another tab can create a different order.

## PostgreSQL rehearsal

Bills groups unpaid tickets by party, even after table rotation. Simulating a bill produces one payment reference and a receipt per ticket. No cash is collected. The separate Drawer exercise is only available in SQLite mode.

Run `bash tests/rotate.sh` from the repository root on disposable Linux Compose infrastructure. It applies 0011 after 0010, invalidating existing staff sessions, then adds the isolated 0012 table schema. Two sites exercise separate manager, guest, kitchen and cashier commands, stale credentials, duplicate submissions, allocation totals and restore. The strict cash ledger remains independent.

For a local browser exercise against an already running synthetic API, enable TAUKEI_TABLE_LAB=synthetic with strict mode and enrolled TLS. Set API_PORT to the loopback API port and TAUKEI_LAB_DIR to a private directory outside the checkout containing ca.crt, till.crt, till.key and current manager.token, kitchen.token and cashier.token. Start the same rehearsal command. Only use throwaway credentials. One private operator link controls all three staff roles. The gateway keeps their tokens out of the browser. Stopping it rotates that link but does not clear PostgreSQL. Never forward the port.

The lab trusts the API to write the JSON document, serializes commands per site and has no archival policy. It is unsuitable for live guest traffic, actual settlement or printing. TK-014 and independent register review remain open.

## Synthetic shift and print queue

Use fresh disposable projects only. The rotation script installs 0015 through 0020 after 0012, before any payments. Outside the disposable import test below, keep this profile limited to empty fixtures. Each table payment must bind to exactly one open cashier shift. The manager drawer projection adds the two distinct payment sources once each. It does not move table orders into the register ledger. The existing daily sales export is register-only. For a completed synthetic shift, use the manager bearer endpoint GET /api/v1/cash/drawer/:id/report.csv. It reports one row in sen. A variance closes the shift on hold. The installation-wide hold blocks new shifts and sales until a separate owner witnesses the manager proposal.

Run the rotation drill with TABLE_BROWSER=yes for Chrome coverage. After that separate fixture is cleared, the drill expects three table allocations totaling RM85 and one API counter receipt for RM15. Two opposite RM5 test movements cancel out. With RM200 opening, site A balances at RM300. Site B runs separately and deliberately counts one sen short. This does not exercise a simultaneous untouched second site, a physical count or Flutter.

The synthetic staff route accepts manager or owner actions jobs, claim, stop and reprint. A claim can succeed once per job. Stop only after the original writer is fenced and the transport has closed. Stop is an operator assertion and cannot prove delivery. Keep uncertain claims locked. A reprint uses the original target UUID, a fresh requestId and a reason. Reuse that requestId on retry. Only one unresolved copy can exist for an original. Never infer paper output from queue state.

The SQLite connector is a separate test fixture. Initialize a new file explicitly with spool(path, site, {create:true}) only once. Missing files and interrupted writes require investigation. There is no automatic transport from PostgreSQL to a LAN printer.

### Consolidated drawer and printer rehearsal

Use a new disposable database only. The revised 0015 profile is incompatible with an existing lab. The per-installation ledger records one posting per source payment, including one posting for the three table allocations. A nonzero close variance blocks collection and shift reopening. Preserve evidence and stop on a hold until a manager proposes a resolution and a separate owner witnesses it as described below.

From the repository root run `node --test tests/receipt-connector.test.mjs` and on an isolated Linux host run `TABLE_BROWSER=yes bash tests/rotate.sh`. The control database is a separate Compose database with no API. The later shortage test uses another disposable project. The restore comparison is within the same PostgreSQL cluster.

To substitute the Flutter register for the site A API probe, provide LAB_PORT=3101 and SHIFT_BRIDGE pointing to a nonexistent private directory outside the repository. When ready appears, run the following from apps/mobile on a trusted test host with port 3101 forwarded over SSH to the test host loopback. Securely copy only ca.crt, till.crt, till.key and cashier.token to a temporary private local directory. Set SHIFT_FIXTURE to that local directory. Run `flutter test --no-pub --dart-define=TAUKEI_TRANSPORT=mtls tool/shift_test.dart`. On success copy the resulting receipt file into the remote bridge so the simulator can compare the exact counter receipt UUID. Only then create complete inside the remote bridge. Remove the local credentials and tunnel afterwards. This exercises the register and client using an in-memory journal.

The connector claims one job via a manager session using mutual TLS. Only the claimant receives the attempt ID needed to acknowledge a closed transport. A socket close never confirms paper. Do not retry an uncertain write or issue a copy until the writer has stopped and the original has been inspected. A lost attempt ID leaves the job on hold. The connector does not poll, recover lost claims, or provide printer-side authentication. The TCP fixture uses loopback only. A separate private LAN transport is available for explicitly supervised test slips only. The SQLite simulator remains independent.

### Supervised recovery

Use one private SQLite journal per connector, shared by all processes at that outlet. Version 54 stores the original claimant for stop verification. Preserve older journals for supervised reconciliation and never reset an unresolved route. Provision a new file once with journal(path,{create:true}). Reopen with journal(path). Missing, empty or legacy journals require supervised investigation. After visually matching a complete slip, record the local operator with confirmPaper(site,id,operator) to release the route. Pass the fixed route and job ID to journal.send. Treat the database as sensitive. A claiming or writing row blocks that route until supervised investigation. Never delete it to force another send. Only a closed row allows journal.stop to recover the server acknowledgement without writing bytes. A stopped job still needs paper inspection. Independent journal files do not coordinate. Keep printer output disabled after database restore until all attempts have been reconciled.

For an isolated lab running migration 0016, stop writers before upgrading the database and API together. The migration preserves old decisions without inventing witness records. The owner in `tests/witness.sql` is a disposable test identity only.

1. A manager reads the closed drawer and independently checks the count. POST `kind=propose` to the drawer endpoint with a fresh eventId, original observed revision, installationId, amountSen equal to the signed variance and a reason documenting the recount. Read back the proposal. The drawer remains on hold.
2. A separately authenticated owner checks the original count, signed variance and proposal. Send the same fields with `kind=witness`. The server checks the manager's authorization and compares the saved count, movements and ledger before accepting. A cashier or the person who counted cannot witness. The old single-user resolve action is disabled.
3. Read back the original count and decision. The proposal records the proposer and timestamp. The resolution's existing manager field identifies the approving owner. A legacy decision without a proposal has no recorded witness. If a response is lost, read before repeating the identical event. A changed ledger or revoked proposer requires investigation. Use the audited retirement procedure below when the proposer can no longer witness.

Resolution releases only this drawer variance. It cannot change the money, reopen a shift, unlock an interrupted checkout or prove that two people physically witnessed a recount.

The supervised receipt connector initializes ESC/POS, prints the body, feeds three lines and requests a partial cut (hex 1B 64 03 1D 56 42 00). A partial cut can leave a paper tab. Inspect the end marker and cut separately. During an unresolved drawer hold, the table profile rejects service updates including assignments, guest submissions and kitchen edits with HTTP 409. Read-only inspection remains available.

### Counter receipt recovery rehearsal

The disposable rotation test sends the original counter receipt to a loopback TCP sink. After the stop request returns HTTP 201, the connector child destroys the response without consuming the body, reports `stop-201` over IPC and waits. The parent sends SIGKILL to the live child and requires a SIGKILL exit signal with a null exit code. A watchdog timeout fails the rehearsal. The parent reopens the SQLite journal, checks that a second dispatch fails, and replays only the stop for the recorded attempt. The stored timestamp must remain identical. One connection must deliver exactly the expected original bytes. The paper state remains unverified. An audited table copy is checked separately in memory. A partial write stays held.

This exercises loss of the acknowledgement body after response headers, with a simulated printer. Byte equality was tested only for a cleanly closed version 53 journal in default mode. Stop all writers and preserve a private copy of the database together with any -wal, -shm and -journal sidecars before opening a crash-affected journal. SQLite recovery can modify the main file or remove sidecars even when the schema is subsequently rejected. A populated version 53 journal must be preserved for manual reconciliation. Never replace it with an empty journal to clear an uncertain job. Migration 0015 rejects historical payments by default.

### Offline import test

The rotation test creates a separate synthetic clone before installing 0015. It imports only pre-0015 fixtures with no drawer events. It sets `taukei.lab_import=synthetic` for one owner session with writers stopped. A table payment needs allocations adding up to the payment and exactly one matching cashier shift at its timestamp. Counter payments need matching orders, tickets and receipts. The clone checks refusal by default, rollback on mismatched allocations, and reapplication after correction. RM85 in three allocations plus RM15 at the counter must produce two ledger rows and zero dispatch jobs. This cannot upgrade an already installed 0015 or recover historical print status. Never run against production.

### Count evidence and revoked proposals

Apply 0017_count_basis.sql after 0016 with all writers stopped in the disposable lab. Restart with the matching API. Count creation now records the financial snapshot, ledger, channel payments, allocations and movements atomically. Existing decisions remain readable. A legacy hold without this evidence cannot advance. Preserve it for independent review and never reconstruct evidence from current totals.

Apply 0018_immutable_count_basis.sql after 0017 with writers stopped and the same API release. It rejects reads of a captured count when its ledger or allocation evidence no longer matches, while leaving legacy counts without captured evidence readable. The retirement response is archived with its sanitized original proposal. Repeating the same authorized retirement after a replacement proposal has been resolved returns that original receipt. Captured basis and retired evidence reject UPDATE and DELETE; retain the migration owner as the audit authority rather than granting archive access to the runtime role.

If the proposing manager's authorization has lapsed, a separate owner who did not count can POST `kind=retire` with the pending proposal's eventId, the current observed value, installationId, signed variance in amountSen and a retirement reason. Preserve these fields for exact retry. The server archives the old proposal under its count ID and returns retiredProposalId. Read the drawer again after any lost response. A valid proposal cannot be retired this way.

Retirement leaves the discrepancy on hold. An authorized manager must propose under a fresh UUID for the same count and an independent owner must witness that proposal. Never reuse the retired ID. The counted shift stays closed and any checkout custody hold is separate.

Apply 0019_serialize_retirement.sql after 0018, then 0020_archive_conflict.sql before enabling concurrent owner retries.
