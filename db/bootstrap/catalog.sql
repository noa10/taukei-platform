-- Explicitly published items and table labels only. No QR credentials or prices for settlement.
BEGIN;
CREATE TABLE outlet_products (
  outlet_id text REFERENCES outlets, product_id text REFERENCES menu_items,
  PRIMARY KEY(outlet_id,product_id)
);
CREATE TABLE dining_tables (
  outlet_id text REFERENCES outlets, label text CHECK(length(btrim(label)) BETWEEN 1 AND 32),
  PRIMARY KEY(outlet_id,label)
);
REVOKE ALL ON outlet_products,dining_tables FROM PUBLIC,taukei_app;
CREATE FUNCTION staff_catalog(site text, hostname text, actor text, version_no integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE scope jsonb;
BEGIN
  scope := taukei_auth_context(site,hostname,actor,version_no,NULL,clock_timestamp());
  RETURN jsonb_build_object(
    'installationId',site,'outletId',scope->>'outletId',
    'tables',COALESCE((SELECT jsonb_agg(label ORDER BY label)
      FROM dining_tables WHERE outlet_id=scope->>'outletId'),'[]'),
    'products',COALESCE((SELECT jsonb_agg(jsonb_build_object(
      'id',i.id,'name',i.name,'category',p.category,'priceSen',i.price_sen,
      'modifiers',COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'id',m.id,'name',m.name,'priceSen',m.price_sen) ORDER BY m.id)
        FROM product_modifiers pm JOIN modifiers m ON m.id=pm.modifier_id
        WHERE pm.product_id=i.id AND m.active),'[]')) ORDER BY i.id)
      FROM outlet_products p JOIN menu_items i ON i.id=p.product_id
      WHERE p.outlet_id=scope->>'outletId' AND i.active),'[]')
  );
END $$;
REVOKE ALL ON FUNCTION staff_catalog(text,text,text,integer) FROM PUBLIC;
-- Only station_command may expose this read model to the app role.
REVOKE ALL ON FUNCTION staff_catalog(text,text,text,integer) FROM taukei_app;
COMMIT;
