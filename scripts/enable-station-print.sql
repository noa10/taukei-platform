-- Run as installation administrator with psql -X -v site=... -v owner=... -v pin=...
-- A certificate fingerprint identifies a specific already enrolled station.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path=pg_catalog,public,pg_temp;
CREATE TEMP TABLE approved_station ON COMMIT DROP AS
SELECT d.site_id,d.fingerprint
FROM station_devices d
JOIN installations i ON i.installation_id=d.site_id AND i.outlet_id=d.outlet_id
JOIN outlets o ON o.id=i.outlet_id AND o.merchant_id=i.merchant_id
JOIN merchants merchant ON merchant.id=i.merchant_id
JOIN outlet_memberships m ON m.staff_id=d.enrolled_by AND m.outlet_id=d.outlet_id
JOIN staff s ON s.id=m.staff_id
WHERE i.active AND d.site_id=:'site' AND d.fingerprint=:'pin'
  AND NOT d.revoked AND NOT d.print_enabled AND d.enrolled_at IS NOT NULL
  AND d.enrolled_by=d.authorized_owner AND d.enrolled_by=:'owner'
  AND m.active AND m.role='owner' AND s.active AND s.role='owner'
  AND o.active AND merchant.active
FOR UPDATE OF d FOR SHARE OF m,s,i,o,merchant;
DO $$
BEGIN
  UPDATE station_devices d SET print_enabled=true FROM pg_temp.approved_station a
    WHERE d.site_id=a.site_id AND d.fingerprint=a.fingerprint;
  IF NOT FOUND THEN RAISE EXCEPTION 'Station not eligible for printing'; END IF;
END $$;
COMMIT;
