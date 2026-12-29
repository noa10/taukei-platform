-- One row reserves both routes. No direct station access. A lost claim
-- response requires manual reconciliation, never a lease expiry or retry.
BEGIN;
ALTER TABLE station_devices ADD COLUMN print_enabled boolean NOT NULL DEFAULT false;
CREATE TABLE station_print_pairs (
  site_id text, request_id uuid,
  receipt_id uuid NOT NULL UNIQUE REFERENCES receipts,
  order_id uuid NOT NULL UNIQUE REFERENCES kitchen_tickets,
  event_id uuid NOT NULL UNIQUE REFERENCES outbox_events,
  claimed_at timestamptz,
  PRIMARY KEY(site_id,request_id),
  FOREIGN KEY(site_id,request_id) REFERENCES station_quotes
);
REVOKE ALL ON station_print_pairs FROM PUBLIC,taukei_app;
COMMIT;
