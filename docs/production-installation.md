# Single-outlet installation qualification

Local development only. Keep the incumbent till authoritative. Do not activate this database or point a production DNS record at it.

## Tencent Lighthouse

Plan for the Singapore 2 vCPU, 4 GB, 60 GB Starter configuration. The supplied 26 Dec 2026 quote gives USD 28.80 for year one if eligible and USD 72 at renewal. Budget at renewal rates plus separate backups, monitoring, DNS and applicable taxes. Confirm eligibility, region approval, restore capacity and load on the selected image before ordering. Record measured peak RAM, disk headroom, backup duration and recovery under concurrent till and kitchen traffic. A quote proves none of these.

## Disposable enrollment

For the disposable Android counter only, compile with `--dart-define=TAUKEI_CASH_LAB=synthetic` and use the synthetic cash API fixture. The default Android build keeps the catalog read-only. Run both `flutter test test/practice_counter_test.dart` and `flutter test --dart-define=TAUKEI_CASH_LAB=synthetic test/practice_counter_test.dart` from apps/mobile. The default run checks the disabled guard; the synthetic run exercises the SQLite hold and receipt lookup.

Enter the assigned open shift ID. Modifiers apply to every unit of that product. Verify the shift and total before entering play cash. If the reply is lost, sign back in on the same till and check the receipt. Never collect again. Check the original paper and confirm Close if unpaid only after reviewing the ticket. Closure permanently blocks a delayed sale on that request. Choose Next ticket after checking the paid receipt or confirmed closure.

Use a fresh dedicated PostgreSQL cluster. Run `bash tests/enroll.sh` from the repository root with PostgreSQL 18 tools on PATH. It creates a private socket, runs the bootstrap and destroys its own test cluster. Never use the Docker fixture seed for enrollment.

The owner-only entry point is `db/bootstrap/outlet.sql`. Its psql inputs are site, host (staff DNS name only), merchant, outlet and operator_name. Site determines the merchant, outlet and owner identifiers. Existing runtime roles are refused. After migration 0004 later files commit separately. Discard a failed disposable cluster. Never retry on a partially enrolled database. The installation remains inactive and taukei_app has NOLOGIN. No initial password, session, shift, guest link, menu or device is issued.

## Trust boundaries

* Staff web builds require VITE_TAUKEI_INSTALLATION_ID and VITE_TAUKEI_STAFF_HOST. Keep all staff HTML and API paths behind device authentication. The browser origin check only prevents accidental startup. Do not serve staff assets on guest DNS.
* Keep API_HOST on loopback behind a TLS passthrough listener. API_ALLOWED_HOSTS must equal the enrolled host. Production requires the device certificate, key, CA and pins, a dedicated issuer and audience, secure cookies and a brand. Do not publish database or worker ports.
* GET /api/v1/catalog requires a staff bearer and device TLS. TAUKEI_STAFF_CATALOG defaults off. The read model covers published products, modifiers and table labels. It cannot authorize settlement. No guest route is approved. Keep public routing denied until an isolated QR service can verify expiring, revocable table grants.
* Android release builds use TAUKEI_INSTALLATION, TAUKEI_STAFF_HOST, TAUKEI_TRANSPORT=mtls and TAUKEI_CA_DER (single-line Base64 DER of the public station CA). Keep private keys, staff tokens and challenges out of build settings. Setup requires a hardware-backed Android key and TLS 1.3.
* Android normally resolves the staff hostname through DNS. If a private DNS provider prevents MagicDNS lookup, set the environment variable `TAUKEI_TAILNET_IPV4` for the Flutter build to the verified server address in `100.64.0.0/10`. The override selects the TCP destination on port 443 for the entire build. TLS and HTTP still use the enrolled staff hostname. Verify the phone has a route through Tailscale. A changed server address requires rebuilding the app. Unset the variable for DNS builds.
* On the till choose Get device key. Verify the Base64 SPKI and outlet with the operator over a trusted channel before issuing the matching client certificate. Preauthorize its fingerprint for the owner and outlet. Paste only the Base64 DER client certificate into Link your device. Confirm the CA and host before provisioning. The app refuses to overwrite an existing station directory.
* Complete device enrollment with the owner bearer and one-use challenge. After an interrupted reply, try staff sign-in first. A local certificate only enables the sign-in screen. The server verifies enrollment and staff access before returning the read-only menu. Sign out or background the app to clear it. Shift selection, authenticated checkout and payment recovery still require qualification.
* Kitchen proof bytes target a 32-column ASCII fixture. Reject unsupported names. Never retry uncertain output automatically. Require separate receipt and kitchen paper, cut, failure, routing and operator checks before use.

