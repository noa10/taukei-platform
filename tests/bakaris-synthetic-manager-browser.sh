#!/usr/bin/env bash
set -euo pipefail
# Validate dependencies before scrubbing the environment; TAUKEI_PG_BIN is
# validated and prepended to PATH so the env -i re-exec preserves it.
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$script_dir/synthetic-preflight.sh"
require_synthetic_pg_tools
require_synthetic_browser_tools
# Re-exec without inherited PostgreSQL, proxy, TLS, or application configuration.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  exec env -i PATH="$PATH" HOME="$HOME" LC_ALL=C bash -c 'source "$1"' bash "$0"
fi
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
scratch=$(mktemp -d /tmp/bakaris-manager-browser.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'printf "Manager browser test failed at line %s\n" "$LINENO" >&2' ERR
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
psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE taukei_app LOGIN;
-- Match the isolated catalog enrollment harness's application role grant.
GRANT EXECUTE ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) TO taukei_app;
UPDATE installations SET active=true;
INSERT INTO staff(id,display_name,role) VALUES
  ('clerk-bakaris-synthetic','Synthetic Cashier','cashier'),
  ('manager-bakaris-synthetic','Synthetic Manager','manager');
INSERT INTO outlet_memberships VALUES
  ('clerk-bakaris-synthetic','outlet-bakaris-synthetic','cashier',true),
  ('manager-bakaris-synthetic','outlet-bakaris-synthetic','manager',true);
INSERT INTO menu_items VALUES ('rice','Rice',500,true);
INSERT INTO outlet_products VALUES ('outlet-bakaris-synthetic','rice');
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id)
VALUES ('manager-browser-shift','manager-bakaris-synthetic',now()-interval '1 minute',0,'outlet-bakaris-synthetic');
DO $$ BEGIN
  PERFORM api_create_sale_scoped('bakaris-synthetic','pos.bakaris-synthetic.test','manager-bakaris-synthetic',
    (SELECT session_version FROM staff WHERE id='manager-bakaris-synthetic'),NULL,
    'manager-browser-checkout','manager-browser-shift','manager-browser-request-0001',repeat('a',64),
    '[{"productId":"rice","quantity":2,"modifierIds":[]}]','cash',2000,now());
END $$;
SQL
sale_info=$(psql -XAt -F'|' -v ON_ERROR_STOP=1 -c "SELECT o.checkout_id, r.id::text, o.order_number::text, o.business_date::text FROM orders o JOIN receipts r ON r.order_id=o.id WHERE o.checkout_id='manager-browser-checkout'")
IFS='|' read -r checkout_id receipt_id order_number business_date <<<"$sale_info"
[[ $checkout_id == manager-browser-checkout && $receipt_id =~ ^[0-9a-f-]{36}$ && $order_number =~ ^[0-9]+$ && $business_date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || {
  printf 'Expected one seeded manager sale, got %s\n' "$sale_info" >&2
  exit 1
}
manager_version=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='manager-bakaris-synthetic'")
cashier_version=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='clerk-bakaris-synthetic'")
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
export NODE_ENV=test TAUKEI_SYNTHETIC_INTEGRATED=enabled TAUKEI_STAFF_CATALOG=enabled TAUKEI_CASH_LAB=synthetic
export INSTALLATION_ID=bakaris-synthetic API_ALLOWED_HOSTS=pos.bakaris-synthetic.test API_HOST=127.0.0.1 PORT="$port"
export AUTH_JWT_SECRET="$secret" DATABASE_URL="postgresql://taukei_app@localhost/postgres?host=$scratch"
export TAUKEI_MTLS_PINS="$pin" TAUKEI_MTLS_KEY="$scratch/server.key" TAUKEI_MTLS_CA="$scratch/ca.crt" TAUKEI_MTLS_CERT="$scratch/server.crt"
node --input-type=module - "$scratch" "$manager_version" "$cashier_version" <<'JS'
import {writeFileSync} from 'node:fs';
import {token} from './scripts/token.mjs';
const [scratch,managerVersion,cashierVersion]=process.argv.slice(2);
const secret=process.env.AUTH_JWT_SECRET;
writeFileSync(`${scratch}/manager-token`,token(secret,'bakaris-synthetic','manager-bakaris-synthetic',Number(managerVersion)));
writeFileSync(`${scratch}/cashier-token`,token(secret,'bakaris-synthetic','clerk-bakaris-synthetic',Number(cashierVersion)));
JS
printf 'Authorization: Bearer %s\n' "$(<"$scratch/manager-token")" >"$scratch/manager-auth"
printf 'Authorization: Bearer %s\n' "$(<"$scratch/cashier-token")" >"$scratch/cashier-auth"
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
request 200 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" manager-auth
node - "$scratch/response" "$receipt_id" "$order_number" "$business_date" <<'JS'
const assert=require('node:assert/strict'),fs=require('node:fs');
const report=JSON.parse(fs.readFileSync(process.argv[2]));
assert.equal(report.businessDate,process.argv[5]); assert.equal(report.saleCount,1);
assert.equal(report.totalSen,1000); assert.equal(report.tenderedSen,2000); assert.equal(report.changeSen,1000);
assert.equal(report.transactions.length,1);
const row=report.transactions[0];
assert.equal(row.receiptId,process.argv[3]); assert.equal(row.orderNumber,process.argv[4]);
assert.equal(row.cashierId,'manager-bakaris-synthetic'); assert.equal(row.totalSen,1000);
assert.equal(row.tenderedSen,2000); assert.equal(row.changeSen,1000);
JS
request 200 client pos.bakaris-synthetic.test "/checkouts/$checkout_id" manager-auth
node - "$scratch/response" "$receipt_id" "$order_number" "$business_date" <<'JS'
const assert=require('node:assert/strict'),fs=require('node:fs');
const receipt=JSON.parse(fs.readFileSync(process.argv[2]));
assert.equal(receipt.status,'paid'); assert.equal(receipt.receiptId,process.argv[3]);
assert.equal(receipt.orderNumber,process.argv[4]); assert.equal(receipt.businessDate,process.argv[5]);
assert.equal(receipt.totalSen,1000); assert.equal(receipt.tenderedSen,2000); assert.equal(receipt.changeSen,1000);
assert.equal(receipt.lines.length,1);
JS
request 403 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$business_date&include=transactions" cashier-auth
request 403 client pos.bakaris-synthetic.test "/reports/sales.csv?businessDate=$business_date" cashier-auth
request 404 client pos.bakaris-synthetic.test "/checkouts/$checkout_id" cashier-auth
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.code,"CHECKOUT_NOT_FOUND")' "$scratch/response"
printf '%s\n' 'Synthetic HTTPS manager report, receipt, CSV denial and cashier scoping passed.'
(
  cd apps/web
  # Give the browser only its build variables, never API secrets, DB URL or mTLS keys.
  env -i PATH="$PATH" HOME="$HOME" LC_ALL=C NODE_ENV=test \
    TAUKEI_TEST_SYNTHETIC_STAFF=enabled VITE_TAUKEI_INSTALLATION_ID=bakaris-synthetic \
    VITE_TAUKEI_STAFF_HOST=pos.bakaris-synthetic.test VITE_TAUKEI_MANAGER_MODE=read-only \
    node tests/manager-live-readonly.mjs "$scratch" "$port" "$checkout_id" "$receipt_id" "$order_number" "$business_date" "$scratch/web-build"
)
