# Payment rehearsal · TK-031–033

Run `pnpm install --frozen-lockfile` then `node --test tests/payments/ledger.test.mjs` with Node 24 or newer. Each test uses a private temporary SQLite file. Stripe is a development dependency used only for local signature generation and verification. No network calls or real credentials are required.

- Staff QR claims remain unpaid until an outlet-matched fixture actor verifies. A mistaken confirmation can be flagged without changing the original evidence. Reports expose staff QR and provider amounts separately. No cash or software billing ledger is connected.
- The simulated connected account sends MYR test events. Both event identity and payment identity are checked. A delayed event must have a fresh signature. Reused IDs with different payloads are rejected.
- Refund keys reserve integer sen until a matching successful callback. Failed or missing confirmations remain held for review. RM85 less RM25 yields RM60 confirmed net. Two workers compete for RM50 each against RM85.

Before acceptance, verify real staff authorization and review procedures, pilot sign-off, provider selection and sandbox access. Compare settlement with an independent provider export and test actual retry and failure handling. Fixture amounts cannot establish provider parity. No live activation.