## Supervised acceptance

Record build hashes, outlet, operator and independent witness. Reconcile a disposable order across ticket, payment, receipt and shift before and after interruption. Verify guest isolation, credential revocation, offline fallback and restore. Stop on any duplicate, lost record, ambiguous print or cash difference. Signed Android builds, physical equipment, region, funding, activation and live transactions need separate approval.

For the disposable HTTPS test, run `pnpm build` then `CATALOG_TLS_TEST=yes bash tests/enroll.sh` with OpenSSL 3 and TLS 1.3 capable curl. Ports 14351 and 14352 must be free. This test enables the role and catalog only inside the disposable cluster. Both API and worker must match the catalog grant with TAUKEI_STAFF_CATALOG. Mismatch or changed SQL fails readiness.

## Station qualification update

On a **fresh disposable cluster** run the following after the frozen dependency install. Supply PostgreSQL 18, Chrome, Flutter, OpenSSL 3 and TLS 1.3 curl. Use free loopback ports 14351 and 14352.

```sh
pnpm build
CATALOG_TLS_TEST=yes STATION_FLUTTER_TEST=yes GUEST_BROWSER_TEST=yes bash tests/enroll.sh
node --test tests/receipt-connector.test.mjs tests/kitchen/proof.test.mjs
```

The enabled catalog profile registers only health and catalog controllers. Grant the station function only in the disposable test. Direct staff_catalog access stays revoked. Both services require matching readiness configuration. These bootstrap scripts do not migrate existing installations.

* POST /api/v1/catalog/enroll consumes an owner-bound challenge against a preauthorized client certificate. Reconcile a lost reply by reading the catalog with the same credentials. This step does not provision certificates.
* POST /api/v1/catalog/quote takes requestId, shiftId and ordered items with productId, quantity and modifier IDs. Store the original request before sending. An identical retry retrieves its original snapshot even after repricing. Five minutes is a provisional display lifetime. No quote authorizes payment. The Flutter transport remains separate from the locked release till.
* The isolated guest process uses GUEST_DATABASE_URL, INSTALLATION_ID, GUEST_HOST and GUEST_PORT. Only the guest loopback service handles the guest origin. The private link format is https://guest.example.org/# followed by a random 32-byte lowercase hex capability. Use a dedicated origin with no cookies. Chrome verification substitutes the HTTPS edge. No guest orders, real QR distribution, production DNS or public listener.
* Kitchen delivery uses the existing local journal with kind kitchen, a fixed route and order UUID. A stored claim blocks a second dispatch. Recover only the stop acknowledgment after a completed close. Hold ambiguous output for inspection. The transport is a fixture and has no live authorization.

### Operator and independent witness sheet

Record the build digest, site, device, certificate fingerprint, printer route and two distinct operators. Never record bearer tokens or challenges. Use a disposable shift and play money.

| Step | Required observation | Witness and time |
|---|---|---|
| Device | Competing enrollments yield one success. Removed certificate fails. | Pending |
| Quote | Repeat after restart and menu change returns the original lines and total. | Pending |
| Guest | Scan the right table, rotate the link and reject the old one. | Pending |
| Print | Verify physical lines, modifiers, cut and original route after interruption. No duplicate. | Pending |
| Close | Reconcile orders, receipts, outbox and drawer. Resolve every ambiguous job. | Pending |

Hold the outlet until all evidence is independently reviewed. Keep the existing POS authoritative.

### Cashier and restore qualification

