-- Read only. Include every payment so an extra payment also fails the drill.
SELECT json_build_object('site',l.site,'shift',l.shift_id,'channel',l.channel,
  'attempt',CASE WHEN l.channel='web' THEN l.payment_id::text ELSE p.checkout_id END,
  'amount',l.amount_sen,'receipts',CASE WHEN l.channel='web' THEN
    (SELECT json_agg(a.receipt ORDER BY a.ticket) FROM table_lab.allocations a
      WHERE a.site=l.site AND a.payment=l.payment_id)
    ELSE (SELECT json_agg(r.id) FROM receipts r WHERE r.payment_id=p.id) END)
FROM table_lab.ledger l
LEFT JOIN payments p ON l.channel='counter' AND p.id=l.payment_id
ORDER BY l.channel;
