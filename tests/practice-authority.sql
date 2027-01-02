-- Independent, read-only lookup in the disposable cluster. Never grant these joins to the app.
SELECT jsonb_build_object('sale',pr.result,'eventId',e.id,'createdAt',
  to_char(o.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'))
FROM practice_receipts pr
JOIN station_quotes q USING(site_id,request_id)
JOIN station_devices d USING(site_id,fingerprint)
JOIN shifts s ON s.id=q.shift_key AND s.staff_id=q.actor_id AND s.outlet_id=d.outlet_id
JOIN orders o ON o.checkout_id=q.request_id::text AND o.shift_id=s.id
  AND o.staff_id=s.staff_id AND o.outlet_id=s.outlet_id AND o.status='paid'
JOIN payments p ON p.sale_id=o.sale_id AND p.checkout_id=o.checkout_id
  AND p.status='settled' AND p.method='cash' AND p.total_sen=o.total_sen
JOIN payment_allocations a ON a.payment_id=p.id AND a.order_id=o.id AND a.amount_sen=o.total_sen
JOIN receipts r ON r.payment_id=p.id AND r.order_id=o.id AND r.total_sen=o.total_sen
JOIN kitchen_tickets k ON k.order_id=o.id AND k.outlet_id=o.outlet_id
  AND k.merchant_id=o.merchant_id AND k.installation_id=q.site_id
JOIN station_print_pairs j ON j.site_id=pr.site_id AND j.request_id=pr.request_id
  AND j.order_id=o.id AND j.receipt_id=r.id
JOIN outbox_events e ON e.id=j.event_id AND e.sale_id=o.sale_id AND e.order_id=o.id
  AND e.status='published' AND e.revision=1 AND e.topic='order.updated'
WHERE pr.site_id='central' AND q.request_id=:'rid'::uuid AND q.actor_id='clerk'
  AND q.fingerprint=:'pin' AND NOT d.revoked AND d.enrolled_at IS NOT NULL
  AND s.closed_at IS NULL
  AND pr.result @> jsonb_build_object('orderId',o.id,'orderNumber',o.order_number::text,
    'receiptId',r.id,'saleId',o.sale_id,'totalSen',o.total_sen,
    'tenderedSen',p.tendered_sen,'changeSen',p.change_sen);
