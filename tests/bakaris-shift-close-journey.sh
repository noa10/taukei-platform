#!/usr/bin/env bash
set -euo pipefail
# Validate dependencies before scrubbing the environment; TAUKEI_PG_BIN is
# validated and prepended to PATH so the env -i re-exec preserves it.
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$script_dir/synthetic-preflight.sh"
require_synthetic_pg_tools
# Re-exec without inherited PostgreSQL, proxy, TLS, or application configuration.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  exec env -i PATH="$PATH" HOME="$HOME" LC_ALL=C bash -c 'script=$1; shift; source "$script" "$@"' bash "$0" "$@"
fi
mode=${1:-legacy}
[[ $# -le 1 && ( $mode == legacy || $mode == --typed-day ) ]] || exit 2
if [[ $mode == --typed-day ]]; then require_synthetic_browser_tools; fi
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
scratch=$(mktemp -d /tmp/bakaris-http.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'printf "HTTP test failed at line %s\n" "$LINENO" >&2' ERR
export PGHOST="$scratch" PGPORT=5432 PGUSER="$(id -un)" PGDATABASE=postgres
initdb -D "$scratch/db" -A trust --no-locale -E UTF8 >/dev/null
if ! start_cluster db "$scratch" >/dev/null; then
  printf 'PostgreSQL startup failed: %s\n' "$(<"$scratch/db.log")" >&2
  exit 1
fi
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
# Only this private cluster receives the synthetic bootstrap relaxation.
cp -R db/bootstrap "$scratch/bootstrap"
ln -s "$root/db/migrations" "$scratch/migrations"
perl -pi -e "s/ AND site !~ 'synthetic'//; s/ AND host !~ 'synthetic'//" "$scratch/bootstrap/outlet.sql"
psql -Xq -v ON_ERROR_STOP=1 -v site=bakaris-synthetic -v host=pos.bakaris-synthetic.test \
  -v merchant='Synthetic Merchant' -v outlet='Synthetic Outlet' -v operator_name='Synthetic Owner' \
  -f "$scratch/bootstrap/outlet.sql" >/dev/null
profile=baseline
if [[ $mode == --typed-day ]]; then profile=opening; fi
node tests/bakaris-synthetic-fixture.mjs "$profile" | psql -Xq -v ON_ERROR_STOP=1 >/dev/null
psql -Xq -v ON_ERROR_STOP=1 -f tests/bakaris-shift-close.sql >/dev/null
psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE taukei_app LOGIN;
-- Match the isolated catalog enrollment harness's application role grant.
GRANT EXECUTE ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) TO taukei_app;
UPDATE installations SET active=true;
INSERT INTO kitchen_access VALUES ('bakaris-synthetic','merchant-bakaris-synthetic','outlet-bakaris-synthetic','owner-bakaris-synthetic');
SQL
version=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'")
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=TestCA -keyout "$scratch/ca.key" -out "$scratch/ca.crt" >/dev/null 2>&1
for id in server client other; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=$id" -keyout "$scratch/$id.key" -out "$scratch/$id.csr" >/dev/null 2>&1
  printf '%s\n' 'extendedKeyUsage=clientAuth' >"$scratch/ext"
  if [[ $id == server ]]; then printf '%s\n' 'extendedKeyUsage=serverAuth' 'subjectAltName=IP:127.0.0.1,DNS:pos.bakaris-synthetic.test' >"$scratch/ext"; fi
  openssl x509 -req -in "$scratch/$id.csr" -CA "$scratch/ca.crt" -CAkey "$scratch/ca.key" -CAcreateserial -days 1 -extfile "$scratch/ext" -out "$scratch/$id.crt" >/dev/null 2>&1
done
pin=$(openssl x509 -in "$scratch/client.crt" -noout -fingerprint -sha256 | cut -d= -f2)
port=$(node -e 'const s=require("node:net").createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
secret=$(openssl rand -hex 32)
export TAUKEI_SYNTHETIC_SHIFT_CLOSE=enabled
if [[ $mode == --typed-day ]]; then export TAUKEI_OPENING_EVIDENCE=enabled; fi
export NODE_ENV=test TAUKEI_SYNTHETIC_INTEGRATED=enabled TAUKEI_STAFF_CATALOG=enabled TAUKEI_CASH_LAB=synthetic
export INSTALLATION_ID=bakaris-synthetic API_ALLOWED_HOSTS=pos.bakaris-synthetic.test API_HOST=127.0.0.1 PORT="$port"
export AUTH_JWT_SECRET="$secret" DATABASE_URL="postgresql://taukei_app@localhost/postgres?host=$scratch"
export TAUKEI_MTLS_PINS="$pin" TAUKEI_MTLS_KEY="$scratch/server.key" TAUKEI_MTLS_CA="$scratch/ca.crt" TAUKEI_MTLS_CERT="$scratch/server.crt"
node --input-type=module - "$version" >"$scratch/auth" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','owner-bakaris-synthetic',Number(process.argv[2])));
JS
node --input-type=module >"$scratch/wrong-auth" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','owner-central',1));
JS
start_child api node apps/api/dist/main.js >"$scratch/api.log" 2>&1
for _ in {1..100}; do
  if rg -q 'api_started' "$scratch/api.log"; then break; fi
  kill -0 "$api" 2>/dev/null || { printf 'API exited before startup\n' >&2; exit 1; }
  sleep .1
done
rg -q 'api_started' "$scratch/api.log"
request() {
  local expected=$1 cert=$2 host=$3 path=$4 auth=$5
  shift 5
  local actual
  if ! actual=$(node tests/bakaris-tls-request.mjs "$scratch" "$port" "$cert" "$host" "$path" "$auth" "$@"); then
    printf 'TLS request failed: %s with %s certificate\n' "$path" "$cert" >&2
    return 1
  fi
  if [[ $actual != "$expected" ]]; then
    printf '%s expected %s, got %s\n' "$path" "$expected" "$actual" >&2
    return 1
  fi
}

# Only this cluster is provisioned. Enrollment itself is exercised through HTTPS.
challenge=$(openssl rand -hex 32)
digest=$(printf %s "$challenge" | openssl dgst -sha256 -binary | od -An -tx1 | tr -d '[:space:]')
psql -Xq -v ON_ERROR_STOP=1 -v pin="$pin" -v digest="$digest" <<'SQL'
INSERT INTO staff(id,display_name,role) VALUES ('clerk-bakaris-synthetic','Synthetic Cashier','cashier'), ('manager-bakaris-synthetic','Synthetic Manager','manager');
INSERT INTO outlet_memberships VALUES ('clerk-bakaris-synthetic','outlet-bakaris-synthetic','cashier',true), ('manager-bakaris-synthetic','outlet-bakaris-synthetic','manager',true);
INSERT INTO menu_items VALUES ('rice','Rice',500,true);
INSERT INTO outlet_products VALUES ('outlet-bakaris-synthetic','rice');
INSERT INTO modifiers VALUES ('egg','Egg',150,true);
INSERT INTO product_modifiers VALUES ('rice','egg');
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at)
VALUES ('bakaris-synthetic','outlet-bakaris-synthetic',:'pin',decode(:'digest','hex'),'owner-bakaris-synthetic',now()+interval '1 minute');
SQL
node --input-type=module >"$scratch/cashier" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','clerk-bakaris-synthetic',1));
JS
printf '{"challenge":"%s"}' "$challenge" >"$scratch/body"
request 200 client pos.bakaris-synthetic.test /catalog/enroll auth -X POST --json "$scratch/body"
request 403 client pos.bakaris-synthetic.test /catalog/enroll auth -X POST --json "$scratch/body"
request rejected - pos.bakaris-synthetic.test /catalog cashier
request 421 client wrong.example.org /catalog cashier
request 401 client pos.bakaris-synthetic.test /catalog wrong-auth
request 403 other pos.bakaris-synthetic.test /catalog cashier
request 200 client pos.bakaris-synthetic.test /catalog cashier
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.installationId,"bakaris-synthetic");a.equal(v.outletId,"outlet-bakaris-synthetic");a.equal(v.products.length,1);a.equal(v.products[0].id,"rice")' "$scratch/response"
if [[ $mode == --typed-day ]]; then
  # This branch reuses the proven private cluster/enrollment and verifies the
  # actual typed browser journey, independent finance, worker and close evidence.
  source tests/bakaris-typed-day-evidence.sh
  typed_day
  return 0
fi
printf '%s' '{"shiftId":"synthetic-shift","openingSen":20000}' >"$scratch/body"
request 200 client pos.bakaris-synthetic.test /catalog/open cashier -X POST --json "$scratch/body"
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.shiftId,"synthetic-shift");a.equal(v.openingSen,20000);a.equal(v.practice,true);a.equal(v.status,"open")' "$scratch/response"
printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000001","shiftId":"synthetic-shift","items":[{"productId":"rice","quantity":2,"modifiers":["egg"]}]}' >"$scratch/body"
request 200 client pos.bakaris-synthetic.test /catalog/quote cashier -X POST --json "$scratch/body"
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.totalSen,1300);a.equal(v.requestId,"00000000-0000-4000-8000-000000000001")' "$scratch/response"
printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000001","shiftId":"synthetic-shift","tenderedSen":2000}' >"$scratch/body"
request 403 other pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/body"
request 200 client pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/body"
cp "$scratch/response" "$scratch/sale"
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.totalSen,1300);a.equal(v.tenderedSen,2000);a.equal(v.changeSen,700);a.ok(v.receiptId);a.ok(v.orderId)' "$scratch/sale"
request 200 client pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/body"
cmp "$scratch/sale" "$scratch/response"
printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000001","shiftId":"synthetic-shift","tenderedSen":3000}' >"$scratch/body"
request 409 client pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/body"
printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000001","shiftId":"synthetic-shift"}' >"$scratch/body"
request 200 client pos.bakaris-synthetic.test /catalog/receipt cashier -X POST --json "$scratch/body"
cmp "$scratch/sale" "$scratch/response"
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT (SELECT count(*) FROM orders),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts),(SELECT count(*) FROM practice_receipts),(SELECT count(*) FROM outbox_events)') == '1|1|1|1|1' ]]
# Bind the actual HTTPS result to its stored financial rows and scoped device.
sale=$(<"$scratch/sale")
[[ $(psql -XAt -v ON_ERROR_STOP=1 -v sale="$sale" -v pin="$pin" <<'SQL'
SELECT count(*) FROM practice_receipts pr
JOIN station_quotes q ON q.site_id=pr.site_id AND q.request_id=pr.request_id
JOIN station_devices d ON d.site_id=q.site_id AND d.fingerprint=q.fingerprint
JOIN shifts sh ON sh.id=q.shift_key AND sh.staff_id=q.actor_id AND sh.outlet_id=d.outlet_id
JOIN outlet_memberships m ON m.staff_id=q.actor_id AND m.outlet_id=d.outlet_id AND m.active
JOIN orders o ON o.id=(pr.result->>'orderId')::uuid AND o.shift_id=sh.id AND o.staff_id=q.actor_id AND o.outlet_id=d.outlet_id
JOIN payments p ON p.sale_id=o.sale_id AND p.checkout_id=o.checkout_id
JOIN receipts r ON r.id=(pr.result->>'receiptId')::uuid AND r.order_id=o.id AND r.payment_id=p.id
WHERE pr.result=:'sale'::jsonb AND pr.site_id='bakaris-synthetic'
  AND pr.request_id='00000000-0000-4000-8000-000000000001'
  AND q.actor_id='clerk-bakaris-synthetic' AND d.fingerprint=:'pin'
  AND d.outlet_id='outlet-bakaris-synthetic' AND d.authorized_owner='owner-bakaris-synthetic'
  AND d.enrolled_by='owner-bakaris-synthetic' AND d.enrolled_at IS NOT NULL AND NOT d.revoked
  AND o.merchant_id='merchant-bakaris-synthetic' AND o.total_sen=1300
  AND p.total_sen=1300 AND p.tendered_sen=2000 AND p.change_sen=700 AND r.total_sen=1300;
SQL
) == 1 ]]
node --input-type=module >"$scratch/manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',1));
JS
order_id=$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1])).orderId)' "$scratch/sale")
business_date=$(psql -XAt -v ON_ERROR_STOP=1 -v order="$order_id" <<'SQL'
SELECT business_date FROM orders WHERE id=:'order'::uuid;
SQL
)
request 403 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" cashier
request 200 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" manager
node - "$scratch/response" "$scratch/sale" "$business_date" <<'JS'
const assert=require('node:assert/strict'),fs=require('node:fs');
const report=JSON.parse(fs.readFileSync(process.argv[2])), sale=JSON.parse(fs.readFileSync(process.argv[3]));
assert.equal(report.businessDate,process.argv[4]); assert.equal(report.saleCount,1);
assert.equal(report.totalSen,1300); assert.equal(report.tenderedSen,2000); assert.equal(report.changeSen,700);
assert.equal(report.transactions.length,1); const row=report.transactions[0];
assert.equal(row.receiptId,sale.receiptId); assert.equal(row.cashierId,'clerk-bakaris-synthetic');
assert.equal(row.totalSen,1300); assert.equal(row.tenderedSen,2000); assert.equal(row.changeSen,700);
JS
export WORKER_HEARTBEAT="$scratch/worker.heartbeat"
start_child worker node apps/api/dist/worker.js >"$scratch/worker.log" 2>&1
wait_for_stage() {
  local revision=$1 stage=$2 event_id=${3:-}
  for _ in {1..40}; do
    kill -0 "$worker" 2>/dev/null || { printf 'Worker exited before revision %s\n' "$revision" >&2; return 1; }
    request 200 client pos.bakaris-synthetic.test /kitchen/tickets auth || return 1
    if node - "$scratch/response" "$order_id" "$revision" "$stage" "$event_id" <<'JS'
const fs=require('node:fs'); const [file,order,revision,stage,event]=process.argv.slice(2);
const r=JSON.parse(fs.readFileSync(file)); const t=r.tickets[0];
if(r.installationId!=='bakaris-synthetic'||r.outletId!=='outlet-bakaris-synthetic'||r.tickets.length!==1||
   t.orderId!==order||t.revision!==Number(revision)||t.stage!==stage||(event&&t.eventId!==event)||
   t.items.length!==1||t.items[0].name!=='Rice'||t.items[0].quantity!==2) process.exit(1);
JS
    then return 0; fi
    sleep .2
  done
  printf 'Worker did not publish %s revision %s\n' "$stage" "$revision" >&2
  return 1
}
wait_for_stage 1 queued
for revision in 1 2; do
  printf '{"revision":%s}\n' "$revision" >"$scratch/advance.json"
  request 202 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
  event_id=$(node -e 'const {eventId}=JSON.parse(require("node:fs").readFileSync(process.argv[1]));if(!/^[0-9a-f-]{36}$/.test(eventId))process.exit(1);process.stdout.write(eventId)' "$scratch/response")
  if [[ $revision == 1 ]]; then stage=preparing; else stage=ready; fi
  wait_for_stage "$((revision + 1))" "$stage" "$event_id"
  request 409 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
