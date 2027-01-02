#!/usr/bin/env bash
set -euo pipefail
# Validate dependencies before scrubbing the environment; TAUKEI_PG_BIN is
# validated and prepended to PATH so the env -i re-exec preserves it.
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$script_dir/synthetic-preflight.sh"
require_synthetic_pg_tools
# Re-exec without inherited PostgreSQL, proxy, TLS, or application configuration.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  exec env -i PATH="$PATH" HOME="$HOME" LC_ALL=C bash -c 'source "$1"' bash "$0"
fi
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
scratch=$(mktemp -d /tmp/bakaris-http.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'printf "HTTP test failed at line %s\n" "$LINENO" >&2' ERR
# Compile fresh sources into private scratch, without mutating shared dist files.
mkdir -p "$scratch/build/apps/api" "$scratch/build/packages/contracts"
cp tsconfig.base.json "$scratch/build/"
cp apps/api/tsconfig.json apps/api/package.json "$scratch/build/apps/api/"
cp packages/contracts/tsconfig.json packages/contracts/package.json "$scratch/build/packages/contracts/"
cp -R apps/api/src "$scratch/build/apps/api/"
cp -R packages/contracts/src "$scratch/build/packages/contracts/"
ln -s "$root/node_modules" "$scratch/build/node_modules"
node - "$root" "$scratch/build" <<'JS'
const fs=require('node:fs'),path=require('node:path');
const [root,build]=process.argv.slice(2),src=path.join(root,'apps/api/node_modules'),dst=path.join(build,'apps/api/node_modules');
fs.mkdirSync(dst);
for(const name of fs.readdirSync(src)) {
  if(name==='.bin') continue;
  if(name.startsWith('@')) {
    fs.mkdirSync(path.join(dst,name));
    for(const child of fs.readdirSync(path.join(src,name))) {
      const target=name==='@taukei'&&child==='contracts' ? path.join(build,'packages/contracts') : fs.realpathSync(path.join(src,name,child));
      fs.symlinkSync(target,path.join(dst,name,child));
    }
  } else fs.symlinkSync(fs.realpathSync(path.join(src,name)),path.join(dst,name));
}
JS
node "$root/node_modules/typescript/bin/tsc" -p "$scratch/build/packages/contracts/tsconfig.json"
node "$root/node_modules/typescript/bin/tsc" -p "$scratch/build/apps/api/tsconfig.json"
cp "$scratch/build/apps/api/src/table-engine.cjs" "$scratch/build/apps/api/dist/table-engine.cjs"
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
node tests/bakaris-synthetic-fixture.mjs | psql -Xq -v ON_ERROR_STOP=1 >/dev/null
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
start_child api node "$scratch/build/apps/api/dist/main.js" >"$scratch/api.log" 2>&1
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
INSERT INTO staff(id,display_name,role) VALUES ('clerk-bakaris-synthetic','Synthetic Cashier','cashier'), ('other-clerk-bakaris-synthetic','Other Cashier','cashier'), ('manager-bakaris-synthetic','Synthetic Manager','manager');
INSERT INTO outlet_memberships VALUES ('clerk-bakaris-synthetic','outlet-bakaris-synthetic','cashier',true), ('other-clerk-bakaris-synthetic','outlet-bakaris-synthetic','cashier',true), ('manager-bakaris-synthetic','outlet-bakaris-synthetic','manager',true);
INSERT INTO menu_items VALUES ('rice','Rice',500,true), ('tea','Tea',300,true);
INSERT INTO outlet_products VALUES ('outlet-bakaris-synthetic','rice'), ('outlet-bakaris-synthetic','tea');
INSERT INTO modifiers VALUES ('egg','Egg',150,true);
INSERT INTO product_modifiers VALUES ('rice','egg');
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at)
VALUES ('bakaris-synthetic','outlet-bakaris-synthetic',:'pin',decode(:'digest','hex'),'owner-bakaris-synthetic',now()+interval '1 minute');
SQL
node --input-type=module >"$scratch/cashier" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','clerk-bakaris-synthetic',1));
JS
node --input-type=module >"$scratch/other-cashier" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','other-clerk-bakaris-synthetic',1));
JS
printf '{"challenge":"%s"}' "$challenge" >"$scratch/body"
request 200 client pos.bakaris-synthetic.test /catalog/enroll auth -X POST --json "$scratch/body"
request 403 client pos.bakaris-synthetic.test /catalog/enroll auth -X POST --json "$scratch/body"
request rejected - pos.bakaris-synthetic.test /catalog cashier
request 421 client wrong.example.org /catalog cashier
request 401 client pos.bakaris-synthetic.test /catalog wrong-auth
request 403 other pos.bakaris-synthetic.test /catalog cashier
request 200 client pos.bakaris-synthetic.test /catalog other-cashier
request 200 client pos.bakaris-synthetic.test /catalog cashier
node - "$scratch/response" <<'JS'
const a=require('node:assert/strict'),r=JSON.parse(require('node:fs').readFileSync(process.argv[2]));
a.equal(r.installationId,'bakaris-synthetic'); a.equal(r.outletId,'outlet-bakaris-synthetic');
a.deepEqual(r.products.map(p=>p.id).sort(),['rice','tea']);
JS
printf '%s' '{"shiftId":"synthetic-shift","openingSen":20000}' >"$scratch/body"
request 200 client pos.bakaris-synthetic.test /catalog/open cashier -X POST --json "$scratch/body"
node - "$scratch/response" <<'JS'
const a=require('node:assert/strict'),v=JSON.parse(require('node:fs').readFileSync(process.argv[2]));
a.equal(v.shiftId,'synthetic-shift');a.equal(v.openingSen,20000);a.equal(v.practice,true);a.equal(v.status,'open');
JS
sale_flow() {
  local id=$1 items=$2 total=$3 tender=$4 change=$5 name=$6
  printf '{"requestId":"%s","shiftId":"synthetic-shift","items":%s}' "$id" "$items" >"$scratch/body"
  request 200 client pos.bakaris-synthetic.test /catalog/quote cashier -X POST --json "$scratch/body"
  node - "$scratch/response" "$id" "$total" <<'JS'
const a=require('node:assert/strict'),v=JSON.parse(require('node:fs').readFileSync(process.argv[2]));
a.equal(v.requestId,process.argv[3]);a.equal(v.totalSen,Number(process.argv[4]));
JS
  printf '{"requestId":"%s","shiftId":"synthetic-shift","tenderedSen":%s}' "$id" "$tender" >"$scratch/body"
  request 200 client pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/body"
  cp "$scratch/response" "$scratch/$name"
  node - "$scratch/$name" "$id" "$total" "$tender" "$change" <<'JS'
const a=require('node:assert/strict'),v=JSON.parse(require('node:fs').readFileSync(process.argv[2]));
a.equal(v.requestId,process.argv[3]);a.equal(v.totalSen,Number(process.argv[4]));
a.equal(v.tenderedSen,Number(process.argv[5]));a.equal(v.changeSen,Number(process.argv[6]));
a.equal(v.practice,true);a.ok(v.orderId);a.ok(v.saleId);a.ok(v.receiptId);
JS
  request 200 client pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/body"
  cmp "$scratch/$name" "$scratch/response"
  printf '{"requestId":"%s","shiftId":"synthetic-shift"}' "$id" >"$scratch/body"
  request 200 client pos.bakaris-synthetic.test /catalog/receipt cashier -X POST --json "$scratch/body"
  cmp "$scratch/$name" "$scratch/response"
}
sale_flow 00000000-0000-4000-8000-000000000001 '[{"productId":"rice","quantity":2,"modifiers":["egg"]},{"productId":"tea","quantity":1,"modifiers":[]}]' 1600 2000 400 sale1
sale_flow 00000000-0000-4000-8000-000000000002 '[{"productId":"tea","quantity":2,"modifiers":[]}]' 600 1000 400 sale2
node - "$scratch/sale1" "$scratch/sale2" <<'JS'
const a=require('node:assert/strict'),fs=require('node:fs'),x=JSON.parse(fs.readFileSync(process.argv[2])),y=JSON.parse(fs.readFileSync(process.argv[3]));
for(const k of ['requestId','orderId','saleId','receiptId']) a.notEqual(x[k],y[k]);
JS
[[ $(psql -XAt -v ON_ERROR_STOP=1 <<'SQL'
SELECT count(*)||'|'||count(DISTINCT o.id)||'|'||count(DISTINCT p.id)||'|'||count(DISTINCT r.id)||'|'||sum(p.total_sen)||'|'||sum(p.tendered_sen)||'|'||sum(p.change_sen)
FROM orders o JOIN payments p USING(sale_id) JOIN receipts r ON r.order_id=o.id AND r.payment_id=p.id
JOIN practice_receipts pr ON pr.result->>'orderId'=o.id::text AND pr.result->>'receiptId'=r.id::text
WHERE o.shift_id='synthetic-shift' AND o.staff_id='clerk-bakaris-synthetic' AND o.outlet_id='outlet-bakaris-synthetic'
  AND p.method='cash' AND p.status='settled';
SQL
) == '2|2|2|2|2200|3000|800' ]]
node --input-type=module >"$scratch/manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',1));
JS
order1=$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1])).orderId)' "$scratch/sale1")
order2=$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1])).orderId)' "$scratch/sale2")
business_date=$(psql -XAt -v ON_ERROR_STOP=1 -v order="$order1" <<'SQL'
SELECT business_date FROM orders WHERE id=:'order'::uuid;
SQL
)
export WORKER_HEARTBEAT="$scratch/worker.heartbeat"
start_child worker node "$scratch/build/apps/api/dist/worker.js" >"$scratch/worker.log" 2>&1
wait_tickets() {
  local revision=$1 stage=$2
  for _ in {1..50}; do
    kill -0 "$worker" 2>/dev/null || return 1
    request 200 client pos.bakaris-synthetic.test /kitchen/tickets auth || return 1
    if node - "$scratch/response" "$order1" "$order2" "$revision" "$stage" <<'JS'
const [file,one,two,revision,stage]=process.argv.slice(2),r=JSON.parse(require('node:fs').readFileSync(file));
if(r.installationId!=='bakaris-synthetic'||r.outletId!=='outlet-bakaris-synthetic'||r.tickets.length!==2)process.exit(1);
for(const [id,want] of [[one,[['Rice',2],['Tea',1]]],[two,[['Tea',2]]]]) {
 const t=r.tickets.find(t=>t.orderId===id);
 if(!t||t.stage!==stage||t.revision!==Number(revision)||JSON.stringify(t.items.map(i=>[i.name,i.quantity]).sort())!==JSON.stringify(want.sort()))process.exit(1);
}
JS
    then return 0; fi
    sleep .2
  done
  printf 'Worker did not publish both tickets at %s revision %s\n' "$stage" "$revision" >&2
  return 1
}
wait_tickets 1 queued
for revision in 1 2; do
  for order in "$order1" "$order2"; do
    printf '{"revision":%s}' "$revision" >"$scratch/body"
    request 202 client pos.bakaris-synthetic.test "/kitchen/tickets/$order/advance" auth -X POST --json "$scratch/body"
    node -e 'const v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));if(!/^[0-9a-f-]{36}$/.test(v.eventId))process.exit(1)' "$scratch/response"
  done
  if [[ $revision == 1 ]]; then wait_tickets 2 preparing; else wait_tickets 3 ready; fi
