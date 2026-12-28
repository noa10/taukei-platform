-- No changes during receipt lookup and print recovery, including sequence consumption.
SELECT jsonb_build_array(
  (SELECT jsonb_agg(to_jsonb(o) ORDER BY id) FROM orders o),
  (SELECT jsonb_agg(to_jsonb(p) ORDER BY id) FROM payments p),
  (SELECT jsonb_agg(to_jsonb(a) ORDER BY payment_id,order_id) FROM payment_allocations a),
  (SELECT jsonb_agg(to_jsonb(r) ORDER BY id) FROM receipts r),
  (SELECT jsonb_agg(to_jsonb(e) ORDER BY id) FROM outbox_events e),
  (SELECT jsonb_agg(to_jsonb(k) ORDER BY order_id) FROM kitchen_tickets k),
  (SELECT jsonb_build_array(last_value,log_cnt,is_called) FROM order_number_seq s),
  (SELECT jsonb_build_array(last_value,log_cnt,is_called) FROM receipt_number_seq s));
