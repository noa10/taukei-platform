-- Complete practice and financial state for read-only denial/readback checks.
SELECT jsonb_build_object(
  'practiceReceipts',coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY request_id) FROM practice_receipts r),'[]'),
  'practiceAbandonments',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY request_id) FROM practice_abandonments a),'[]'),
  'practiceAttempts',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY request_id,kind) FROM practice_attempts a),'[]'),
  'practiceWitnesses',coalesce((SELECT jsonb_agg(to_jsonb(w) ORDER BY fingerprint) FROM practice_witnesses w),'[]'),
  'practiceInspections',coalesce((SELECT jsonb_agg(to_jsonb(i) ORDER BY request_id,kind) FROM practice_inspections i),'[]'),
  'financial',jsonb_build_array(
    coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY to_jsonb(c)::text) FROM checkouts c),'[]'),
    coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY to_jsonb(c)::text) FROM checkout_requests c),'[]'),
    (SELECT jsonb_agg(to_jsonb(o) ORDER BY id) FROM orders o),
    coalesce((SELECT jsonb_agg(to_jsonb(i) ORDER BY to_jsonb(i)::text) FROM order_items i),'[]'),
    (SELECT jsonb_agg(to_jsonb(p) ORDER BY id) FROM payments p),
    (SELECT jsonb_agg(to_jsonb(a) ORDER BY payment_id,order_id) FROM payment_allocations a),
    (SELECT jsonb_agg(to_jsonb(r) ORDER BY id) FROM receipts r),
    (SELECT jsonb_agg(to_jsonb(e) ORDER BY id) FROM outbox_events e),
    (SELECT jsonb_agg(to_jsonb(k) ORDER BY order_id) FROM kitchen_tickets k),
    (SELECT jsonb_agg(to_jsonb(p) ORDER BY request_id) FROM station_print_pairs p),
    coalesce((SELECT jsonb_agg(to_jsonb(q) ORDER BY to_jsonb(q)::text) FROM station_quotes q),'[]')),
  'sequences',jsonb_build_array(
    (SELECT jsonb_build_array(last_value,log_cnt,is_called) FROM order_number_seq s),
    (SELECT jsonb_build_array(last_value,log_cnt,is_called) FROM receipt_number_seq s)));
