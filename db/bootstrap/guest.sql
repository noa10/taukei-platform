BEGIN;
CREATE ROLE taukei_guest NOLOGIN NOINHERIT;
CREATE TABLE guest_tables (
  outlet_id text, label text, site_id text NOT NULL REFERENCES installations,
  guest_host text NOT NULL, token_hash bytea UNIQUE NOT NULL CHECK(octet_length(token_hash)=32),
  expires_at timestamptz NOT NULL, revoked boolean NOT NULL DEFAULT false,
  issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(outlet_id,label),
  FOREIGN KEY(outlet_id,label) REFERENCES dining_tables ON DELETE CASCADE
);
REVOKE ALL ON guest_tables FROM PUBLIC,taukei_guest,taukei_app;
-- One current capability per table. Replacing the digest invalidates old links.
CREATE FUNCTION guest_menu(site text, hostname text, digest bytea)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
  SELECT jsonb_build_object('table',g.label,'outlet',o.name,'currency','MYR',
    'items',COALESCE((SELECT jsonb_agg(jsonb_build_object('name',m.name,'priceSen',m.price_sen)
      ORDER BY m.id) FROM outlet_products p JOIN menu_items m ON m.id=p.product_id
      WHERE p.outlet_id=g.outlet_id AND m.active),'[]'))
  FROM guest_tables g JOIN installations i ON i.installation_id=g.site_id AND i.outlet_id=g.outlet_id
  JOIN outlets o ON o.id=i.outlet_id AND o.merchant_id=i.merchant_id
  JOIN merchants b ON b.id=i.merchant_id
  WHERE g.site_id=site AND g.guest_host=hostname AND g.token_hash=digest
    AND NOT EXISTS (SELECT FROM installations WHERE allowed_host=hostname)
    AND NOT g.revoked AND g.issued_at<=clock_timestamp() AND g.expires_at>clock_timestamp() AND i.active AND o.active AND b.active
$$;
REVOKE ALL ON FUNCTION guest_menu(text,text,bytea) FROM PUBLIC,taukei_app;
GRANT EXECUTE ON FUNCTION guest_menu(text,text,bytea) TO taukei_guest;
COMMIT;
