# Taukei expansion acceptance plan

Design only. Every track starts after TK-026 signed reconciliation and its own authorization. Within a track, complete rows in order. Record the exact build, policy version, before and after IDs, amounts in integer sen, actor, outlet, server time and redacted evidence for each run. Missing evidence leaves the case unverified. All quantities below are test inputs.

## Pickup · LNX2

Agree on slot duration, capacity unit, bulk threshold, guest identity recovery and cancellation cutoff with the outlet. Draft rule for review: use server time and reject at the cutoff. The server owns capacity and booking state. Web and Flutter read the same booking.

| Issue | Exercise | Required observation |
|---|---|---|
| [TK-027](https://github.com/noa10/taukei/issues/35) | Publish one approved slot with one place. Race guests A and B using different keys. Retry the winner after losing its response. | One booking and zero places left. Retry returns the same booking. Elapsed slot rejects. Bulk enquiry goes to manual review without a reservation. |
| [TK-028](https://github.com/noa10/taukei/issues/36) | B requests A’s status, history and cancellation. Race two owner cancellations before cutoff. On fresh bookings repeat at cutoff and one second later. | No foreign data or writes. One cancellation and one released place. Late requests leave capacity unchanged. |
| [TK-029](https://github.com/noa10/taukei/issues/37) | After separate customer build approval, book on Android and iOS with guest credentials. Try staff operations and another guest’s history. | Web shows one matching booking per accepted request. Neither client gains staff access or foreign data. Apple work remains paused. |
| [TK-030](https://github.com/noa10/taukei/issues/38) | Kill each client, change status on server, reopen history, cancel within policy and repeat from web. | Same booking and latest status restored. Web shows one cancellation and rejects the repeat. |

## Payments · ALT

Decide who verifies QR payments, how corrections are reviewed and whether Stripe or Billplz will supply the sandbox. Keep the three payment sources and platform billing distinct. No live activation.

| Issue | Exercise | Required observation |
|---|---|---|
| [TK-031](https://github.com/noa10/taukei/issues/39) | Guest claims RM85 paid. Unauthorized staff attempts confirmation, then authorized staff confirms twice. | Unpaid until verification. One RM85 staff-verified QR entry with actor and time. Zero drawer movement. Preserve correction history. |
| [TK-032](https://github.com/noa10/taukei/issues/40) | Send invalid signature, valid wrong amount, then delayed valid RM85 callback twice against a separate pending order. | First two cannot settle. One provider settlement after the valid callback. Compare provider and local payment IDs. |
| [TK-033](https://github.com/noa10/taukei/issues/41) | Request RM25 against that RM85, lose response and retry. Delay confirmation. After confirmation attempt RM60.01 more. | Pending until confirmed. One linked reversal, RM60 net locally and at provider. Reject excess. |

## Offline cash · MAC

Require offline approval, enrolled device, cash ceiling and an agreed table cache lifetime. Keep durable local keys and original table revisions through replay.

| Issue | Exercise | Required observation |
|---|---|---|
| [TK-034](https://github.com/noa10/taukei/issues/42) | Cut power after accepting a new RM15 takeaway and RM85 eligible cached table. Try unprepared device, stale table, ticket edit, electronic payment and booking. | Both accepted records survive with original keys and RM100 total. Denied requests add no queued work. |
| [TK-035](https://github.com/noa10/taukei/issues/43) | Change table online while offline. Reconnect twice, losing the first acknowledgment. | RM15 posted once, RM85 quarantined. Block close until audited resolution. Preserve server changes. In a clean repeat both post once for RM100. |

## Multiple outlets · MAC

Agree on permissions, business-day boundaries and export access. Scope every record by merchant and outlet before using local IDs.

| Issue | Exercise | Required observation |
|---|---|---|
| [TK-036](https://github.com/noa10/taukei/issues/44) | Reuse ticket 7 in outlets A and B and another merchant. Test A-only reads, writes, event stream and exports. Revoke A during the session. | Only A accessible before revocation. Deny subsequent operations and event delivery immediately after revocation. |
| [TK-037](https://github.com/noa10/taukei/issues/45) | For one business day seed A RM85, B RM15, foreign RM99 and next-day A RM1 at the boundary. Compare authorized reports and CSV. | A+B manager sees RM100 with two distinct tickets. Exclude RM99 and RM1. Deny consolidation to A-only staff. |

## Additional failure cases from team review

- Pickup — drop a committed cancellation response and switch accounts after cold restart. Hide cached history from the second account. Recover the original result only for the owner without releasing another place. Reject reuse of the booking key with a different slot.
- Payments — a browser redirect alone leaves the order unpaid. Vary account, environment, checkout, currency and amount by one sen where applicable. Reject mismatches even with a valid signature. Reserve pending refunds against the refundable balance. Race two RM50 requests against RM85 and allow at most one.
- Offline — roll the clock back and revoke the device while disconnected. Remote revocation cannot be observed immediately offline. Require a bounded offline grant, hold unverifiable work and deny stale authority on reconnect. Agree the expiry and provisional receipt wording before use.
- Outlets — test commit before and after revocation. Preserve earlier authorized writes and reject writes after revocation. Compare reports at a common snapshot with held amounts shown separately.

## PostgreSQL pickup rehearsal

Run `bash tests/pickup-lab.sh` from the repository root with PostgreSQL 18 tools on PATH as a non-root user. The script creates a private Unix socket and disposable cluster. Failures retain diagnostics under /tmp. Never load the fixture into an existing database.

The fixture uses READ COMMITTED and a shared booking and cancellation cutoff for testing. Each request consumes one place. Guest IDs and the bulk flag are simulated inputs. A real service must derive those from verified identity and outlet policy. A retry returns the original reservation ID even after cancellation. It does not reinstate the place. The test holds rows until both clients are blocked (same-key retries can wait on the advisory lock) and then releases them, including a deadline change while waiting.

## Guest web rehearsal

After a frozen pnpm install, run `bash tests/pickup-lab.sh --web` with Chrome and PostgreSQL 18 tools installed. This starts a loopback HTTP fixture and two isolated Chrome sessions against a fresh PostgreSQL cluster. No merchant API, real outlet or external booking is involved.

The browser displays available synthetic slots and the current guest's history. The server derives the guest from an opaque session cookie. Requests also carry a per-session scope so a retry cannot silently change owners. A lost reply keeps the original request key in tab storage across reload. Losing the cookie blocks replay and requires manual follow-up. These are temporary test identities. Account recovery, actual slot times and operator policy remain open.

## Flutter guest rehearsal

In tests/pickup/flutter run `flutter pub get`, `flutter analyze` and `flutter test`. The screen accepts the guest client's run method as its request callback. From the repository root run `bash tests/pickup-lab.sh --mobile` with Dart, Chrome, frozen workspace dependencies and PostgreSQL 18 utilities.

The widget test uses a simulated transport. The integration test launches fresh Dart processes with the same private scratch journal, deliberately discards committed replies and transfers a synthetic session to Chrome for comparison. The journal contains temporary test credentials. Keep it inside the disposable lab. This does not verify device storage, real account recovery or a signed customer build.
