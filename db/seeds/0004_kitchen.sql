-- Synthetic kitchen operator. Existing staff authentication, no cash shift,
-- no manager rights. Grant access only to the explicitly bound installation.
INSERT INTO staff(id, display_name, role, active) VALUES ('staff-kitchen-a','Synthetic Cook','cashier',true);
INSERT INTO outlet_memberships(staff_id,outlet_id,role,active)
  VALUES ('staff-kitchen-a','outlet-synthetic','cashier',true);
INSERT INTO kitchen_access(installation_id, merchant_id, outlet_id, staff_id)
SELECT installation_id, merchant_id, outlet_id, 'staff-kitchen-a'
FROM installations WHERE installation_id=:'site' AND outlet_id='outlet-synthetic';