Build the staff web bundle with VITE_TAUKEI_INSTALLATION_ID and VITE_TAUKEI_STAFF_HOST. Expose only station.html and its required assets on the enrolled staff origin for this check. The legacy index is a separate rehearsal. The cashier signs in with a shift ID and temporary token. See the recovery instructions below for retry and reload behavior. No settlement button is enabled.

For local verification, build the API and web (central, pos.example.org), then run tests/enroll.sh with CATALOG_TLS_TEST=yes, STATION_BROWSER_TEST=yes and GUEST_BROWSER_TEST=yes. The Chrome adapter supplies the disposable certificate and substitutes the HTTPS edge. The settlement experiment runs inside a rolled-back database transaction. It tests sale atomicity and replay only. A production flow still needs device-bound intent, current outlet membership and product authorization, lost-response recovery and drawer reconciliation.

Set GUEST_LINK_GENERATION to 32 random bytes encoded as 64 lowercase hex characters outside the database backup. Store SHA-256 of the concatenated generation and token (both ASCII hex) in guest_tables.token_hash. Existing unversioned codes must be reissued. Before reopening after restore, stop all guest processes, rotate the generation, restart, check that old codes are refused, then issue and verify new table codes. This step is operator-controlled.

StationIdentity is an Android native key primitive only. It requires hardware key storage. Never regenerate a missing identity during startup. Production enrollment, certificate issuance, renewal and binding to the Flutter transport remain pending.

### Recovering a cashier price check

The current station supersedes the in-memory-only retry described above. The tab stores the quote request UUID in session storage before dispatch. Lock or reload, sign in again with the original shift and select **Recover ticket**. Recovery requires the same enrolled certificate, outlet, active cashier and open shift. The server refuses expired quotes, including ordinary retries. The client rejects changes to the selected items, names or prices. Editing clears the reference and tender. Starting a new ticket forgets the tab reference only. Neither action cancels a sale. Unquoted edits and tender amounts stay in memory.

The change calculator is for practice only. It uses the confirmed total, handles sen without floating-point arithmetic and never submits cash. No money should change hands. The optional browser integration checks a lost response, retry, reload, reauthentication and recovery against a disposable API.

### Committed practice sale in a disposable cluster

The normal station build keeps settlement disabled. For a separate local test build, add `VITE_TAUKEI_CASH_LAB=synthetic` to the Central staff web build above. Add `CASH_BROWSER_TEST=yes STATION_FLUTTER_TEST=yes` to the enrollment test flags. Only the disposable test installs `tests/practice-cash.sql` and restarts the loopback API with `NODE_ENV=test TAUKEI_CASH_LAB=synthetic`. Never install this fixture in an outlet database. It writes synthetic paid sales and exercises the kitchen projection without a physical printer or drawer.

After a dropped submission response, sign back in to the same tab and shift. The pending UUID triggers a receipt lookup. The tab retains the expected quote and tender in sen until Next. A missing or mismatched amount record requires manual review. The Flutter test uses the same disposable certificate and verifies the receipt against the database. A closed tab can lose the UUID. An unresolved lookup requires operator reconciliation before starting another ticket.

If receipt lookup cannot confirm a sale, the practice screen offers **Close if unpaid** after a failed sale or lookup. Where paper exists, check the original receipt before using it. The server returns the committed receipt when a sale exists. Otherwise it records abandonment under the same request lock as settlement, so that request can never commit later. This permanently closes that synthetic ticket. An unpaid ticket cannot be retried with the same UUID. Starting another ticket requires explicit closure, and receipt recovery continues to use the original UUID.

After a lost closure response, sign in again in the same tab. Ordinary receipt lookup recovers the confirmed closure and shows **Unpaid practice ticket closed**. The tab keeps the pending reference until Next so the operator can inspect the outcome. Closure works only in the disposable synthetic cash build. Production endpoints do not mount the practice or reconciliation routes.

