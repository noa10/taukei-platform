#!/usr/bin/env bash
set -euo pipefail
# Negative compatibility qualification, not strict drawer acceptance.
# No shared or persistent target, no synthetic shift-close function or count.
# Validate dependencies before the env scrub (TAUKEI_PG_BIN is normalized).
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$script_dir/synthetic-preflight.sh"
require_synthetic_pg_tools
# Re-exec without inherited PostgreSQL, proxy, TLS, or application configuration.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  exec env -i PATH="$PATH" HOME="$HOME" LC_ALL=C bash -c 'script=$1; shift; source "$script" "$@"' bash "$0" "$@"
fi
[[ $# == 0 ]] || exit 2
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
[[ -f apps/api/dist/main.js ]]
scratch=$(mktemp -d /tmp/bakaris-strict-gap.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'failed_stop=1; printf "Strict compatibility probe failed at line %s\n" "$LINENO" >&2' ERR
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
node tests/bakaris-synthetic-fixture.mjs opening | psql -Xq -v ON_ERROR_STOP=1 >/dev/null
psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE taukei_app LOGIN;
-- Match the isolated catalog enrollment harness's application role grant.
GRANT EXECUTE ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) TO taukei_app;
UPDATE installations SET active=true;
INSERT INTO kitchen_access VALUES ('bakaris-synthetic','merchant-bakaris-synthetic','outlet-bakaris-synthetic','owner-bakaris-synthetic');
SQL
version=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'")
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=TestCA -keyout "$scratch/ca.key" -out "$scratch/ca.crt" >/dev/null 2>&1
for id in server client other witness; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=$id" -keyout "$scratch/$id.key" -out "$scratch/$id.csr" >/dev/null 2>&1
  printf '%s\n' 'extendedKeyUsage=clientAuth' >"$scratch/ext"
  if [[ $id == server ]]; then printf '%s\n' 'extendedKeyUsage=serverAuth' 'subjectAltName=IP:127.0.0.1,DNS:pos.bakaris-synthetic.test' >"$scratch/ext"; fi
  openssl x509 -req -in "$scratch/$id.csr" -CA "$scratch/ca.crt" -CAkey "$scratch/ca.key" -CAcreateserial -days 1 -extfile "$scratch/ext" -out "$scratch/$id.crt" >/dev/null 2>&1
done
pin=$(openssl x509 -in "$scratch/client.crt" -noout -fingerprint -sha256 | cut -d= -f2)
port=$(node -e 'const s=require("node:net").createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
secret=$(openssl rand -hex 32)
export TAUKEI_OPENING_EVIDENCE=enabled
export NODE_ENV=test TAUKEI_SYNTHETIC_INTEGRATED=enabled TAUKEI_STAFF_CATALOG=enabled TAUKEI_CASH_LAB=synthetic
export INSTALLATION_ID=bakaris-synthetic API_ALLOWED_HOSTS=pos.bakaris-synthetic.test API_HOST=127.0.0.1 PORT="$port"
export AUTH_JWT_SECRET="$secret" DATABASE_URL="postgresql://taukei_app@localhost/postgres?host=$scratch"
witness_pin=$(openssl x509 -in "$scratch/witness.crt" -noout -fingerprint -sha256 | cut -d= -f2)
[[ $witness_pin != "$pin" ]]
export TAUKEI_MTLS_PINS="$pin,$witness_pin" TAUKEI_MTLS_KEY="$scratch/server.key" TAUKEI_MTLS_CA="$scratch/ca.crt" TAUKEI_MTLS_CERT="$scratch/server.crt"
node --input-type=module - "$version" >"$scratch/auth" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','owner-bakaris-synthetic',Number(process.argv[2])));
JS
node --input-type=module >"$scratch/wrong-auth" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','owner-central',1));
JS
start_api(){
  local log=$1; shift
  start_child api env "$@" node apps/api/dist/main.js >"$scratch/$log" 2>&1
  for _ in {1..100}; do
    if rg -q 'api_started' "$scratch/$log"; then break; fi
    kill -0 "$api" 2>/dev/null || { printf 'API exited before startup\n' >&2; exit 1; }
    sleep .1
  done
  rg -q 'api_started' "$scratch/$log"
}
stop_api(){ stop_child "$api"; api=; }
start_api api.log
request() {
  local expected=$1 cert=$2 host=$3 path=$4 auth=$5
  shift 5
  local actual
  if ! actual=$(node tests/bakaris-tls-request.mjs "$scratch" "$port" "$cert" "$host" "$path" "$auth" "$@"); then
    printf 'TLS request failed: %s with %s certificate\n' "$path" "$cert" >&2
    return 1
  fi
  printf "%s expected %s got %s\n" "$path" "$expected" "$actual"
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

# Read-only signatures and independent fixture identity. Strict objects are
# actually absent, not merely disabled. A synthetic close must never be
# mistaken for a strict count in this probe.
strict_objects(){
  psql -XAt -v ON_ERROR_STOP=1 -c "SELECT to_regclass('public.drawer_events') IS NULL,to_regclass('table_lab.ledger') IS NULL,to_regclass('table_lab.count_basis') IS NULL,to_regprocedure('public.api_drawer(text,text,text,integer,text,timestamptz,text,text,uuid,integer,text,text)') IS NULL,to_regclass('public.synthetic_shift_counts') IS NULL,to_regprocedure('public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)') IS NULL"
}
[[ $(strict_objects) == 't|t|t|t|t|t' ]]
request 200 client pos.bakaris-synthetic.test /health/ready -
node --input-type=module >"$scratch/manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',1));
JS
# Full deterministic private data oracle: every public table and sequence,
# including all finance, scope/enrollment, opening/receipt and print controls.
# Rows are hashed, never printed; sequence state is included separately.
snapshot(){
  psql -XAt -v ON_ERROR_STOP=1 <<'SQL' >"$scratch/$1.rows"
SELECT format('SELECT %L,count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),''[]''::jsonb)::text) FROM %I.%I t',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relkind='r' ORDER BY c.relname
\gexec
SQL
  psql -XAt -v ON_ERROR_STOP=1 <<'SQL' >"$scratch/$1.seq"
SELECT format('SELECT %L,last_value,is_called FROM %I.%I',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relkind='S' ORDER BY c.relname
\gexec
SQL
}
unchanged(){
  cmp "$scratch/$1.rows" "$scratch/$2.rows"
  cmp "$scratch/$1.seq" "$scratch/$2.seq"
  printf 'Exact full public table+sequence fingerprints retained: %s -> %s\n' "$1" "$2"
  # Persist safe hashes and coverage counts in the outer evidence log; the
  # private per-table files are destroyed with the fixture.
  node --input-type=module - "$scratch/$1.rows" "$scratch/$1.seq" <<'JS'
import {createHash} from 'node:crypto';
import {readFileSync} from 'node:fs';
for (const [kind,file] of [['tables',process.argv[2]],['sequences',process.argv[3]]]) {
  const bytes=readFileSync(file);
  console.log(kind+': '+bytes.toString().trimEnd().split(/\r?\n/).filter(Boolean).length+
    ' SHA256='+createHash('sha256').update(bytes).digest('hex'));
}
JS
}

# Recreate precisely the integrated three-sale day through the selected
# catalog, not a synthetic shift-close helper. All amounts in integer sen.
request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
jq '{intentId:"50500000-0000-4000-8000-000000000001",shiftId:"typed-strict-gap",openingSen:20000,expectedScope:del(.schemaVersion,.openingEvidenceEligible)}' "$scratch/response" >"$scratch/opening.json"
request 200 client pos.bakaris-synthetic.test /catalog/opening cashier -X POST --json "$scratch/opening.json"
cp "$scratch/response" "$scratch/opened.json"
jq -e '.decision=="COMMITTED" and .status=="open" and .openingSen==20000 and .shiftId=="typed-strict-gap"' "$scratch/opened.json" >/dev/null
snapshot opening_before_lookup
request 200 client pos.bakaris-synthetic.test /catalog/opening/lookup cashier -X POST --json "$scratch/opening.json"
cmp "$scratch/opened.json" "$scratch/response"
snapshot opening_after_lookup
unchanged opening_before_lookup opening_after_lookup

quote(){
  local id=$1 items=$2 total=$3
  jq -nc --arg id "$id" --argjson items "$items" '{requestId:$id,shiftId:"typed-strict-gap",items:$items}' >"$scratch/quote.json"
  request 200 client pos.bakaris-synthetic.test /catalog/quote cashier -X POST --json "$scratch/quote.json"
  jq -e --arg id "$id" --argjson total "$total" '.requestId==$id and .totalSen==$total' "$scratch/response" >/dev/null
  jq -nc --arg id "$id" '{requestId:$id,shiftId:"typed-strict-gap",tenderedSen:2000}' >"$scratch/sale.json"
}
rice='[{"productId":"rice","quantity":2,"modifiers":["egg"]}]'
mixed='[{"productId":"rice","quantity":1,"modifiers":["egg"]},{"productId":"rice","quantity":1,"modifiers":[]}]'
for i in 1 2 3; do
  id="50500000-0000-4000-8000-00000000001$i"
  if [[ $i == 3 ]]; then items=$mixed; total=1150; else items=$rice; total=1300; fi
  quote "$id" "$items" "$total"
  request 200 client pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/sale.json"
  jq -e --arg id "$id" --argjson total "$total" '.requestId==$id and .shiftId=="typed-strict-gap" and .practice and .totalSen==$total and .tenderedSen==2000 and .changeSen==(2000-$total)' "$scratch/response" >/dev/null
  cp "$scratch/response" "$scratch/sale-$i.json"
  # Independent exact persisted joins, no reliance on returned totals alone.
  [[ $(psql -XAt -v ON_ERROR_STOP=1 -v sale="$(cat "$scratch/sale-$i.json")" -v pin="$pin" <<'SQL'
SELECT count(*) FROM practice_receipts pr
JOIN station_quotes q ON q.site_id=pr.site_id AND q.request_id=pr.request_id
JOIN orders o ON o.id=(pr.result->>'orderId')::uuid AND o.shift_id=q.shift_key AND o.staff_id=q.actor_id
JOIN checkouts c ON c.id=o.checkout_id AND c.order_id=o.id AND c.status='paid'
JOIN payments p ON p.sale_id=o.sale_id AND p.checkout_id=c.id
JOIN receipts r ON r.id=(pr.result->>'receiptId')::uuid AND r.order_id=o.id AND r.payment_id=p.id
JOIN payment_allocations a ON a.payment_id=p.id AND a.order_id=o.id
WHERE pr.result=:'sale'::jsonb AND pr.site_id='bakaris-synthetic' AND pr.request_id=(pr.result->>'requestId')::uuid
 AND q.fingerprint=:'pin' AND q.actor_id='clerk-bakaris-synthetic' AND q.shift_key='typed-strict-gap'
 AND o.outlet_id='outlet-bakaris-synthetic' AND o.merchant_id='merchant-bakaris-synthetic'
 AND o.total_sen=(pr.result->>'totalSen')::integer AND p.total_sen=o.total_sen AND r.total_sen=o.total_sen AND a.amount_sen=o.total_sen
 AND p.tendered_sen=2000 AND p.change_sen=2000-o.total_sen AND p.status='settled' AND p.method='cash'
 AND (SELECT sum(line_total_sen) FROM order_items item WHERE item.order_id=o.id)=o.total_sen;
SQL
) == 1 ]]
done
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='typed-strict-gap' AND opening_float_sen=20000 AND closed_at IS NULL),(SELECT count(*) FROM practice_opening_intents),(SELECT count(*) FROM orders),(SELECT count(*) FROM checkouts),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts),(SELECT count(*) FROM payment_allocations),(SELECT count(*) FROM practice_receipts),(SELECT count(*) FROM outbox_events),(SELECT count(*) FROM station_print_pairs),(SELECT sum(total_sen) FROM payments),(SELECT sum(amount_sen) FROM payment_allocations),(SELECT sum(tendered_sen) FROM payments),(SELECT sum(change_sen) FROM payments),(SELECT count(*) FROM cash_intents)") == '1|1|3|3|3|3|3|3|3|3|3750|3750|6000|2250|0' ]]
echo 'Exact integrated day: RM200 float, RM37.50 cash sales, RM60 tender, RM22.50 change; expected arithmetic RM237.50, zero strict cash intents. No strict count recorded.'
snapshot day
# Genuine authenticated roles and distinct test owner certificate. These are
# not physical witnesses, and no strict mutation endpoint exists for them.
date=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT min(business_date) FROM orders HAVING count(DISTINCT business_date)=1")
[[ -n $date ]]
request 403 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$date&include=transactions" cashier
request 200 client pos.bakaris-synthetic.test "/reports/sales?businessDate=$date&include=transactions" manager
jq -e '.saleCount==3 and .totalSen==3750 and .tenderedSen==6000 and .changeSen==2250' "$scratch/response" >/dev/null
request 200 witness pos.bakaris-synthetic.test "/reports/sales?businessDate=$date&include=transactions" auth
jq -e '.saleCount==3 and .totalSen==3750' "$scratch/response" >/dev/null
# Complete controller-valid count shape, including the mandatory reason.
# The observed revision is hypothetical: the absent strict ledger cannot
# authorize it. This is a route/readiness refusal probe, not a real count.
printf '%s' '{"installationId":"bakaris-synthetic","kind":"count","eventId":"50500000-0000-4000-8000-000000000002","amountSen":23750,"reason":"Synthetic route compatibility probe","observed":"3:0"}' >"$scratch/count.json"
for actor in cashier manager auth; do
  cert=client; [[ $actor == auth ]] && cert=witness
  request 404 "$cert" pos.bakaris-synthetic.test /cash/drawer/typed-strict-gap "$actor"
  request 404 "$cert" pos.bakaris-synthetic.test /cash/drawer/typed-strict-gap "$actor" -X POST --json "$scratch/count.json"
done
snapshot absent_route
unchanged day absent_route
[[ $(strict_objects) == 't|t|t|t|t|t' ]]
echo 'Actual integrated CashController absent: manager and owner can read sales, but no drawer read/count route or strict data objects.'

# Simply requesting strict readiness is not a bridge: same isolated data,
# no synthetic-close helper, no relaxed readiness or route registration.
stop_api
start_api strict-required.log TAUKEI_STRICT=required TAUKEI_DRAWER=synthetic
request 503 client pos.bakaris-synthetic.test /health/ready -
request 503 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
request 404 witness pos.bakaris-synthetic.test /cash/drawer/typed-strict-gap auth
request 404 client pos.bakaris-synthetic.test /cash/drawer/typed-strict-gap manager -X POST --json "$scratch/count.json"
snapshot strict_unavailable
unchanged day strict_unavailable
stop_api

# 0007 is itself an explicit old disposable RM15 register cutover, not an
# authorized migration of this integrated day. Install it ONLY on this private
# fixture to demonstrate the exact incompatibility; leave every other strict
# migration and authority untouched. The known legacy guard must not be removed
# or weakened to make a new catalog settlement pass.
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
psql -Xq -v ON_ERROR_STOP=1 -f db/migrations/0007_strict_cash.sql
snapshot strict_guard_installed
unchanged day strict_guard_installed
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_trigger WHERE tgname IN ('register_checkout','register_quote','register_settlement') AND tgfoid='require_register_quote()'::regprocedure AND tgenabled='O'") == 3 ]]
start_api legacy-guard.log
request 200 client pos.bakaris-synthetic.test /health/ready -
# The already committed receipt remains authoritative, even after old guard.
printf '%s' '{"requestId":"50500000-0000-4000-8000-000000000011","shiftId":"typed-strict-gap"}' >"$scratch/receipt.json"
request 200 client pos.bakaris-synthetic.test /catalog/receipt cashier -X POST --json "$scratch/receipt.json"
cmp "$scratch/sale-1.json" "$scratch/response"
snapshot prior_receipt
unchanged strict_guard_installed prior_receipt

id=50500000-0000-4000-8000-000000000099
quote "$id" "$rice" 1300
snapshot before_refused_sale
request 409 client pos.bakaris-synthetic.test /catalog/practice cashier -X POST --json "$scratch/sale.json"
jq -e '.code=="IDEMPOTENCY_CONFLICT"' "$scratch/response" >/dev/null
snapshot after_refused_sale
unchanged before_refused_sale after_refused_sale
# Direct disposable runtime invocation confirms the rejection originated
# specifically from the unchanged old trigger instead of an HTTP-layer error.
args=$(cat "$scratch/sale.json")
if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT practice_cash('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','practice','$args'::jsonb)" >"$scratch/guard.out" 2>"$scratch/guard.err"; then
  echo 'Unexpected strict guard settlement success' >&2; exit 1
fi
grep -q 'IDEMPOTENCY_CONFLICT' "$scratch/guard.err"
grep -q 'PL/pgSQL function require_register_quote()' "$scratch/guard.err"
snapshot direct_refusal
unchanged before_refused_sale direct_refusal
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE closed_at IS NULL),(SELECT count(*) FROM orders),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts),(SELECT sum(total_sen) FROM payments),(SELECT count(*) FROM cash_intents)") == '1|3|3|3|3750|0' ]]
echo 'Legacy 0007 guard rejects a new actual catalog sale (409): verified trigger failure and zero row/sequence changes. No strict drawer closure, ledger, or ±1 variance acceptance claimed.'
stop_api
echo 'STRICT COMPATIBILITY GAP CONFIRMED (negative probe passed; strict qualification remains blocked)'
