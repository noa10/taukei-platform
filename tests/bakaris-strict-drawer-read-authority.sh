#!/usr/bin/env bash
set -Eeuo pipefail
# C01 fresh B2br overlay: existing synthetic posting plus read-only whole-shift basis.
# Isolated private Unix socket, fresh loopback HTTPS, no external gateway.
# Validate dependencies before the env scrub (TAUKEI_PG_BIN is normalized).
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$script_dir/synthetic-preflight.sh"
require_synthetic_pg_tools
# Re-exec without inherited PostgreSQL, proxy, TLS, or application configuration.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  exec env -i PATH="$PATH" HOME="$HOME" LC_ALL=C bash -c 'script=$1; shift; source "$script" "$@"' bash "$0" "$@"
fi
[[ $# -le 1 ]] || exit 2
mode=${1:-full}
case "$mode" in full|smoke|populated) ;; *) exit 2 ;; esac
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
[[ -f apps/api/dist/main.js ]]
scratch=$(mktemp -d /tmp/bakaris-strict-c01.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'if [[ $- == *e* ]]; then failed_stop=1; printf "Strict C01 fixture failed at line %s\n" "$LINENO" >&2; fi' ERR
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
for id in server client manager witness other; do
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
manager_pin=$(openssl x509 -in "$scratch/manager.crt" -noout -fingerprint -sha256 | cut -d= -f2)
other_pin=$(openssl x509 -in "$scratch/other.crt" -noout -fingerprint -sha256 | cut -d= -f2)
pins="$pin,$manager_pin,$witness_pin"
export TAUKEI_MTLS_PINS="$pins" TAUKEI_MTLS_KEY="$scratch/server.key" TAUKEI_MTLS_CA="$scratch/ca.crt" TAUKEI_MTLS_CERT="$scratch/server.crt"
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
    [[ ! -f $scratch/response ]] || cat "$scratch/response" >&2
    failed_stop=1
    return 1
  fi
}

# Three separately pre-authorized identities and independent real TLS peers.
psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO staff(id,display_name,role) VALUES ('clerk-bakaris-synthetic','Synthetic Cashier','cashier'), ('manager-bakaris-synthetic','Synthetic Manager','manager');
INSERT INTO outlet_memberships VALUES ('clerk-bakaris-synthetic','outlet-bakaris-synthetic','cashier',true), ('manager-bakaris-synthetic','outlet-bakaris-synthetic','manager',true);
INSERT INTO menu_items VALUES ('rice','Rice',500,true),('rival','Rival',500,true);
INSERT INTO outlet_products VALUES ('outlet-bakaris-synthetic','rice'),('outlet-bakaris-synthetic','rival');
INSERT INTO modifiers VALUES ('egg','Egg',150,true);
INSERT INTO product_modifiers VALUES ('rice','egg'),('rival','egg');
SQL
for cert in client manager witness; do
  case "$cert" in client) enrollment_pin=$pin ;; manager) enrollment_pin=$manager_pin ;; witness) enrollment_pin=$witness_pin ;; esac
  challenge=$(openssl rand -hex 32)
  digest=$(printf %s "$challenge" | openssl dgst -sha256 -binary | od -An -tx1 | tr -d '[:space:]')
  psql -Xq -v ON_ERROR_STOP=1 -v pin="$enrollment_pin" -v digest="$digest" <<'SQL'
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at)
VALUES ('bakaris-synthetic','outlet-bakaris-synthetic',:'pin',decode(:'digest','hex'),'owner-bakaris-synthetic',now()+interval '1 minute');
SQL
  printf '{"challenge":"%s"}' "$challenge" >"$scratch/body"
  request 200 "$cert" pos.bakaris-synthetic.test /catalog/enroll auth -X POST --json "$scratch/body"
  request 403 "$cert" pos.bakaris-synthetic.test /catalog/enroll auth -X POST --json "$scratch/body"
done
for role in cashier manager; do
  actor=clerk-bakaris-synthetic
  [[ $role == manager ]] && actor=manager-bakaris-synthetic
  node --input-type=module - "$actor" >"$scratch/$role" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic',process.argv[2],1));
JS
done
request 200 client pos.bakaris-synthetic.test /health/ready -
request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
request 404 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
stop_api

# The strict flag by itself cannot qualify a baseline fixture.
start_api strict-missing.log TAUKEI_STRICT_CATALOG=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
request 503 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
stop_api