For an isolated practice kitchen screen, start a separate API process with `NODE_ENV=test`, `TAUKEI_STAFF_CATALOG=enabled`, `TAUKEI_CASH_LAB=synthetic` and `TAUKEI_PRACTICE_KITCHEN=enabled`, together with the same device TLS and secure-cookie settings. That process mounts only the kitchen, authentication and health **controllers**; because `NODE_ENV=test`, Swagger UI `/api/v1/docs` and JSON `/api/v1/docs-json` are also mounted behind the device TLS gate but outside the Nest authentication guard. Do not treat the docs as bearer-protected or publish these endpoints. Grant `kitchen_access` to a dedicated staff identity and issue its bearer token only for the synthetic host. It does not mount the cashier catalog, sales, table or reporting routes. The isolated kitchen flag cannot be combined with the integrated, typed-opening or strict catalog profiles. Never expose this profile on public DNS or use it with live money.

The kitchen profile rejects worker mode, so keep the normal outbox worker running as a separate process against the same synthetic database. Deploy the cashier API, kitchen API and worker from the same commit. Run the worker with `NODE_ENV=test`, `TAUKEI_STAFF_CATALOG=enabled`, `TAUKEI_CASH_LAB=synthetic`, `INSTALLATION_ID=central` and the verified private database socket. Pin the database port in both its connection URL and `PGPORT`, and clear any inherited port or service overrides so it cannot select another cluster. Leave `TAUKEI_PRACTICE_KITCHEN` unset on the worker because startup rejects it in worker mode. The worker must publish the sale and each kitchen advance before the kitchen screen can project them.

An existing **private synthetic Central rehearsal** needs the matching `practice_cash` function before switching any of those binaries. Readiness compares its normalized body with the reviewed digest compiled into the API and worker. This replacement-only procedure is limited to the baseline `central` / `pos.example.org` fixture. It does not migrate typed-opening, integrated, strict, unknown or outlet databases. The five tables and `CREATE FUNCTION` in `tests/practice-cash.sql` are fresh-install only: **do not rerun that file** on an existing rehearsal.

1. Identify the exact private socket, database, data directory and migration owner from the independent deployment record. Record the previously installed body SHA256 from the approved build, not from a value learned from the database being checked. Keep the normal backup/recovery evidence. Stop and confirm exit of the old cashier API, kitchen API and worker; none may continue writing during the update.
2. From the reviewed replacement commit, generate a replace-only SQL file in an operator-owned scratch directory. The generator reads only `tests/practice-cash.sql`, verifies its complete source and the single function body against fixed reviewed hashes, and changes only that function definition to `CREATE OR REPLACE FUNCTION`. It rejects unknown old hashes. Supply the recorded database name and old body hash (the supported old hashes are enumerated in the generator):

   ```sh
   node scripts/practice-cash-replace.mjs "$RECORDED_DATABASE" "$RECORDED_OLD_BODY_SHA256" > "$SCRATCH/practice-cash-replacement.sql"
   ```

3. Verify the selected private PostgreSQL 18 connection and `SHOW data_directory` against that independent record. As the existing migration owner, set the recorded `PGHOST` (private Unix socket directory), `PGPORT` and `PGDATABASE`, clear inherited address/service/session overrides, and run only the generated file:

   ```sh
   unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGOPTIONS PGTARGETSESSIONATTRS
   psql -X -v ON_ERROR_STOP=1 -f "$SCRATCH/practice-cash-replacement.sql"
   ```

   The single transaction checks the exact database, site/host/outlet, five-table metadata and owner/grants, existing function signature/owner/security settings and recorded old body digest before replacing it. It explicitly revokes PUBLIC execute, grants only `taukei_app` execute (the owner retains its rights), then rechecks the expected new normalized body SHA256 `4ba01e34ee01ad5987ee33189b570ca6a4d19401e29157857e804b48fa49f46a` and the same metadata/grants before COMMIT. Any mismatch aborts the transaction. Stop on failure; never change the recorded digest, weaken readiness or substitute the fresh-install script to make it pass. This is not protection against a privileged administrator or uncoordinated writers.
