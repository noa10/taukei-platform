-- Separate synthetic principal. Never seed a witness on a live installation.
INSERT INTO staff(id,display_name,role,active) VALUES('staff-witness-a','Synthetic Witness','owner',true);
INSERT INTO outlet_memberships(staff_id,outlet_id,role,active)
  VALUES('staff-witness-a','outlet-synthetic','owner',true);
