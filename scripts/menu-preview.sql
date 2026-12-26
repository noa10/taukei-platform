-- Owner-operated diagnostic for one disposable installation. No staff endpoint.
BEGIN READ ONLY;
SELECT jsonb_build_object(
  'currency','MYR','checkoutEnabled',false,
  'items',coalesce(jsonb_agg(jsonb_build_object(
    'id',p.id,'name',p.name,'priceSen',p.price_sen,'available',p.active,
    'modifiers',coalesce((
      SELECT jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,
        'priceSen',m.price_sen,'available',p.active AND m.active) ORDER BY m.id)
      FROM product_modifiers pm JOIN modifiers m ON m.id=pm.modifier_id
      WHERE pm.product_id=p.id
    ),'[]'::jsonb)
  ) ORDER BY p.id),'[]'::jsonb)
) FROM menu_items p;
COMMIT;
