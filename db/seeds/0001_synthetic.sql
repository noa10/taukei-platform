-- Synthetic fixtures only. Prices are integer Malaysian sen.
INSERT INTO staff (id, display_name, role, active) VALUES
  ('staff-cashier-a', 'Synthetic Cashier A', 'cashier', true),
  ('staff-manager-a', 'Synthetic Manager A', 'manager', true),
  ('staff-revoked-a', 'Synthetic Revoked A', 'cashier', false);

INSERT INTO shifts (id, staff_id, opened_at, opening_float_sen) VALUES
  ('shift-synthetic-001', 'staff-cashier-a', '2026-12-18T16:00:00Z', 20000);

INSERT INTO menu_items (id, name, price_sen) VALUES
  ('nasi-lemak-ayam', 'Nasi Lemak Ayam', 1200),
  ('teh-ais', 'Teh Ais', 500);

INSERT INTO modifiers (id, name, price_sen) VALUES
  ('extra-ayam', 'Extra Ayam', 300);

INSERT INTO product_modifiers (product_id, modifier_id) VALUES
  ('nasi-lemak-ayam', 'extra-ayam');
