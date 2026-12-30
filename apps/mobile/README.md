# Tauke merchant checkout recovery

Synthetic Flutter debug client for the TK-004 checkout recovery slice. Debug
builds target loopback installation `a` or `b`. Release builds show no approved
test installation.

The till saves one immutable checkout attempt, including its original key,
body, installation, merchant, outlet and cashier scope, in SQLite with a
compare-and-swap write when the cashier selects **Prepare checkout**. Only
then does the till request and verify a matching server-side prepared intent before prompting for cash. See CHECKOUT-INTENTS.md for the audited no-cash release workflow. A restart during handover permits lookup
only, even if no POST was sent. Confirming cash atomically replaces the
prepared record with a cash-confirmed marker before transmission. A hold
based on the old prepared state cannot overwrite that claim. The claim
does not prove the server received the request. A successful POST saves a candidate receipt.
The till shows Paid only after an authenticated GET for this checkout matches
the entire saved receipt. A mismatch preserves the candidate across restarts
and prevents resend. A recorded conflict requires manager reconciliation
even if a later lookup matches. This debug client cannot release that hold. If no response was saved, the GET supplies the receipt.
After a restart or storage
failure, the till requires sign-in and looks up the saved checkout. It never
automatically sends a second POST. Only the session that created the attempt
can offer one explicit resend of the identical request after an authenticated
lookup returns `CHECKOUT_NOT_FOUND` and the matched intent is still prepared. A committed or contradictory intent stays held; an unexpected paid receipt before cash confirmation is durable conflict evidence, not a Paid screen. After a resend, restart or reauthentication, a
missing result puts the sale on reconciliation hold. The cashier can check
again for the original receipt but cannot resend or collect a new payment.
Wrong installation, corrupt storage, a missing database with its initialization marker intact, conflicts and mismatched receipts fail closed. Complete app-data loss (including the initialization marker) is a separate device recovery/reconciliation gate.

Within the app’s single UI isolate, only one register can resolve a checkout
or show its paid receipt at a time. A competing register must reopen the
journal and sign in again. An outstanding request keeps ownership through
disposal until it finishes. A nonblocking file lock also excludes other
processes opening the same journal until close or process exit. Other devices
have separate journals. Use one UI isolate per process.

Preparing a sale checks the signed-in cashier’s open shift before showing cash
instructions. After payment, record change only after verifying handover. The
receipt and acknowledgement survive restart until New sale clears the slot.
Missing acknowledgement is uncertain. Never give change twice. If the shift
closes after preparation, the server still checks authority at sale creation.
Manager confirmation does not override conflicting local evidence.

## Offline checks

From `apps/mobile`:

```sh
flutter pub get --offline
flutter analyze --no-pub
flutter test --no-pub
```

Debug driver builds for the synthetic tests:

```sh
flutter build apk --debug --no-pub -t test_driver/merchant.dart --dart-define=TAUKEI_INSTALLATION=b
flutter build ios --debug --simulator --no-codesign --no-pub -t test_driver/merchant.dart
```

`test_driver/merchant.dart` enables the Flutter driver extension for test
builds only. It is not an entrypoint for a shipped release.

## Live synthetic response-loss check

From the repository root, after building the API:

```sh
node scripts/native.mjs up --mobile-proof
```

`--mobile-proof` keeps the disposable A/B stacks running and adds two
loopback-only proxies at `http://127.0.0.1:3181` (installation A) and
`http://127.0.0.1:3182` (installation B). Each proxy forwards to the real
synthetic API at 3101 or 3102. A successful sale POST commits in PostgreSQL,
the proxy checks the order, payment, allocation, receipt, outbox event and
checkout-request counts, and then drops only that response. A lookup GET must
return the original response with all six counts unchanged. The proxy binds
only to `127.0.0.1` and exists only in this test command.

Point the app under test at the appropriate proof port. On an iOS Simulator,
use an isolated SSH loopback forward to the disposable fixtures. On an Android
emulator, add loopback `adb reverse` mappings for the API port plus the driver
forward used by `test_driver/recovery.dart`. Supply each installation's
short-lived `cashier.token` to the driver on stdin. Never print the token or
check the test token file into source control.

For each virtual device:

1. Clean the app container, install the driver build for the matching
   installation and launch it.
2. Run `test_driver/recovery.dart` with `submit`. Confirm the fixture logged
   one committed sale and dropped its response, then confirm the screen says
   `Checking payment` and offers no new collection.
3. Force-stop the app and reboot the simulator or emulator. Relaunch and run
   the driver with `recover`. Sign in with the original synthetic cashier
   token and confirm the same receipt ID, RM15 paid, RM20 tendered and RM5
   change. The fixture must log the GET recovery with unchanged counts.

These checks cover virtual devices and synthetic loopback data. Signed
physical Android and iPhone builds, hardware-backed credential storage,
production TLS/network conditions, real staff accounts and a manager
reconciliation UI remain separate acceptance work.

### Interrupted response classification

The response-loss drill above allows the app to record a network failure
before shutdown. A process killed while the POST is still awaiting a result
leaves a protective conflict marker instead. To exercise that boundary, run
`flutter test test/register_test.dart --plain-name "interrupted POST"` from
`apps/mobile`. The test restores a serialized journal twice with the original
checkout ID and idempotency key. Even a successful receipt lookup on each
restart must leave the sale held.

Keep the till and its journal intact. Do not collect again, give change,
clear app data or start a replacement sale. Ask the manager to compare the
original checkout, receipt and payment against the observed cash handover.
Record discrepancies for investigation. A drawer variance resolution does
not clear this checkout. There is no supported manual unlock in this drill.

### Android release pair preflight

From the repository root, put Android SDK build-tools (`aapt`, `apksigner`), command-line tools (`apkanalyzer`), Python 3.8+ and OpenSSL on PATH. Supply the independently approved public certificate SHA-256 as 64 hex characters.

```sh
export APPROVED_PREVIOUS_SHA256 APPROVED_CANDIDATE_SHA256
bash scripts/android-release.sh "$APPROVED_CERT_SHA256" previous.apk candidate.apk
```

The wrapper runs `tests/android-release-pair.sh` on private snapshots and inspects both packaged manifests. Each application must explicitly set `android:allowBackup="false"`. Omit `android:testOnly` and `android:debuggable` or set them to literal `false`. A failed inspection, ambiguous application or changed input fails the check. Require exit status zero. Run `bash scripts/android-release.test.sh` and `bash tests/android-release-pair.test.sh` for regression coverage with simulated SDK output.

Set both artifact variables to lowercase SHA-256 values from independently approved build records tied to the two source revisions. Record the source revisions and output hashes. Both APKs must have the merchant application ID, increasing version codes, no debug flag, verified v2 or v3 signatures and the same approved certificate. This check cannot authorize distribution or qualify a signer rotation. It never loads signing keys or installs a package.

Release register access stays disabled. Before enabling it, qualify enrolled TLS without an HTTP fallback and test in-place upgrades, revoked enrollment, interrupted checkout lookup and lost local storage with two supported builds. Never reset storage to bypass a custody hold.
