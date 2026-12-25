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
