CREATE FUNCTION pg_temp.reconcile(counted bigint) RETURNS text LANGUAGE sql AS $$
WITH ledger AS (
  SELECT s.opening_float_sen, count(*) AS sales,
    sum(p.tendered_sen) AS tender, sum(p.change_sen) AS returned,
    sum(r.total_sen) AS receipts, sum(a.amount_sen) AS allocated,
    bool_and(o.total_sen=p.total_sen AND p.total_sen=r.total_sen AND
      r.total_sen=a.amount_sen AND c.status='paid' AND p.status='settled' AND
      p.method='cash' AND o.staff_id=s.staff_id AND c.staff_id=s.staff_id AND
      c.shift_id=s.id AND c.id=p.checkout_id AND c.order_id=o.id AND
      (x.result->>'receiptId') IS NOT DISTINCT FROM r.id::text AND
      (x.result->>'totalSen') IS NOT DISTINCT FROM r.total_sen::text) AS matched
  FROM shifts s JOIN orders o ON o.shift_id=s.id
    JOIN checkouts c ON c.id=o.checkout_id
    JOIN payments p ON p.sale_id=o.sale_id
    JOIN receipts r ON r.payment_id=p.id AND r.order_id=o.id
    JOIN payment_allocations a ON a.payment_id=p.id AND a.order_id=o.id
    JOIN practice_receipts x ON x.request_id::text=c.id AND x.site_id='central'
  WHERE s.id='morning' AND s.staff_id='clerk' AND s.outlet_id='outlet-central'
  GROUP BY s.opening_float_sen
)
SELECT CASE WHEN matched AND sales=3 AND tender=6000 AND returned=2250
    AND receipts=3750 AND allocated=receipts AND opening_float_sen=20000
    AND (SELECT count(*) FROM payments)=sales AND (SELECT count(*) FROM receipts)=sales
    AND (SELECT count(*) FROM orders)=sales AND (SELECT count(*) FROM payment_allocations)=sales
    AND (SELECT count(*) FROM practice_receipts)=sales
  THEN CASE WHEN counted=opening_float_sen+tender-returned THEN 'MATCH' ELSE 'HOLD' END
  ELSE 'INVALID' END
FROM ledger;
$$;
