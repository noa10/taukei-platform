# Sourced only by bakaris-shift-close-journey.sh --typed-day, after its isolated
# opening-enabled PostgreSQL/mTLS fixture has authenticated the cashier.
typed_day(){
  [[ $mode == --typed-day && ${TAUKEI_OPENING_EVIDENCE:-} == enabled && $INSTALLATION_ID == bakaris-synthetic ]]
  [[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
  timeout -k 5 60 bash -c 'cd apps/web && pnpm exec node tests/station-typed-day.mjs "$1" "$2"' bash "$scratch" "$port"
  local sale business_date order_id receipt_id total revision stage event_id order_count
  local expected_state
  expected_state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts),(SELECT count(*) FROM practice_opening_intents),(SELECT count(*) FROM orders),(SELECT count(*) FROM checkouts),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts),(SELECT count(*) FROM payment_allocations),(SELECT count(*) FROM practice_receipts),(SELECT count(*) FROM kitchen_tickets),(SELECT count(*) FROM outbox_events),(SELECT sum(total_sen) FROM payments),(SELECT sum(amount_sen) FROM payment_allocations)")
  [[ $expected_state == '1|1|3|3|3|3|3|3|3|3|3750|3750' ]] || { echo "Unexpected typed day state: $expected_state" >&2; return 1; }
  [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM shifts WHERE id='typed-day' AND opening_float_sen=20000 AND closed_at IS NULL") == 1 ]]
  # Independently bind each returned browser sale to its exact persisted receipt,
  # order, checkout, payment, allocation, device quote and line total.
  while IFS= read -r sale; do
    [[ $(psql -XAt -v ON_ERROR_STOP=1 -v sale="$sale" -v pin="$pin" <<'SQL'
SELECT count(*) FROM practice_receipts pr
JOIN station_quotes q ON q.site_id=pr.site_id AND q.request_id=pr.request_id
JOIN orders o ON o.id=(pr.result->>'orderId')::uuid AND o.shift_id=q.shift_key AND o.staff_id=q.actor_id
JOIN checkouts c ON c.id=o.checkout_id AND c.order_id=o.id AND c.status='paid'
JOIN payments p ON p.sale_id=o.sale_id AND p.checkout_id=c.id
JOIN receipts r ON r.id=(pr.result->>'receiptId')::uuid AND r.order_id=o.id AND r.payment_id=p.id
JOIN payment_allocations a ON a.payment_id=p.id AND a.order_id=o.id
WHERE pr.result=:'sale'::jsonb AND pr.site_id='bakaris-synthetic'
 AND pr.request_id=(pr.result->>'requestId')::uuid AND q.fingerprint=:'pin'
 AND q.actor_id='clerk-bakaris-synthetic' AND q.shift_key='typed-day'
 AND o.outlet_id='outlet-bakaris-synthetic' AND o.merchant_id='merchant-bakaris-synthetic'
 AND o.total_sen=(pr.result->>'totalSen')::integer AND p.total_sen=o.total_sen
 AND r.total_sen=o.total_sen AND a.amount_sen=o.total_sen
 AND p.tendered_sen=2000 AND p.change_sen=2000-o.total_sen AND p.status='settled' AND p.method='cash'
 AND (SELECT sum(line_total_sen) FROM order_items item WHERE item.order_id=o.id)=o.total_sen;
SQL
) == 1 ]]
    order_id=$(jq -r .orderId <<<"$sale")
    receipt_id=$(jq -r .receiptId <<<"$sale")
    total=$(jq -r .totalSen <<<"$sale")
    printf 'Independent receipt/order/checkout/payment/allocation/lines %s %s %s sen\n' "$order_id" "$receipt_id" "$total"
  done < <(jq -c '.[]' "$scratch/typed-day-sales.json")
  business_date=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT min(business_date) FROM orders HAVING count(DISTINCT business_date)=1")
  [[ -n $business_date ]]
  node --input-type=module >"$scratch/manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',1));
JS
  request 403 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" cashier
  request 200 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" manager
  cp "$scratch/response" "$scratch/typed-day-report.json"
  request 200 client pos.bakaris-synthetic.test "/reports/sales.csv?businessDate=$business_date" manager
  cp "$scratch/response" "$scratch/typed-day-report.csv"
  node - "$scratch" "$business_date" <<'JS'
const assert=require('node:assert/strict'),fs=require('node:fs');const [dir,date]=process.argv.slice(2);
const read=name=>fs.readFileSync(`${dir}/${name}`,'utf8');const sales=JSON.parse(read('typed-day-sales.json')),report=JSON.parse(read('typed-day-report.json'));
assert.equal(report.businessDate,date);assert.equal(report.saleCount,3);assert.equal(report.totalSen,3750);assert.equal(report.tenderedSen,6000);assert.equal(report.changeSen,2250);
assert.equal(report.transactions.length,3);
const rows=read('typed-day-report.csv').trim().split(/\r?\n/);assert.equal(rows.shift(),'order_id,receipt_id,order_number,business_date,payment_method,total_sen,tendered_sen,change_sen,status,paid_at,cashier_id');assert.equal(rows.length,3);
for(const sale of sales){const row=report.transactions.find(t=>t.receiptId===sale.receiptId);assert.ok(row);assert.equal(String(row.orderNumber),String(sale.orderNumber));assert.equal(row.totalSen,sale.totalSen);assert.equal(row.tenderedSen,2000);assert.equal(row.changeSen,2000-sale.totalSen);assert.equal(row.cashierId,'clerk-bakaris-synthetic');
 const cells=rows.map(r=>r.split(',')).find(r=>r[1]===sale.receiptId);assert.ok(cells);assert.deepEqual(cells.slice(0,9),[sale.orderId,sale.receiptId,String(sale.orderNumber),date,'cash',String(sale.totalSen),'2000',String(2000-sale.totalSen),'settled']);assert.equal(cells[10],'clerk-bakaris-synthetic');}
console.log('Manager JSON and CSV independently matched 3 exact receipt IDs, order numbers and CSV order IDs, RM37.50 sales, RM60 tender, RM22.50 change');
JS
  export WORKER_HEARTBEAT="$scratch/worker.heartbeat"
  start_child worker node apps/api/dist/worker.js >"$scratch/worker.log" 2>&1
  typed_wait_stage(){
    local target=$1 rev=$2 want=$3 event=${4:-}
    for _ in {1..50}; do
      kill -0 "$worker" 2>/dev/null || return 1
      request 200 client pos.bakaris-synthetic.test /kitchen/tickets auth
      if jq -e --arg order "$target" --argjson rev "$rev" --arg stage "$want" --arg event "$event" \
        '.installationId=="bakaris-synthetic" and .outletId=="outlet-bakaris-synthetic" and (.tickets|map(select(.orderId==$order and .revision==$rev and .stage==$stage and ($event=="" or .eventId==$event)))|length==1)' "$scratch/response" >/dev/null; then return 0; fi
      sleep .2
    done
    return 1
  }
  while IFS= read -r order_id; do
    typed_wait_stage "$order_id" 1 queued
    for revision in 1 2; do
      printf '{"revision":%s}' "$revision" >"$scratch/advance.json"
      request 202 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
      event_id=$(jq -er .eventId "$scratch/response")
      if [[ $revision == 1 ]]; then stage=preparing; else stage=ready; fi
      typed_wait_stage "$order_id" "$((revision+1))" "$stage" "$event_id"
      request 409 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
    done
    [[ $(psql -XAt -v ON_ERROR_STOP=1 -v order="$order_id" <<'SQL'
SELECT string_agg(revision::text||':'||status||':'||attempts,',' ORDER BY revision) FROM outbox_events WHERE order_id=:'order'::uuid;
SQL
) == '1:published:1,2:published:1,3:published:1' ]]
  done < <(jq -r '.[].orderId' "$scratch/typed-day-sales.json")
  request 200 client pos.bakaris-synthetic.test /kitchen/tickets auth
  jq -e '.tickets|length==3 and all(.stage=="ready" and .revision==3)' "$scratch/response" >/dev/null
  [[ -f $WORKER_HEARTBEAT ]]
  echo 'Three exact kitchen orders queued -> preparing -> ready, revision 3, nine published events with attempts=1'
  # No drawer movements in this synthetic profile. Float and authoritative cash
  # sales are distinct; manager records immutable count on a separate credential.
  printf '%s' '{"eventId":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","countedSen":23750}' >"$scratch/body"
  request 409 client pos.bakaris-synthetic.test /synthetic/shifts/typed-day/close cashier -X POST --json "$scratch/body"
  request 201 client pos.bakaris-synthetic.test /synthetic/shifts/typed-day/close manager -X POST --json "$scratch/body"
  cp "$scratch/response" "$scratch/typed-balanced.json"
  jq -e '.shiftId=="typed-day" and .openingSen==20000 and .cashSalesSen==3750 and .expectedSen==23750 and .countedSen==23750 and .varianceSen==0 and .state=="balanced"' "$scratch/response" >/dev/null
  request 201 client pos.bakaris-synthetic.test /synthetic/shifts/typed-day/close manager -X POST --json "$scratch/body"
  cmp "$scratch/typed-balanced.json" "$scratch/response"
  # A separate zero-sale shift demonstrates simulated variance hold. Never edit
  # the balanced decision or use a second count to overwrite it.
  request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
  jq '{intentId:"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",shiftId:"typed-variance",openingSen:20000,expectedScope:del(.schemaVersion,.openingEvidenceEligible)}' "$scratch/response" >"$scratch/body"
  request 200 client pos.bakaris-synthetic.test /catalog/opening cashier -X POST --json "$scratch/body"
  jq -e '.status=="open" and .decision=="COMMITTED"' "$scratch/response" >/dev/null
  printf '%s' '{"eventId":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","countedSen":19999}' >"$scratch/body"
  request 201 client pos.bakaris-synthetic.test /synthetic/shifts/typed-variance/close manager -X POST --json "$scratch/body"
  jq -e '.shiftId=="typed-variance" and .openingSen==20000 and .cashSalesSen==0 and .expectedSen==20000 and .countedSen==19999 and .varianceSen== -1 and .state=="hold"' "$scratch/response" >/dev/null
  printf '%s' '{"eventId":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","countedSen":20000}' >"$scratch/body"
  request 409 client pos.bakaris-synthetic.test /synthetic/shifts/typed-variance/close manager -X POST --json "$scratch/body"
  [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE closed_at IS NOT NULL),(SELECT count(*) FROM practice_opening_intents),(SELECT count(*) FROM orders),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts),(SELECT count(*) FROM payment_allocations),(SELECT count(*) FROM synthetic_shift_counts),(SELECT sum(total_sen) FROM payments),(SELECT count(*) FROM outbox_events WHERE status='published')") == '2|2|3|3|3|3|2|3750|9' ]]
  echo 'Synthetic count only: RM200 + RM37.50 = RM237.50 balanced; separate RM199.99 count held against RM200 expected; conflicting count refused. No physical reconciliation.'
}