done
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM outbox_events WHERE status='published' AND attempts=1 AND revision BETWEEN 1 AND 3") == 6 && -f $WORKER_HEARTBEAT ]]
request 403 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" cashier
request 200 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" manager
node - "$scratch/response" "$scratch/sale1" "$scratch/sale2" "$business_date" <<'JS'
const a=require('node:assert/strict'),fs=require('node:fs'),r=JSON.parse(fs.readFileSync(process.argv[2])),sales=process.argv.slice(3,5).map(f=>JSON.parse(fs.readFileSync(f)));
a.equal(r.businessDate,process.argv[5]);a.equal(r.saleCount,2);a.equal(r.totalSen,2200);a.equal(r.tenderedSen,3000);a.equal(r.changeSen,800);a.equal(r.transactions.length,2);
for(const s of sales){const row=r.transactions.find(t=>t.receiptId===s.receiptId);a.ok(row);a.equal(row.cashierId,'clerk-bakaris-synthetic');for(const k of ['totalSen','tenderedSen','changeSen'])a.equal(row[k],s[k]);}
JS
printf '%s' '{"eventId":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","countedSen":22200}' >"$scratch/body"
request 409 client pos.bakaris-synthetic.test /synthetic/shifts/synthetic-shift/close cashier -X POST --json "$scratch/body"
request 409 client pos.bakaris-synthetic.test /synthetic/shifts/synthetic-shift/close other-cashier -X POST --json "$scratch/body"
request 201 client pos.bakaris-synthetic.test /synthetic/shifts/synthetic-shift/close manager -X POST --json "$scratch/body"
cp "$scratch/response" "$scratch/close"
node - "$scratch/close" <<'JS'
const a=require('node:assert/strict'),v=JSON.parse(require('node:fs').readFileSync(process.argv[2]));
a.equal(v.shiftId,'synthetic-shift');a.equal(v.manager,'manager-bakaris-synthetic');a.equal(v.openingSen,20000);a.equal(v.cashSalesSen,2200);a.equal(v.expectedSen,22200);a.equal(v.countedSen,22200);a.equal(v.varianceSen,0);a.equal(v.state,'balanced');
JS
request 201 client pos.bakaris-synthetic.test /synthetic/shifts/synthetic-shift/close manager -X POST --json "$scratch/body"
cmp "$scratch/close" "$scratch/response"
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM synthetic_shift_counts c JOIN shifts s ON s.id=c.shift_id WHERE s.id='synthetic-shift' AND s.closed_at IS NOT NULL AND c.amount_sen=22200") == 1 ]]
printf '%s\n' 'Synthetic mixed-product, two-cash-sale, worker, manager-report and balanced-close journey passed.'