done
printf '%s' '{"revision":3}' >"$scratch/advance.json"
request 409 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
[[ $(psql -XAt -v ON_ERROR_STOP=1 -v order="$order_id" <<'SQL'
SELECT string_agg(revision::text||':'||status||':'||attempts,',' ORDER BY revision)
FROM outbox_events WHERE order_id=:'order'::uuid;
SQL
) == '1:published:1,2:published:1,3:published:1' && -f $WORKER_HEARTBEAT ]]
printf '%s' '{"eventId":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","countedSen":21300}' >"$scratch/body"
request 409 client pos.bakaris-synthetic.test /synthetic/shifts/synthetic-shift/close cashier -X POST --json "$scratch/body"
request 201 client pos.bakaris-synthetic.test /synthetic/shifts/synthetic-shift/close manager -X POST --json "$scratch/body"
cp "$scratch/response" "$scratch/close-receipt"
node - "$scratch/close-receipt" <<'JS'
const a=require('node:assert/strict'),v=JSON.parse(require('node:fs').readFileSync(process.argv[2]));
a.equal(v.shiftId,'synthetic-shift');a.equal(v.manager,'manager-bakaris-synthetic');
a.equal(v.openingSen,20000);a.equal(v.cashSalesSen,1300);a.equal(v.expectedSen,21300);
a.equal(v.countedSen,21300);a.equal(v.varianceSen,0);a.equal(v.state,'balanced');
JS
request 201 client pos.bakaris-synthetic.test /synthetic/shifts/synthetic-shift/close manager -X POST --json "$scratch/body"
cmp "$scratch/response" "$scratch/close-receipt"
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM synthetic_shift_counts c JOIN shifts s ON s.id=c.shift_id WHERE s.id='synthetic-shift' AND s.closed_at IS NOT NULL AND c.amount_sen=21300") == 1 ]]
if psql -Xq -v ON_ERROR_STOP=1 -c "UPDATE synthetic_shift_counts SET amount_sen=0 WHERE shift_id='synthetic-shift'" >/dev/null 2>&1; then
  printf 'Immutable receipt accepted update\n' >&2; exit 1
fi
printf '%s\n' 'Synthetic HTTPS sale, manager report, worker kitchen, and shift close passed.'
