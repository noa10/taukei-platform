# Synthetic checkout reconciliation

Use one integrated branch. Native and Docker defaults apply 0006 and then 0008 in compatibility mode. The separate native `--strict-cash` cutover adds optional 0007. Apply 0008 before updating clients, including installations already running 0007. Run the native PostgreSQL harness on disposable fixtures only. Run `node scripts/native.mjs smoke --intents --kitchen` after building the workspace. The intent checks measure both lock orderings, ten competing requests, actor and site denial, altered bodies, audit readback and seven ledger counts. Keep the migration and its triggers installed while delayed requests are possible. Never delete an intent or reuse an ID to clear a till.

## Staff workflow

1. Enter offered tender on web or prepare the mobile sale. Persist the original checkout, key, body and verified preparation revision before showing the prompt. Recheck the revision after confirming custody and before settlement. A preparation failure requires investigation. Never assume a missing receipt means no money changed hands.
2. For an interrupted checkout, stop all tills handling that checkout and check the drawer and customer handover. If any doubt remains, keep the hold. A paid receipt follows the separate paid confirmation process.
3. Only if no cash was collected, a manager or owner at the same site can look up the checkout ID without an expected receipt. Verify the cashier, shift, preparation time and tender. Record evidence without personal details and confirm. After an uncertain response, repeat the lookup to read the manager, time and evidence. A different decision or stale revision cannot overwrite the record.
4. Check payment on the original till. A dismissed or interrupted handover stays held even after a manager release. A manager can inspect a paid checkout with its exact receipt ID and record confirmation. Repeat the same lookup to verify the manager, timestamp and evidence. This records the decision without moving money, giving change or unlocking ambiguous tills. Escalate unresolved custody and preserve the journal. Never collect twice.
5. Persist a protective hold before receipt inspection. An interrupted inspection, contradictory response or uncertain write stays held across restart until its evidence is reconciled. A matching receipt alone cannot erase an ambiguous hold. A retry is limited to one explicit resend by the original live session after a verified typed miss and matching prepared revision; restarted tills are lookup-only.

## Internal bearer endpoints under /api/v1/cash

* GET reviews/{id} returns the paid confirmation for the current manager or owner scope. Cashiers cannot read it.
* POST intents takes the original sale DTO and Idempotency-Key. It binds the checkout, actor, shift, key and canonical fingerprint. It does not settle money or reserve menu prices.
* GET intents/{id} returns prepared, released or committed as scoped, read-only reconciliation evidence. Cashiers must supply the saved key. Manager audit details are restricted to management. Use the existing checkout lookup to verify a receipt. A prepared result alone is not settlement authority.
* POST intents/{id}/release requires installationId, revision, cashCollected set to false and an evidence reason of 8–240 characters. It never refunds or voids a payment.

Compatibility mode accepts legacy unprepared IDs. Strict mode rejects new unprepared attempts. An existing intent constrains its checkout and key. Unsupported legacy pending intents remain held for manual reconciliation and cannot confer settlement authority. A stored fingerprint alone does not establish the original basket shape; check the actual submitted body before applying the supported-basket rules. A release permanently blocks that checkout across keys. Separate checkout IDs cannot identify the same physical customer. Devices do not receive a live stop signal. No physical handover is proven by a software acknowledgement. Do not enable real cash pending observed device acceptance, upgrade and rollback checks, and contract review.

## Acceptance gates

All fixtures are synthetic. Verify populated 0008 upgrade and rollback in both compatibility and strict modes, preserved paid audits, retired keys, release fences and allocation sequences on recovery, and storage-failure/restart behavior including malformed POST or mismatched GET evidence. The host SQLite experiment does not verify physical-device storage or handover. Signed-device acceptance, real TLS and production rollback remain outside the synthetic rehearsal. Do not enable real cash or deploy on this evidence.

## Separate clients

Start native up and use its two disposable directory paths as SITE_A and SITE_B. Serve web on port 5197 with TAUKEI_API_TARGET set to http://127.0.0.1:3101 and VITE_TAUKEI_INSTALLATION_ID set to a. From apps/web run `node tests/manager.mjs` with TAUKEI_BROWSER set to msedge on Windows. From apps/mobile run `flutter test tool/intent_test.dart`. These tests create synthetic records. Do not share tokens, profiles or database files.
