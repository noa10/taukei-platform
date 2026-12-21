# TK-011 reconnect preparation

Run `node tests/kitchen/reconnect.test.mjs` on Node 22 or 24. The model is a proposed contract for a future integration test. It simulates the authenticated connection, revocation and snapshot. Revision 2 is synthetic. The existing worker logs revision 1 after claiming a committed outbox row. Logging alone does not deliver to a kitchen.

## Remaining integration checks

1. Verify a rolled-back sale produces no notification. Match the paid event ID, order ID and revision to the committed outbox. Bind subscriptions to the authenticated installation and outlet on the server.
2. Disconnect, change the order, reconnect and buffer live events while fetching an authorized REST snapshot. Apply the highest revision per order. Test stale snapshot after newer live event, duplicate delivery and delayed frames from an old connection.
3. Reject a foreign subscription before sending data. Revoke an idle session and verify the server closes it without waiting for another order. Clear cached tickets on access loss.
4. Assert one current ticket and compare actual database payment and print counts before and after replay. Send no automatic print or payment command on refresh. Capture the two installation IDs and revision evidence without credentials.