4. Start the three matching processes only after the replacement commits. Require both HTTP health checks and confirm the real worker heartbeat. Before opening the kitchen screen, submit one synthetic sale, publish it through the real worker and confirm the queued projection. Advance it once, publish that event through the worker and confirm the preparing projection. Direct test SQL publication does not establish worker readiness. Do not apply this fixture or its transitions to an outlet database.

### Owner price editor

Serve prices.html only on the staff origin. The API requires TAUKEI_OWNER_PRICES=enabled and a provisioning administrator must enable station_devices.price_editor for the specific owner-enrolled certificate. Both are off by default. An owner token alone cannot edit prices. Test with PRICE_BROWSER_TEST=yes alongside the station checks.

The application has no direct execution grant on owner_price. The station command checks the current owner against the authorizing and enrolling identities. The helper checks outlet publication and the previous price in sen, refuses shared products and shared modifiers and records successful edits in menu_price_history. The editor handles one price at a time. Saving refreshes the menu and clears other drafts.

The synthetic cash test creates three independent practice sales: two equal totals and a mixed ticket with plain and modified portions. For this disposable fixture only, build the web app with `VITE_TAUKEI_INSTALLATION_ID=central VITE_TAUKEI_STAFF_HOST=pos.example.org VITE_TAUKEI_CASH_LAB=synthetic` and run `CATALOG_TLS_TEST=yes CASH_BROWSER_TEST=yes STATION_BROWSER_TEST=yes bash tests/enroll.sh` in the prepared isolated test environment. Never distribute this bundle. A read-only comparison of payment, allocation, order and receipt records checks exact, short and excess counts. No physical drawer is opened or closed.

### Product publishing and shift rehearsal

The price editor also creates unavailable products, edits their categories and publishes or withdraws them. Publishing changes the active menu for new cashier and guest reads. The server rejects outdated category and availability revisions, records the owner and device in menu_changes and refuses publication of shared items. These changes target a fresh bootstrap. Existing databases require a separate migration before enabling this build.

The disposable three-sale test opens RM200 through `POST /api/v1/catalog/open` with the enrolled cashier certificate and staff token. In the synthetic web station, tick the explicit “Open a practice shift · synthetic cash only” option and enter the RM float; Android uses its own explicit opt-in and integer sen input, and production builds refuse practice opening. Only Central synthetic test mode accepts this command. Retry the identical shift ID and integer openingSen (0–99999999) after a lost response. A changed amount, another active shift or reuse after close returns 409. This is not manager authorization or live cash. The catalogue-only test without the cash lab still seeds a shift. RM60 tender less RM22.50 change yields RM37.50 sales and RM237.50 expected cash. The SQL supervisor fixture denies self-approval and inactive owners, models a one-sen discrepancy in either direction, and closes once on an exact count. Receipt recovery remains available. This is not the drawer API: `tests/rotate.sh` separately exercises real synthetic close, hold and resolution on installations A and B.

Daily history and CSV cover counter receipts, not table allocations. In the rotation fixture, RM15 counter plus RM85 table sales plus RM200 float equals RM300 expected drawer. Do not compare the whole till against the RM15 daily report.

Use one manager tab per installation. Before a drawer write the browser retains only the shift ID and event UUID in installation-specific local storage. After an interruption do not repeat the movement or clear storage. Sign back in, load that shift, independently verify the event in the authoritative ledger and recount before acknowledging. Acknowledgement only clears the local warning; it does not reverse a movement, resolve a variance or coordinate other devices. If the outcome cannot be verified, stop and escalate.

### Hardware transport and printer recovery

StationClient.hardware uses the Android station channel with a pre-provisioned non-exportable key. The station directory under Android noBackupFilesDir contains the exact staff host in host, the client certificate in till.crt and a dedicated trust anchor in ca.crt. The direct HTTPS API must serve TLS 1.3 and fixed-length replies. No release provisioning UI, private-key import or automatic fallback is provided. The signed till stays locked.

