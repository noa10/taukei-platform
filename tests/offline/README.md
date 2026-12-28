# TK-034 and TK-035 offline cash rehearsal

Run `python3 -B tests/offline/test_cash.py -v` from the repository root. Python standard library only. Each run creates disposable device and server SQLite databases for a single outlet, device and shift.

The fixture starts unapproved and unprepared. Tests use a proposed RM100 per-order ceiling, synthetic clock ticks, device expiry at 100 and a single-use cached table expiring at 50. These values are examples. The highest observed capture time survives rejected transactions. This cannot detect a frozen clock or a restored device image.

The crash tests exit a subprocess during a local write, after local commit and after remote commit before acknowledgment. Reconnection compares the original key and payload. Changed table revisions stay held. A simulated supervisor may document a separate cash sale without editing the newer server table. Actual disposition rules need operator approval. Reconciliation compares all keys, amounts, revisions and states and checks the review record. It is a point-in-time check, not a concurrent production close.

No live device, real cash, authentication, trusted hardware clock, network transport or production database is involved. A process exit does not simulate physical power loss. Pilot sign-off, offline policy approval and physical qualification remain outstanding.