[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
psql -Xq -v ON_ERROR_STOP=1 -v cashier_pin="$pin" -v manager_pin="$manager_pin" -v owner_pin="$witness_pin" -f tests/bakaris-strict-authority.sql
# Only evidence, not a runtime-derived pin. Readiness uses a reviewed literal.
printf 'Observed private fixture contract SHA256: %s\n' "$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT strict_catalog.contract_digest()')"

start_api stage-a.log TAUKEI_STRICT_CATALOG=enabled
request 200 client pos.bakaris-synthetic.test /health/ready -
request 200 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
stop_api
start_api stage-b0-missing.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
request 503 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
stop_api
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
psql -Xq -v ON_ERROR_STOP=1 -f tests/bakaris-strict-cash-authority.sql
printf 'Observed B0 fixture contract SHA256: %s\n' "$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT strict_cash.contract_digest()')"
start_api b0-readonly.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled
request 200 client pos.bakaris-synthetic.test /health/ready -
stop_api
start_api missing-b1.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_POSTING=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
sql(){ psql -XAt -v ON_ERROR_STOP=1 "$@"; }
# Full row fingerprints and actual cache/last_value/is_called for all sequences.
snapshot(){
  sql <<'SQL' >"$scratch/$1.rows"
SELECT format('SELECT %L,count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),''[]''::jsonb)::text) FROM %I.%I t',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle','strict_post','strict_drawer_read') AND c.relkind='r' ORDER BY n.nspname,c.relname
\gexec
SQL
  sql <<'SQL' >"$scratch/$1.seq"
SELECT format('SELECT %L,%s,last_value,is_called FROM %I.%I',n.nspname||'.'||c.relname,s.seqcache,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_sequence s ON s.seqrelid=c.oid
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle','strict_post','strict_drawer_read') ORDER BY n.nspname,c.relname
\gexec
SQL
  awk -F'|' '$2 != 1 {exit 1}' "$scratch/$1.seq"
}
unchanged(){
  cmp "$scratch/$1.rows" "$scratch/$2.rows"
  cmp "$scratch/$1.seq" "$scratch/$2.seq"
  printf 'Full unchanged rows=%s sequences=%s: %s -> %s\n' "$(wc -l <"$scratch/$1.rows" | tr -d ' ')" "$(wc -l <"$scratch/$1.seq" | tr -d ' ')" "$1" "$2"
}
changed_only(){
  local before=$1 after=$2 expected=$3 actual
  actual=$({ diff "$scratch/$before.rows" "$scratch/$after.rows" || [[ $? == 1 ]]; } | awk '/^< /{sub(/^< /,"");split($0,a,"|");print a[1]}' | sort | paste -sd, -)
  [[ $actual == "$expected" ]] || { printf 'Unexpected row changes %s -> %s: %s expected %s\n' "$before" "$after" "$actual" "$expected" >&2; exit 1; }
  cmp "$scratch/$before.seq" "$scratch/$after.seq"
  printf 'Exact allowed row changes %s -> %s: %s\n' "$before" "$after" "$actual"
}
# Tests use actual PostgreSQL 18 settings; not power-loss proof.
sql -c "SELECT 'WAL fixture',current_setting('server_version'),current_setting('synchronous_commit'),current_setting('fsync'),current_setting('full_page_writes')"
# A first allocation may set is_called without increasing last_value.
seq_one(){
  local before=$1 after=$2
  paste -d '|' "$scratch/$before.seq" "$scratch/$after.seq" | awk -F'|' '
    $1!=$5 || $2!=1 || $6!=1 || $8!="t" {exit 1}
    $4=="t" && $7!=$3+1 {exit 1}
    $4=="f" && $7!=$3 {exit 1}
    END{if(NR!=2)exit 1}'
  echo "Observed one allocation per CACHE1 sequence: $before -> $after"
}
rows_only(){
  local before=$1 after=$2 expected=$3 actual
  actual=$({ diff "$scratch/$before.rows" "$scratch/$after.rows" || [[ $? == 1 ]]; } | awk '/^< /{sub(/^< /,"");split($0,a,"|");print a[1]}' | sort | paste -sd, -)
  [[ $actual == "$expected" ]] || { echo "Unexpected row changes $before -> $after: $actual expected $expected" >&2; exit 1; }
}

# Install exact original B2br, on this fresh B0 only.
sql -f tests/bakaris-strict-posting-authority.sql >/dev/null
export TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_POSTING=enabled
start_api original-b2br.log
request 200 client pos.bakaris-synthetic.test /health/ready -
request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
jq 'del(.schemaVersion,.openingEvidenceEligible)' "$scratch/response" >"$scratch/scope"
printf '{}' >"$scratch/noop"
request 404 client pos.bakaris-synthetic.test /catalog/strict/drawer/read cashier -X POST --json "$scratch/noop"
uuid(){ printf '00000000-0000-0000-0000-%012d' "$1"; }
opening_json(){
  jq -n --arg id "$(uuid "$1")" --arg shift "$2" --slurpfile scope "$scratch/scope" '{intentId:$id,shiftId:$shift,openingSen:20000,expectedScope:$scope[0]}' >"$scratch/$3"
}
quote_json(){
  jq -n --arg id "$(uuid "$1")" --arg prod "$2" --slurpfile scope "$scratch/scope" '{requestId:$id,shiftId:"strict-open",items:[{productId:$prod,quantity:1,modifiers:[]}],expectedScope:$scope[0]}' >"$scratch/$3"
}
post(){ request "$1" client pos.bakaris-synthetic.test "$2" cashier -X POST --json "$scratch/$3"; }
# Bounded, scratch-only loopback TLS client for actual waiter and deliberately
# dropped post-commit response (do not consume the response body).
cat >"$scratch/waiter.mjs" <<'JS'
import {readFileSync,writeFileSync} from 'node:fs';
import https from 'node:https';
const [dir,port,path,input,auth,mode,certName='client']=process.argv.slice(2);
const token=readFileSync(dir+'/'+auth,'utf8').trim().slice('Authorization: '.length);
const body=readFileSync(dir+'/'+input);
const req=https.request({hostname:'127.0.0.1',servername:'pos.bakaris-synthetic.test',port:Number(port),
 path:'/api/v1'+path,method:'POST',minVersion:'TLSv1.3',rejectUnauthorized:true,
 ca:readFileSync(dir+'/ca.crt'),cert:readFileSync(dir+'/'+certName+'.crt'),key:readFileSync(dir+'/'+certName+'.key'),
 headers:{Host:'pos.bakaris-synthetic.test',Authorization:token,'Content-Type':'application/json','Content-Length':body.length}},res=>{
  if(mode==='drop'){
    if(res.statusCode!==200){console.error('Expected committed 200, got '+res.statusCode);process.exitCode=1;res.destroy();return;}
    // Response headers can only arrive after DatabaseService COMMIT. No body readback.
    res.destroy();req.destroy();process.stdout.write('dropped');return;
  }
  const chunks=[];res.on('data',d=>chunks.push(d));res.on('end',()=>{
    writeFileSync(dir+'/waiter-response',Buffer.concat(chunks));process.stdout.write(String(res.statusCode));
  });
 });
req.on('error',e=>{console.error(e.code||e.message);process.exitCode=1});
req.setTimeout(35000,()=>req.destroy(new Error('strict waiter timeout')));
req.end(body);
JS
wait_blocked(){
  local label=$1 n blocked=0
  for _ in {1..120}; do
    n=$(sql -c "SELECT count(*) FROM pg_stat_activity w WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_drawer_read_command%' AND w.wait_event_type='Lock' AND EXISTS (SELECT FROM pg_stat_activity b WHERE b.application_name='c01-holder' AND b.pid=ANY(pg_blocking_pids(w.pid)))")
    if [[ $n == 1 ]]; then blocked=1; break; fi
    sleep .05
  done
  [[ $blocked == 1 ]] || { echo "Missing actual API blocker: $label" >&2; exit 1; }
  sql -c "SELECT w.pid,w.wait_event_type,w.wait_event,pg_blocking_pids(w.pid),b.pid,b.application_name FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_drawer_read_command%' AND b.application_name='c01-holder'"
  echo "Actual pg_blocking_pids RPC waiter: $label"
}
start_runtime_holder(){
  local op=$1 body=$2 end=$3 expiry
  rm -f "$scratch/held" "$scratch/release"
  expiry=$(verified_expiry cashier)
  cat >"$scratch/holder.sql" <<SQL
BEGIN;
SELECT current_user,current_setting('synchronous_commit'),current_setting('fsync'),current_setting('full_page_writes');
SELECT public.strict_drawer_read_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$expiry,:'op',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
$end;
SQL
  start_child drill env PGAPPNAME=c01-holder psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v op="$op" -v body="$(cat "$scratch/$body")" -f "$scratch/holder.sql" >"$scratch/holder.log" 2>&1
  for _ in {1..100}; do [[ -f $scratch/held ]] && break; sleep .05; done
  [[ -f $scratch/held ]] || { cat "$scratch/holder.log" >&2; exit 1; }
}
start_gate_holder(){
  rm -f "$scratch/held" "$scratch/release"
  cat >"$scratch/gate.sql" <<SQL
BEGIN;
SELECT pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
ROLLBACK;
SQL
  start_child drill env PGAPPNAME=c01-holder psql -XAt -v ON_ERROR_STOP=1 -f "$scratch/gate.sql" >"$scratch/holder.log" 2>&1
  for _ in {1..100}; do [[ -f $scratch/held ]] && break; sleep .05; done
  [[ -f $scratch/held ]]
}
start_waiter(){
  start_child listener node "$scratch/waiter.mjs" "$scratch" "$port" "$1" "$2" "${3:-cashier}" normal "${4:-client}" >"$scratch/waiter-status"
}
release_waiter(){
  local expected=$1
  touch "$scratch/release"
  finish_child "$drill"; drill=
  finish_child "$listener"; listener=
  [[ $(cat "$scratch/waiter-status") == "$expected" ]] || { cat "$scratch/holder.log" "$scratch/waiter-response" >&2; exit 1; }
}

prepare_json(){
  local intent=$1 quote=$2 tender=$3 dest=$4
  jq -n --arg id "$(uuid "$intent")" --slurpfile q "$scratch/$quote" --slurpfile sc "$scratch/scope" --argjson tender "$tender"    '{intentId:$id,requestId:$q[0].requestId,shiftId:$q[0].shiftId,quoteFingerprint:$q[0].quoteFingerprint,totalSen:$q[0].totalSen,tenderedSen:$tender,changeSen:($tender-$q[0].totalSen),expectedScope:$sc[0]}' >"$scratch/$dest"
}

verified_expiry(){
  node --input-type=module - "$scratch" "$1" <<'JS'
import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';const require=createRequire(import.meta.url);
const {loadConfig}=require('./apps/api/dist/config.js');
const {DatabaseService}=require('./apps/api/dist/database.service.js');
const {AuthService,verifiedBearerExpiry}=require('./apps/api/dist/auth.service.js');
const [dir,name]=process.argv.slice(2),auth=readFileSync(dir+'/'+name,'utf8').trim().slice('Authorization: '.length);
const cfg=loadConfig(),db=new DatabaseService(cfg);
try {
 const principal=await new AuthService(cfg,db).authenticate({authorization:auth,host:'pos.bakaris-synthetic.test',method:'POST'},'bearer');
 assert.equal(principal.staffId,'clerk-bakaris-synthetic');assert.equal(principal.sessionVersion,1);
 const expiry=verifiedBearerExpiry(principal);assert.ok(Number.isSafeInteger(expiry)&&Date.now()/1000<expiry);
 process.stdout.write(String(expiry));
} finally { await db.onModuleDestroy(); }
JS
}
wait_epoch(){
  local expiry=$1
  for _ in {1..450}; do
    [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())>=$expiry") == t ]] && return 0
    sleep .05
  done
  return 1
}
sql_must_deny(){
  local statement=$1 match=$2
  if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "$statement" >"$scratch/refusal.out" 2>"$scratch/refusal.err"; then
    echo 'Unexpected runtime direct call' >&2; exit 1
  fi
  grep -q "$match" "$scratch/refusal.err"
}
# Independent oracle deliberately does not use valid_ledger/valid_state or marks_match.
oracle(){
 local n=$1 totals=$2
 sql -v n="$n" -v totals="$totals" <<'SQL'
SELECT set_config('strict_test.expected_n',:'n',false) AS expected_n,set_config('strict_test.expected_total',:'totals',false) AS expected_total;
DO $$
DECLARE n int:=current_setting('strict_test.expected_n')::int; amount int:=current_setting('strict_test.expected_total')::int;
BEGIN
 IF (SELECT count(*) FROM strict_post.ledger)<>n OR (SELECT coalesce(sum(total_sen),0) FROM public.payments)<>amount
 OR (SELECT count(*) FROM public.checkouts)<>n OR (SELECT count(*) FROM public.orders)<>n
 OR (SELECT count(*) FROM public.payments)<>n OR (SELECT count(*) FROM public.receipts)<>n
 OR (SELECT count(*) FROM public.payment_allocations)<>n OR (SELECT count(*) FROM public.checkout_requests)<>n
 OR (SELECT count(*) FROM public.practice_receipts)<>n OR (SELECT count(*) FROM public.outbox_events)<>n
 OR (SELECT count(*) FROM public.kitchen_tickets)<>n OR (SELECT count(*) FROM public.station_print_pairs)<>n
 OR (SELECT count(*) FROM public.order_items)<>(SELECT coalesce(sum(jsonb_array_length(q.cart->'items')),0) FROM strict_post.ledger l JOIN strict_post.quotes q USING(site_id,request_id))
 THEN RAISE EXCEPTION 'Independent cardinality mismatch'; END IF;
 IF EXISTS(SELECT FROM strict_post.ledger l
   LEFT JOIN strict_post.intents i ON i.site_id=l.site_id AND i.intent_id=l.intent_id
   LEFT JOIN strict_post.quotes q ON q.site_id=i.site_id AND q.request_id=i.request_id
   LEFT JOIN strict_post.permits pp ON pp.tx=i.tx AND pp.op='PREPARE'
   LEFT JOIN strict_post.permits sp ON sp.tx=l.tx AND sp.op='SETTLE'
   LEFT JOIN strict_post.terminals st ON st.tx=sp.tx AND st.outcome='COMMITTED'
   LEFT JOIN public.checkouts c ON c.id=i.request_id::text
   LEFT JOIN public.orders o ON o.checkout_id=c.id
   LEFT JOIN public.payments p ON p.checkout_id=c.id AND p.sale_id=o.sale_id
   LEFT JOIN public.payment_allocations a ON a.payment_id=p.id AND a.order_id=o.id
   LEFT JOIN public.receipts r ON r.payment_id=p.id AND r.order_id=o.id
   LEFT JOIN public.checkout_requests req ON req.idempotency_key=i.request_id::text AND req.checkout_id=c.id
   LEFT JOIN public.practice_receipts pr ON pr.site_id=i.site_id AND pr.request_id=i.request_id
   LEFT JOIN public.outbox_events e ON e.order_id=o.id AND e.sale_id=o.sale_id
   LEFT JOIN public.kitchen_tickets k ON k.order_id=o.id
   LEFT JOIN public.station_print_pairs pair ON pair.site_id=i.site_id AND pair.request_id=i.request_id
   WHERE i.intent_id IS NULL OR q.request_id IS NULL OR pp.tx IS NULL OR sp.tx IS NULL OR st.tx IS NULL
    OR l.prepare_tx<>i.tx OR l.tx=i.tx OR c.id IS NULL OR o.id IS NULL OR p.id IS NULL OR r.id IS NULL OR a.payment_id IS NULL
    OR req.idempotency_key IS NULL OR pr.request_id IS NULL OR e.id IS NULL OR k.order_id IS NULL OR pair.request_id IS NULL
    OR c.status<>'paid' OR c.order_id<>o.id OR c.shift_id<>i.shift_id OR c.staff_id<>i.scope->>'staffId'
    OR c.outlet_id<>i.outlet_id OR c.merchant_id<>i.merchant_id OR o.total_sen<>i.total_sen OR o.revision<>1
    OR (p.total_sen,p.tendered_sen,p.change_sen)<>(i.total_sen,i.tendered_sen,i.change_sen) OR p.method<>'cash' OR p.status<>'settled'
    OR a.amount_sen<>i.total_sen OR r.total_sen<>i.total_sen OR (l.order_id,l.sale_id,l.payment_id,l.receipt_id,l.event_id,l.order_number,l.receipt_number)
       IS DISTINCT FROM (o.id,o.sale_id,p.id,r.id,e.id,o.order_number,r.receipt_number)
    OR req.payload_fingerprint<>encode(sha256(convert_to(jsonb_build_array(i.request_id,i.basket,i.tendered_sen)::text,'UTF8')),'hex')
    OR req.response IS DISTINCT FROM l.result-'installationId'-'outletId'-'requestId'-'shiftId'-'practice'
    OR req.response ? 'paymentId' OR req.response ? 'receiptNumber'
    OR pr.result IS DISTINCT FROM l.result
    OR req.response->>'orderNumber'<>o.order_number::text OR req.response->>'receiptId'<>r.id::text
    OR e.payload IS DISTINCT FROM jsonb_build_object('schemaVersion',1,'type','order.updated','eventId',e.id::text,'orderId',o.id::text,'saleId',o.sale_id::text,
       'checkoutId',c.id,'revision',1,'status','paid','createdAt',to_char(o.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'))
    OR e.status<>'pending' OR e.attempts<>0 OR e.claimed_at IS NOT NULL OR e.claimed_by IS NOT NULL OR e.published_at IS NOT NULL OR e.last_error IS NOT NULL
    OR k.revision<>0 OR k.event_id IS NOT NULL OR k.stage IS NOT NULL OR k.event_payload IS NOT NULL OR k.installation_id<>l.site_id
    OR k.merchant_id<>l.merchant_id OR k.outlet_id<>l.outlet_id OR pair.claimed_at IS NOT NULL
    OR (pair.order_id,pair.receipt_id,pair.event_id)<>(o.id,r.id,e.id)
    OR EXISTS(SELECT FROM strict_post.active_claims ac WHERE ac.site_id=i.site_id AND ac.intent_id=i.intent_id)
 ) THEN RAISE EXCEPTION 'Independent posting join mismatch'; END IF;
 IF EXISTS(SELECT FROM strict_post.ledger l JOIN strict_post.quotes q USING(site_id,request_id)
   CROSS JOIN LATERAL jsonb_array_elements(q.snapshot->'items') WITH ORDINALITY lines(v,n)
   LEFT JOIN public.order_items oi ON oi.order_id=l.order_id AND oi.line_number=lines.n
   WHERE oi.order_id IS NULL OR
     (oi.product_id,oi.product_name,oi.unit_base_price_sen,oi.quantity,oi.modifiers,oi.line_total_sen) IS DISTINCT FROM
     (v->>'id',v->>'name',(v->>'priceSen')::int,(v->>'quantity')::int,v->'modifiers',(v->>'lineSen')::int)
   OR (l.result->'lines'->(lines.n::int-1)->>'unitPriceSen')::int <> (v->>'lineSen')::int/(v->>'quantity')::int
 ) THEN RAISE EXCEPTION 'Independent ordered line/base+extras mismatch'; END IF;
 IF EXISTS(SELECT FROM public.cash_intents) OR EXISTS(SELECT FROM public.no_cash_releases) OR EXISTS(SELECT FROM public.cash_resolutions)
 OR EXISTS(SELECT FROM public.intent_authority) OR EXISTS(SELECT FROM public.practice_abandonments)
 OR EXISTS(SELECT FROM public.practice_attempts) OR EXISTS(SELECT FROM public.practice_inspections) OR EXISTS(SELECT FROM public.practice_witnesses)
 OR EXISTS(SELECT FROM public.retired_idempotency_keys) OR EXISTS(SELECT FROM public.menu_changes)
 THEN RAISE EXCEPTION 'Unexpected legacy/print/finance control rows'; END IF;
END $$;
SELECT 'Independent ledger/payment/receipt/outbox/placeholder/print pair oracle',count(*),coalesce(sum(total_sen),0) FROM strict_post.ledger;
SQL
}

if [[ $mode == populated ]]; then
 opening_json 12 strict-open open
 post 200 /catalog/opening open
 quote_json 23 rice quote
 jq '.items=[{productId:"rice",quantity:2,modifiers:["egg"]}]' "$scratch/quote" >"$scratch/qbody"
 post 200 /catalog/strict/quote qbody
 cp "$scratch/response" "$scratch/q1"
 prepare_json 32 q1 1500 prep1
 post 200 /catalog/strict/prepare prep1
 post 200 /catalog/strict/settle prep1
 cp "$scratch/response" "$scratch/history"
 snapshot populated
 stop_api
 if sql -f tests/bakaris-strict-drawer-read-authority.sql >"$scratch/populated.out" 2>"$scratch/populated.err"; then
  echo 'Unexpected C01 overlay on populated B2br' >&2; exit 1
 fi
 grep -q 'Expected pristine stopped B2br disposable fixture for C01' "$scratch/populated.err"
 [[ $(sql -c "SELECT to_regnamespace('strict_drawer_read') IS NULL AND has_function_privilege('taukei_app','public.strict_post_ready()','EXECUTE')") == t ]]
 snapshot after_refusal
 unchanged populated after_refusal
 start_api prior-preserved.log
 request 200 client pos.bakaris-synthetic.test /health/ready -
 post 200 /catalog/strict/lookup prep1
 cmp "$scratch/history" "$scratch/response"
 snapshot prior_replay
 unchanged populated prior_replay
 stop_api
 echo 'C01 populated original B2br refusal PASS, no marker or grant/data conversion'
 exit 0
fi
stop_api
unset TAUKEI_STRICT_CATALOG_POSTING
export TAUKEI_STRICT_CATALOG_DRAWER_READ=enabled
start_api absent-c01.log
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
[[ $(sql -c 'SHOW data_directory') -ef "$scratch/db" ]]
snapshot pristine
sql -f tests/bakaris-strict-drawer-read-authority.sql >/dev/null
printf 'Observed C01 fixture contract SHA256: %s\n' "$(sql -c 'SELECT strict_drawer_read.contract_digest()')"
sql -c "SELECT n.nspname||'.'||p.proname,encode(sha256(convert_to(p.prosrc,'UTF8')),'hex'),p.proconfig FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE (n.nspname='public' AND p.proname IN ('strict_drawer_read_ready','strict_drawer_read_command')) OR (n.nspname='strict_drawer_read' AND p.proname='contract_digest') ORDER BY 1"
snapshot clean
start_api c01.log
request 200 client pos.bakaris-synthetic.test /health/ready -
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
jq 'del(.schemaVersion,.role)' "$scratch/response" >"$scratch/manager-scope"
request 200 witness pos.bakaris-synthetic.test /catalog/strict/scope auth
jq 'del(.schemaVersion,.role)' "$scratch/response" >"$scratch/owner-scope"
jq -n --slurpfile sc "$scratch/manager-scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/read-manager"
jq -n --slurpfile sc "$scratch/owner-scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/read-owner"
read_manager(){ request "$1" manager pos.bakaris-synthetic.test /catalog/strict/drawer/read manager -X POST --json "$scratch/${2:-read-manager}"; }
read_owner(){ request "$1" witness pos.bakaris-synthetic.test /catalog/strict/drawer/read auth -X POST --json "$scratch/${2:-read-owner}"; }
opening_json 12 strict-open open
post 200 /catalog/opening open
snapshot opened
read_manager 200
jq -e '.basisComplete and (.unresolved|not) and .openingSen==20000 and .cashSalesSen==0 and .movementSen==0 and .expectedSen==20000 and .observedRevision.ledgerCount==0 and (.countAvailable|not) and (.witnessAvailable|not) and (.closeAvailable|not)' "$scratch/response" >/dev/null
snapshot opened_read
unchanged opened opened_read
if [[ $mode == smoke ]]; then
 quote_json 23 rice quote
 jq '.items=[{productId:"rice",quantity:2,modifiers:["egg"]}]' "$scratch/quote" >"$scratch/qbody"
 post 200 /catalog/strict/quote qbody
 cp "$scratch/response" "$scratch/q1"
 prepare_json 32 q1 1500 prep1
 post 200 /catalog/strict/prepare prep1
 read_manager 200
 jq -e '.unresolved and (.basisComplete|not) and .expectedSen==20000' "$scratch/response" >/dev/null
 post 200 /catalog/strict/settle prep1
 snapshot posted
 read_manager 200
 jq -e '.basisComplete and (.unresolved|not) and .expectedSen==21300 and .observedRevision.ledgerCount==1' "$scratch/response" >/dev/null
 snapshot posted_read
 unchanged posted posted_read
 oracle 1 1300
 stop_api
 echo 'C01 smoke PASS'
 exit 0
fi

# Independent reconstruction of every returned monetary basis array from the
# actual whole-shift DB rows. It does not call C01 basis or old valid_ledger.
basis_oracle(){
 local file=$1 n=$2 amount=$3 pending=$4
 jq -e --argjson n "$n" --argjson sales "$amount" --argjson pending "$pending" '
 .observedRevision.ledgerCount==$n and .basis.observedRevision.ledgerCount==$n and
 .cashSalesSen==$sales and .openingSen==20000 and .movementSen==0 and .expectedSen==20000+$sales and
 .unresolved==$pending and .basisComplete==($pending|not) and .provisional and .practice and
 (.countAvailable|not) and (.witnessAvailable|not) and (.closeAvailable|not) and
 (.cashAcceptanceAvailable|not) and (.settlementAvailable|not) and
 .observedRevision.basisFingerprint==.basisFingerprint and
 (.basis.ledger|length)==$n and (.basis.checkouts|length)==$n and (.basis.orders|length)==$n and
 (.basis.payments|length)==$n and (.basis.allocations|length)==$n and (.basis.receipts|length)==$n and
 (.basis.checkoutRequests|length)==$n and (.basis.practiceReceipts|length)==$n' "$scratch/$file" >/dev/null
 sql -v body="$(cat "$scratch/$file")" <<'SQL' >"$scratch/basis-oracle.out"
SET TimeZone='UTC';
SET DateStyle='ISO, YMD';
WITH evidence AS (SELECT :'body'::jsonb j), v AS (SELECT j,j->'basis' b FROM evidence)
SELECT 'INDEPENDENT_BASIS',(
 b->'opening'=(SELECT to_jsonb(o) FROM public.practice_opening_intents o WHERE o.committed_shift_id=b->>'shiftId' AND o.decision='COMMITTED' AND o.site_id=b->>'installationId')
 AND b->'ledger'=coalesce((SELECT jsonb_agg(to_jsonb(l) ORDER BY l.request_id) FROM strict_post.ledger l
   WHERE l.shift_id=b->>'shiftId' AND l.site_id=b->>'installationId' AND l.outlet_id=b->>'outletId' AND l.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'checkouts'=coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.id) FROM public.checkouts c
   WHERE c.shift_id=b->>'shiftId' AND c.outlet_id=b->>'outletId' AND c.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'orders'=coalesce((SELECT jsonb_agg(to_jsonb(o) ORDER BY o.id) FROM public.orders o
   WHERE o.shift_id=b->>'shiftId' AND o.outlet_id=b->>'outletId' AND o.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'orderItems'=coalesce((SELECT jsonb_agg(to_jsonb(i) ORDER BY i.order_id,i.line_number) FROM public.order_items i JOIN public.orders o ON o.id=i.order_id
   WHERE o.shift_id=b->>'shiftId' AND o.outlet_id=b->>'outletId' AND o.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'payments'=coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id) FROM public.payments p JOIN public.checkouts c ON c.id=p.checkout_id
   WHERE c.shift_id=b->>'shiftId' AND c.outlet_id=b->>'outletId' AND c.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'allocations'=coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.payment_id,a.order_id) FROM public.payment_allocations a JOIN public.orders o ON o.id=a.order_id
   WHERE o.shift_id=b->>'shiftId' AND o.outlet_id=b->>'outletId' AND o.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'receipts'=coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.id) FROM public.receipts r JOIN public.orders o ON o.id=r.order_id
   WHERE o.shift_id=b->>'shiftId' AND o.outlet_id=b->>'outletId' AND o.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'checkoutRequests'=coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.idempotency_key) FROM public.checkout_requests r JOIN public.checkouts c ON c.id=r.checkout_id
   WHERE c.shift_id=b->>'shiftId' AND c.outlet_id=b->>'outletId' AND c.merchant_id=b->>'merchantId'),'[]'::jsonb)
 AND b->'practiceReceipts'=coalesce((SELECT jsonb_agg(to_jsonb(r) ORDER BY r.site_id,r.request_id) FROM public.practice_receipts r JOIN public.station_quotes q USING(site_id,request_id)
   WHERE q.shift_key=b->>'shiftId' AND r.site_id=b->>'installationId'),'[]'::jsonb)
 AND (b->>'cashSalesSen')::bigint=(SELECT coalesce(sum(p.total_sen::bigint),0) FROM public.payments p JOIN public.checkouts c ON c.id=p.checkout_id
   WHERE c.shift_id=b->>'shiftId' AND c.outlet_id=b->>'outletId' AND c.merchant_id=b->>'merchantId' AND p.status='settled' AND p.method='cash')
 AND (b->'observedRevision'->>'ledgerCount')::bigint=(SELECT count(*) FROM strict_post.ledger l WHERE l.site_id=b->>'installationId'
   AND l.shift_id=b->>'shiftId' AND l.outlet_id=b->>'outletId' AND l.merchant_id=b->>'merchantId')
 AND j->>'basisFingerprint'=encode(sha256(convert_to(jsonb_build_array('strict-drawer-basis-c01-v1',b)::text,'UTF8')),'hex')
 AND (j->>'unresolved')::boolean=EXISTS(SELECT FROM strict_post.active_claims a WHERE a.site_id=b->>'installationId' AND a.outlet_id=b->>'outletId')
) FROM v;
SQL
 grep -qx 'INDEPENDENT_BASIS|t' "$scratch/basis-oracle.out"
 echo "Independent whole-shift arrays/digest, cardinality=$n sales=$amount unresolved=$pending PASS"
}
manager_expiry(){
  node --input-type=module - "$scratch" <<'JS'
import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';const require=createRequire(import.meta.url);
const {loadConfig}=require('./apps/api/dist/config.js');
const {DatabaseService}=require('./apps/api/dist/database.service.js');
const {AuthService,verifiedBearerExpiry}=require('./apps/api/dist/auth.service.js');
const dir=process.argv[2],auth=readFileSync(dir+'/manager','utf8').trim().slice('Authorization: '.length);
const scope=JSON.parse(readFileSync(dir+'/manager-scope','utf8'));
const cfg=loadConfig(),db=new DatabaseService(cfg);
try {
 const principal=await new AuthService(cfg,db).authenticate({authorization:auth,host:'pos.bakaris-synthetic.test',method:'POST'},'bearer');
 assert.equal(principal.staffId,scope.staffId);assert.equal(principal.sessionVersion,scope.sessionVersion);
 const exp=verifiedBearerExpiry(principal);assert.ok(Number.isSafeInteger(exp)&&Date.now()/1000<exp);
 process.stdout.write(String(exp));
} finally { await db.onModuleDestroy(); }
JS
}
start_read_holder(){
 local exp ver
 exp=$(manager_expiry); ver=$(jq -r .sessionVersion "$scratch/manager-scope")
 rm -f "$scratch/held" "$scratch/release"
 cat >"$scratch/read-holder.sql" <<SQL
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT current_user,current_setting('transaction_isolation');
SELECT public.strict_drawer_read_command('bakaris-synthetic','pos.bakaris-synthetic.test','manager-bakaris-synthetic',$ver,'$manager_pin',$exp,'drawer-read',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
COMMIT;
SQL
 start_child drill env PGAPPNAME=c01-holder psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v body="$(cat "$scratch/read-manager")" -f "$scratch/read-holder.sql" >"$scratch/holder.log" 2>&1
 for _ in {1..120}; do [[ -f $scratch/held ]] && break; sleep .05; done
 [[ -f $scratch/held ]] || { cat "$scratch/holder.log" >&2; exit 1; }
 grep -qx 'taukei_app|read committed' "$scratch/holder.log"
 grep '^{' "$scratch/holder.log" >"$scratch/held-basis"
}
mint_manager_short(){
 node --input-type=module - "$scratch" <<'JS'
import {createHmac} from 'node:crypto';import {writeFileSync,readFileSync} from 'node:fs';
const dir=process.argv[2],now=Math.floor(Date.now()/1000),exp=now+14,scope=JSON.parse(readFileSync(dir+'/manager-scope','utf8'));
const b=v=>Buffer.from(JSON.stringify(v)).toString('base64url');
const data=b({alg:'HS256',typ:'JWT'})+'.'+b({sub:scope.staffId,iss:'taukei-local-auth',aud:'taukei-api',sv:scope.sessionVersion,iat:now,exp,inst:'bakaris-synthetic'});
writeFileSync(dir+'/manager-short','Authorization: Bearer '+data+'.'+createHmac('sha256',process.env.AUTH_JWT_SECRET).update(data).digest('base64url'));
writeFileSync(dir+'/manager-short-exp',String(exp));
JS
}

[[ $mode == full ]]
# Exact runtime grants and unavailable surfaces; C01 adds no write op.
runtime_functions=$(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT n.nspname||'.'||p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND p.prosecdef AND has_function_privilege(p.oid,'EXECUTE') ORDER BY 1")
[[ $runtime_functions == $'public.api_authorize_bearer\npublic.api_installation_ready\npublic.strict_drawer_read_command\npublic.strict_drawer_read_ready\npublic.synthetic_site_ready' ]]
printf 'Exact five runtime definer grants:\n%s\n' "$runtime_functions"
sql_must_deny 'SELECT public.strict_post_ready()' 'permission denied'
sql_must_deny "SELECT public.strict_post_command(NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL)" 'permission denied'
sql_must_deny "SELECT public.practice_cash(NULL,NULL,NULL,NULL,NULL,NULL,NULL)" 'permission denied'
sql_must_deny "SELECT * FROM strict_drawer_read.marker" 'permission denied'
for route in count count/lookup witness close recount movement no-cash release resolve; do
  jq '.+{countId:"00000000-0000-0000-0000-000000000099",countedSen:20000,reason:"synthetic evidence"}' "$scratch/read-manager" >"$scratch/disabled-body"
  request 404 manager pos.bakaris-synthetic.test "/catalog/strict/drawer/$route" manager -X POST --json "$scratch/disabled-body"
done
for route in /cash/drawer/strict-open /synthetic/shifts/strict-open/close /catalog/practice /catalog/dispatch /catalog/strict/no-cash/propose /sales /reports/sales; do
 request 404 manager pos.bakaris-synthetic.test "$route" manager -X POST --json "$scratch/disabled-body"
done
exp=$(manager_expiry)
for op in count count-lookup witness close recount movement no-cash release resolve report; do
 sql_must_deny "SELECT public.strict_drawer_read_command('bakaris-synthetic','pos.bakaris-synthetic.test','manager-bakaris-synthetic',1,'$manager_pin',$exp,'$op','{}'::jsonb)" STAFF_FORBIDDEN
done
jq -n --slurpfile sc "$scratch/scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/read-cashier"
post 403 /catalog/strict/drawer/read read-cashier
request 403 client pos.bakaris-synthetic.test /catalog/strict/drawer/read manager -X POST --json "$scratch/read-manager"
request 403 manager pos.bakaris-synthetic.test /catalog/strict/drawer/read cashier -X POST --json "$scratch/read-manager"
request 403 other pos.bakaris-synthetic.test /catalog/strict/drawer/read manager -X POST --json "$scratch/read-manager"
request 421 manager wrong.example.org /catalog/strict/drawer/read manager -X POST --json "$scratch/read-manager"
request 400 manager pos.bakaris-synthetic.test '/catalog/strict/drawer/read?countedSen=0' manager -X POST --json "$scratch/read-manager"
jq '.expectedScope.outletId="foreign"' "$scratch/read-manager" >"$scratch/foreign"
read_manager 403 foreign
jq '.shiftId="unknown-shift"' "$scratch/read-manager" >"$scratch/wrong-shift"
read_manager 409 wrong-shift
jq '.+{countedSen:0}' "$scratch/read-manager" >"$scratch/malformed"
read_manager 400 malformed
snapshot all_denials
unchanged opened all_denials

# Profile/ACL/proconfig poisoning and restoration, no raw execution while
# old grant is deliberately poisoned by the trusted disposable owner.
sql -c 'GRANT EXECUTE ON FUNCTION public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb) TO taukei_app' >/dev/null
request 503 client pos.bakaris-synthetic.test /health/ready -
read_manager 503
sql -c 'REVOKE ALL ON FUNCTION public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb) FROM taukei_app' >/dev/null
request 200 client pos.bakaris-synthetic.test /health/ready -
sql -c 'GRANT USAGE ON SCHEMA strict_drawer_read TO taukei_app' >/dev/null
request 503 client pos.bakaris-synthetic.test /health/ready -
sql -c 'REVOKE ALL ON SCHEMA strict_drawer_read FROM taukei_app' >/dev/null
request 200 client pos.bakaris-synthetic.test /health/ready -
sql -c 'ALTER FUNCTION strict_drawer_read.basis(text,text,text,text) RESET TimeZone' >/dev/null
request 503 client pos.bakaris-synthetic.test /health/ready -
sql -c "ALTER FUNCTION strict_drawer_read.basis(text,text,text,text) RESET DateStyle; ALTER FUNCTION strict_drawer_read.basis(text,text,text,text) SET TimeZone TO 'UTC'; ALTER FUNCTION strict_drawer_read.basis(text,text,text,text) SET DateStyle TO 'ISO, YMD'" >/dev/null
request 200 client pos.bakaris-synthetic.test /health/ready -
if sql -c "UPDATE strict_drawer_read.marker SET stage='whole-shift-basis-read-c01-v1'" >"$scratch/immutable.out" 2>"$scratch/immutable.err"; then exit 1; fi
grep -q IMMUTABLE_STRICT_MAPPING "$scratch/immutable.err"
if sql -f tests/bakaris-strict-drawer-read-authority.sql >"$scratch/duplicate.out" 2>"$scratch/duplicate.err"; then exit 1; fi
grep -q 'Expected pristine stopped B2br disposable fixture for C01' "$scratch/duplicate.err"
snapshot unchanged_metadata
unchanged opened unchanged_metadata
stop_api
start_api old-profile.log -u TAUKEI_STRICT_CATALOG_DRAWER_READ TAUKEI_STRICT_CATALOG_POSTING=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
request 404 manager pos.bakaris-synthetic.test /catalog/strict/drawer/read manager -X POST --json "$scratch/read-manager"
stop_api

# Actual node-pg connection default is RR. The C-only guardedQuery explicitly
# begins READ COMMITTED before any readiness statement, or raw C RPC refuses.
rr_url="$DATABASE_URL&options=-c%20default_transaction_isolation%3Drepeatable%5C%20read"
DATABASE_URL="$rr_url" node --input-type=module <<'JS'
import assert from 'node:assert/strict';import {createRequire} from 'node:module';const require=createRequire(import.meta.url);
const {loadConfig}=require('./apps/api/dist/config.js');const {DatabaseService}=require('./apps/api/dist/database.service.js');
const db=new DatabaseService(loadConfig());
try {
 const [r]=await db.query("SELECT current_user AS role,current_setting('default_transaction_isolation') AS isolation");
 assert.deepEqual(r,{role:'taukei_app',isolation:'repeatable read'});
 console.log('Actual node-pg connection default',r,'guarded ready',await db.ready());
 assert.equal(await db.ready(),true);
} finally { await db.onModuleDestroy(); }
JS
start_api c01-rr-default.log DATABASE_URL="$rr_url"
request 200 client pos.bakaris-synthetic.test /health/ready -
# Direct raw C RPC under REPEATABLE READ must refuse with no state changes.
exp=$(manager_expiry)
if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v body="$(cat "$scratch/read-manager")" -v pin="$manager_pin" -v exp="$exp" <<'SQL' >"$scratch/rr-raw.out" 2>"$scratch/rr-raw.err"
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT current_user,current_setting('transaction_isolation');
SELECT public.strict_drawer_read_command('bakaris-synthetic','pos.bakaris-synthetic.test','manager-bakaris-synthetic',1,:'pin',:'exp'::bigint,'drawer-read',:'body'::jsonb);
COMMIT;
SQL
then exit 1; fi
grep -qx 'taukei_app|repeatable read' "$scratch/rr-raw.out"
grep -q STAFF_FORBIDDEN "$scratch/rr-raw.err"
snapshot rr_refusal
unchanged opened rr_refusal
read_manager 200
cp "$scratch/response" "$scratch/basis0"
basis_oracle basis0 0 0 false
read_owner 200
cmp "$scratch/basis0" "$scratch/response"
snapshot read0
unchanged opened read0
echo 'Raw unsupported RR denied, actual private default-RR API C01 guarded read works'

# Actual prepared sale, read while unresolved; independent first observation.
quote_json 23 rice quote1
jq '.items=[{productId:"rice",quantity:2,modifiers:["egg"]}]' "$scratch/quote1" >"$scratch/qbody1"
post 200 /catalog/strict/quote qbody1
cp "$scratch/response" "$scratch/q1"
prepare_json 32 q1 1500 prep1
post 200 /catalog/strict/prepare prep1
snapshot held1
read_manager 200
cp "$scratch/response" "$scratch/pending0"
basis_oracle pending0 0 0 true
[[ $(jq -r .basisFingerprint "$scratch/basis0") == "$(jq -r .basisFingerprint "$scratch/pending0")" ]]
snapshot held1_read
unchanged held1 held1_read

# Genuine settle-first ROLLBACK, read still sees unresolved old coherent
# ledger, only actual rolled-back helper sequence allocations retained.
start_runtime_holder settle prep1 ROLLBACK
snapshot settle_rollback_held
cmp "$scratch/held1.rows" "$scratch/settle_rollback_held.rows"
seq_one held1 settle_rollback_held
start_waiter /catalog/strict/drawer/read read-manager manager manager
wait_blocked 'actual manager read blocked behind settlement ROLLBACK'
release_waiter 200
cmp "$scratch/pending0" "$scratch/waiter-response"
snapshot rollback_read
unchanged settle_rollback_held rollback_read
basis_oracle waiter-response 0 0 true
oracle 0 0
# Opposite settlement COMMIT first: despite actual API connection default RR,
# the waiting basis must see the newly committed ledger, not pre-gate snapshot.
start_runtime_holder settle prep1 COMMIT
snapshot settle_commit_held
cmp "$scratch/rollback_read.rows" "$scratch/settle_commit_held.rows"
seq_one rollback_read settle_commit_held
start_waiter /catalog/strict/drawer/read read-manager manager manager
wait_blocked 'actual default-RR API manager read blocked behind settlement COMMIT'
release_waiter 200
cp "$scratch/waiter-response" "$scratch/basis1"
basis_oracle basis1 1 1300 false
oracle 1 1300
snapshot after_first
cmp "$scratch/settle_commit_held.seq" "$scratch/after_first.seq"
read_manager 200
cmp "$scratch/basis1" "$scratch/response"
snapshot replay1
unchanged after_first replay1
echo 'Real blocked-PID settle rollback/commit returns coherent old/new whole-shift basis with explicit RC'

# Distinct same-total cart and actual read-first lock before settlement.
quote_json 24 rival quote2
jq '.items=[{productId:"rival",quantity:2,modifiers:["egg"]}]' "$scratch/quote2" >"$scratch/qbody2"
post 200 /catalog/strict/quote qbody2
cp "$scratch/response" "$scratch/q2"
prepare_json 33 q2 1800 prep2
post 200 /catalog/strict/prepare prep2
snapshot held2
start_read_holder
basis_oracle held-basis 1 1300 true
snapshot read_holder
unchanged held2 read_holder
start_waiter /catalog/strict/settle prep2
wait_blocked 'actual settlement blocked behind authorized read-first transaction'
snapshot waiter_blocked
unchanged held2 waiter_blocked
release_waiter 200
jq -e '.decision=="COMMITTED" and .receipt.totalSen==1300' "$scratch/waiter-response" >/dev/null
snapshot posted2
seq_one held2 posted2
read_manager 200
cp "$scratch/response" "$scratch/basis2"
basis_oracle basis2 2 2600 false
oracle 2 2600
[[ $(jq -r .basisFingerprint "$scratch/basis1") != "$(jq -r .basisFingerprint "$scratch/basis2")" ]]
jq -e '.basis.ledger[0].total_sen == .basis.ledger[1].total_sen and .basis.ledger[0].request_id != .basis.ledger[1].request_id and .basis.ledger[0].quote_fingerprint != .basis.ledger[1].quote_fingerprint' "$scratch/basis2" >/dev/null
echo 'Equal-total distinct carts have distinct immutable ledger IDs/quote fingerprints and whole-shift revision'
# Discriminate a count/sum-only digest: use the actual equal-total two-entry
# basis and alter only identity in a non-persisted JSON copy, retaining all
# cash totals and revision cardinality. Canonical hash must differ.
sql -v body="$(cat "$scratch/basis2")" <<'SQL' >"$scratch/identity-digest.out"
WITH x AS (SELECT :'body'::jsonb j), b AS (SELECT j,j->'basis' original FROM x),
 v AS (SELECT j,original,jsonb_set(original,'{ledger,0,request_id}',original->'ledger'->1->'request_id') changed FROM b)
SELECT 'IDENTITY_DIGEST',(
 original->'cashSalesSen'=changed->'cashSalesSen' AND original->'expectedSen'=changed->'expectedSen'
 AND original->'observedRevision'=changed->'observedRevision'
 AND original<>changed AND j->>'basisFingerprint'<>encode(sha256(convert_to(jsonb_build_array('strict-drawer-basis-c01-v1',changed)::text,'UTF8')),'hex')
) FROM v;
SQL
grep -qx 'IDENTITY_DIGEST|t' "$scratch/identity-digest.out"
echo 'Equal amount/cardinality counterfactual identity-only basis copy changes digest; actual database unchanged'

snapshot read2
unchanged posted2 read2

quote_json 25 rice quote3
jq '.items=[{productId:"rice",quantity:1,modifiers:["egg"]},{productId:"rival",quantity:1,modifiers:[]}]' "$scratch/quote3" >"$scratch/qbody3"
post 200 /catalog/strict/quote qbody3
cp "$scratch/response" "$scratch/q3"
prepare_json 34 q3 1500 prep3
post 200 /catalog/strict/prepare prep3
post 200 /catalog/strict/settle prep3
snapshot day
read_manager 200
cp "$scratch/response" "$scratch/basis3"
basis_oracle basis3 3 3750 false
oracle 3 3750
read_owner 200
cmp "$scratch/basis3" "$scratch/response"
snapshot day_read
unchanged day day_read
echo 'Whole shift: RM200 opening + RM13/RM13/RM11.50 = expected RM237.50, basis complete and provisional, no count/witness/close authority'

# Current runtime alternate session canonicality (separate psql sessions).
exp=$(manager_expiry)
for name in utc kl; do
 if [[ $name == utc ]]; then zone=UTC; style='ISO, YMD'; else zone=Asia/Kuala_Lumpur; style='SQL, DMY'; fi
 psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v body="$(cat "$scratch/read-manager")" -v pin="$manager_pin" -v exp="$exp" -v zone="$zone" -v style="$style" <<'SQL' >"$scratch/$name-session.out"
SET TIME ZONE :'zone';
SET DateStyle TO :'style';
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT current_user,current_setting('TimeZone'),current_setting('DateStyle'),current_setting('transaction_isolation');
SELECT public.strict_drawer_read_command('bakaris-synthetic','pos.bakaris-synthetic.test','manager-bakaris-synthetic',1,:'pin',:'exp'::bigint,'drawer-read',:'body'::jsonb);
COMMIT;
SELECT current_user,current_setting('TimeZone'),current_setting('DateStyle');
SQL
 grep -Fx "taukei_app|$zone|$style|read committed" "$scratch/$name-session.out"
 grep -Fx "taukei_app|$zone|$style" "$scratch/$name-session.out"
 grep '^{' "$scratch/$name-session.out" >"$scratch/$name-basis"
done
cmp "$scratch/utc-basis" "$scratch/kl-basis"
jq -S . "$scratch/utc-basis" >"$scratch/utc-sorted"
jq -S . "$scratch/basis3" >"$scratch/http-sorted"
cmp "$scratch/utc-sorted" "$scratch/http-sorted"
snapshot canonical
unchanged day canonical

# Real expiry while waiting at the same shared gate; no read side effect.
start_gate_holder
mint_manager_short
exp=$(cat "$scratch/manager-short-exp")
start_waiter /catalog/strict/drawer/read read-manager manager-short manager
wait_blocked 'actual current manager read waits before real signed expiry'
[[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())<$exp") == t ]]
snapshot before_expiry
unchanged day before_expiry
wait_epoch "$exp"
release_waiter 401
jq -e '.code=="INVALID_SESSION"' "$scratch/waiter-response" >/dev/null
snapshot expired
unchanged day expired

# Revocation-first and operation-first with real current mapped manager.
start_gate_holder
start_waiter /catalog/strict/drawer/read read-manager manager manager
wait_blocked 'manager read revocation-first'
sql -c "UPDATE public.station_devices SET revoked=true WHERE fingerprint='$manager_pin'" >/dev/null
snapshot revoked
rows_only day revoked 'public.station_devices'
cmp "$scratch/day.seq" "$scratch/revoked.seq"
release_waiter 403
snapshot revoked_refused
unchanged revoked revoked_refused
read_owner 200
cmp "$scratch/basis3" "$scratch/response"
request 200 client pos.bakaris-synthetic.test /health/ready -
# Reverse only the disposable enrollment control for opposite ordering.
sql -c "UPDATE public.station_devices SET revoked=false WHERE fingerprint='$manager_pin'" >/dev/null
snapshot restored
unchanged day restored
start_read_holder
basis_oracle held-basis 3 3750 false
start_child listener env PGAPPNAME=c01-rotator psql -XAt -v ON_ERROR_STOP=1 -c "UPDATE public.staff SET session_version=session_version+1 WHERE id='manager-bakaris-synthetic'" >"$scratch/rotator.log"
blocked=0
for _ in {1..120}; do
 if [[ $(sql -c "SELECT count(*) FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='c01-rotator' AND b.application_name='c01-holder' AND w.wait_event_type='Lock'") == 1 ]]; then blocked=1; break; fi
 sleep .05
done
[[ $blocked == 1 ]]
sql -c "SELECT w.pid,w.wait_event,pg_blocking_pids(w.pid),b.pid FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='c01-rotator' AND b.application_name='c01-holder'"
touch "$scratch/release"
finish_child "$drill"; drill=
finish_child "$listener"; listener=
snapshot rotated
rows_only day rotated 'public.staff'
cmp "$scratch/day.seq" "$scratch/rotated.seq"
read_manager 401
snapshot rotate_refused
unchanged rotated rotate_refused
read_owner 200
cmp "$scratch/basis3" "$scratch/response"
request 200 client pos.bakaris-synthetic.test /health/ready -
# Reauthenticate current manager generation, old expected scope cannot rebind.
node --input-type=module >"$scratch/manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',2));
JS
read_manager 403
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
jq 'del(.schemaVersion,.role)' "$scratch/response" >"$scratch/new-manager-scope"
jq -n --slurpfile sc "$scratch/new-manager-scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/new-manager-read"
read_manager 200 new-manager-read
cmp "$scratch/basis3" "$scratch/response"
snapshot final
unchanged rotated final
# Actual generation-first waiter: fresh manager generation2 initially verified
# and blocked at the gate; generation3 wins before authorization rows lock.
start_gate_holder
start_waiter /catalog/strict/drawer/read new-manager-read manager manager
wait_blocked 'actual manager generation2 read blocked before rotation-first'
sql -c "UPDATE public.staff SET session_version=session_version+1 WHERE id='manager-bakaris-synthetic'" >/dev/null
snapshot gen3
rows_only rotated gen3 'public.staff'
cmp "$scratch/rotated.seq" "$scratch/gen3.seq"
release_waiter 401
snapshot gen3_refused
unchanged gen3 gen3_refused
read_owner 200
cmp "$scratch/basis3" "$scratch/response"
# Current generation3 auth restored only in own fixture, then read-first
# holds the actual mapped device row while a revocation waits for COMMIT.
node --input-type=module >"$scratch/manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',3));
JS
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
jq 'del(.schemaVersion,.role)' "$scratch/response" >"$scratch/manager-scope"
jq -n --slurpfile sc "$scratch/manager-scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/read-manager"
start_read_holder
basis_oracle held-basis 3 3750 false
start_child listener env PGAPPNAME=c01-revoker psql -XAt -v ON_ERROR_STOP=1 -c "UPDATE public.station_devices SET revoked=true WHERE fingerprint='$manager_pin'" >"$scratch/revoker.log"
blocked=0
for _ in {1..120}; do
 if [[ $(sql -c "SELECT count(*) FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='c01-revoker' AND b.application_name='c01-holder' AND w.wait_event_type='Lock'") == 1 ]]; then blocked=1; break; fi
 sleep .05
done
[[ $blocked == 1 ]]
sql -c "SELECT w.pid,w.wait_event,pg_blocking_pids(w.pid),b.pid FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='c01-revoker' AND b.application_name='c01-holder'"
touch "$scratch/release"
finish_child "$drill"; drill=
finish_child "$listener"; listener=
snapshot final_revoked
rows_only gen3 final_revoked 'public.station_devices'
cmp "$scratch/gen3.seq" "$scratch/final_revoked.seq"
read_manager 403
snapshot final_refused
unchanged final_revoked final_refused
read_owner 200
cmp "$scratch/basis3" "$scratch/response"
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot final_owner
unchanged final_revoked final_owner
echo 'Actual rotation-first/operation-first and revocation-first/operation-first reads retained exact history and current auth denial'
stop_api
echo 'C01 FULL PASS: fresh read-only whole-shift basis, RC races/current mapped auth/canonicality, no drawer mutation'