For synthetic printer checks use scripts/lan-station.mjs with a fixed site, LAN IP and one persistent local journal per printer. Create the journal only at initial setup. Paired practice requires a connected TCP socket before authorization. For standalone checks only, the explicit macOS mac-nc transport uses /usr/bin/nc on port 9100. Never switch transport automatically after an error. Reopen the same journal and call recover with the original target. Only a closed write can retry the stop acknowledgement. Claiming or writing requires manual inspection. Confirm paper only after checking the full reference and cut. Never remove the journal to bypass an unresolved attempt.

For synthetic macOS paired practice, explicitly select `transport: 'mac-connected'` when direct Node TCP is unavailable. This opens a single /usr/bin/nc connection to the fixed printer on port 9100 and requires its exact success message before reservation. A changed message blocks printing. Keep the existing journal and inspect interrupted attempts before further dispatch.

### Phase 2 practice dispatch

With the browser cash fixture enabled, tests/enroll.sh recovers the first receipt by authenticated POST after the queued event publishes. A separate read-only fixture query checks the sale against the current enrollment, shift, payment, allocation, receipt and outbox event. The practice adapter accepts this trusted snapshot and the kitchen projection together. It refuses mismatched identities, totals, quantities, stages and modifier names before generating either output.

POST /api/v1/catalog/dispatch requires requestId, shiftId and the recovered receiptId. A mismatch must leave the pair unclaimed.

The integration test simulates two printer routes. Each local write finishes before the stop acknowledgement is lost. Reopening the journal can finish the stop without writing again. Paper remains unverified. The simulation does not establish atomic delivery across printers, physical delivery, a production print queue or authority to settle cash. Never expose the fixture queries to the app role.

### Last check before a practice print

Use the Central LAN adapter's `practice(scope,pair,kind,consume,stop)` with
both journal copies, the generation anchor and a separate reservation store.
Before first use, call `provisionRetention(path)` from
`scripts/practice-retention.mjs` once on storage excluded from both the
station and API restore sets. Keep the returned ID in separate operator
configuration. On every start open `const retained = retention(path, id)`
and pass `{witness, anchor, retained}` to `lanStation`. Close the station
and then call `retained.close()` at shutdown. Keep all senders for this
installation on the same reservation history.

The caller supplies a trusted
projection, an authenticated consume callback and a stop acknowledgement.
For each document the till independently posts the six inspection fields
except observed to /api/v1/catalog/consume over mutual TLS. A successful
decision spends that attempt before the transport writes. A missing, denied
or mismatched reply requires investigation. Never retry or cache permission.

The reservation commits before the API call. A crash or denial can leave a
document reserved even if no paper emerged. Hold it for manual review. Never
provision a replacement store to clear a hold. If a restore also rolls back
the reservation store, the pinned ID cannot detect a stale copy of the same
database. Stop printing and reconcile the output before resuming.
Revocation after the decision cannot recall bytes. A second certificate does
not establish physical separation or prove that someone checked the paper.

### Practice paper inspection

The disposable cash lab accepts POST /api/v1/catalog/inspection with
`requestId`, `shiftId`, `kind` (receipt or kitchen), `target` (receipt UUID
or order UUID respectively), `orderNumber`, `attempt` (the per-document UUID from dispatch) and `observed` (complete, missing, partial,
duplicate or uncertain). The enrolling owner must authenticate separately
from the cashier using another enrolled certificate listed in practice_witnesses.
That device must lack print and price grants. The original till must retain its
print grant. Only consumed attempts in an open shift are eligible. The first observation for each document
is retained. Identical submissions return the original record. A conflict
requires manual review. The endpoint never sends bytes, clears a disputed
journal, reopens a claim, or changes the financial ledger. A reported
observation alone does not prove physical delivery. The attempt binds an observation to a dispatch. The server cannot independently verify the printer write or a physical witness.

In the synthetic build, open **Inspect practice print** on prices.html before signing into menu management. Price editing is independent. Export the JSON returned by `inspectionRecord(db, pair, kind, scope)` in scripts/practice-dispatch.mjs from the retained journal using the original dispatch response and the independent sale and event authority used for dispatch. Keep the journal and credentials private. Check the printed receipt reference or kitchen order number against the station log before submitting. If the response is lost, retry the same observation. Never reprint to resolve uncertainty.
