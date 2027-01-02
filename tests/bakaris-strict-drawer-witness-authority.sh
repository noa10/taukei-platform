#!/usr/bin/env bash
set -Eeuo pipefail
# C03 witness-only preseeded scratch fixture: prior C02 actual API, then stop/seal.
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
case "$mode" in full|smoke|shortage|overage|same-race|rollback-race|competing|old-expired|manager-rotate-first|manager-revoke-first|manager-operation-first|manager-revoke-after|owner-operation-first|no-count) ;; *) exit 2 ;; esac
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
[[ -f apps/api/dist/main.js ]]
scratch=$(mktemp -d /tmp/bakaris-strict-c03.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'if [[ $- == *e* ]]; then failed_stop=1; printf "Strict C03 fixture failed at line %s\n" "$LINENO" >&2; fi' ERR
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
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle','strict_post','strict_drawer_read','strict_drawer_count','strict_drawer_witness') AND c.relkind='r' ORDER BY n.nspname,c.relname
\gexec
SQL
  sql <<'SQL' >"$scratch/$1.seq"
SELECT format('SELECT %L,%s,last_value,is_called FROM %I.%I',n.nspname||'.'||c.relname,s.seqcache,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_sequence s ON s.seqrelid=c.oid
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle','strict_post','strict_drawer_read','strict_drawer_count','strict_drawer_witness') ORDER BY n.nspname,c.relname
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
    n=$(sql -c "SELECT count(*) FROM pg_stat_activity w WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_drawer_witness_command%' AND w.wait_event_type='Lock' AND EXISTS (SELECT FROM pg_stat_activity b WHERE b.application_name='c03-holder' AND b.pid=ANY(pg_blocking_pids(w.pid)))")
    if [[ $n == 1 ]]; then blocked=1; break; fi
    sleep .05
  done
  [[ $blocked == 1 ]] || { echo "Missing actual API blocker: $label" >&2; exit 1; }
  sql -c "SELECT w.pid,w.wait_event_type,w.wait_event,pg_blocking_pids(w.pid),b.pid,b.application_name FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_drawer_witness_command%' AND b.application_name='c03-holder'"
  echo "Actual pg_blocking_pids RPC waiter: $label"
}
start_runtime_holder(){
  local op=$1 body=$2 end=$3 expiry
  rm -f "$scratch/held" "$scratch/release"
  expiry=$(verified_expiry cashier)
  cat >"$scratch/holder.sql" <<SQL
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT current_user,current_setting('synchronous_commit'),current_setting('fsync'),current_setting('full_page_writes');
SELECT public.strict_drawer_count_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$expiry,:'op',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
$end;
SQL
  start_child drill env PGAPPNAME=c03-holder psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v op="$op" -v body="$(cat "$scratch/$body")" -f "$scratch/holder.sql" >"$scratch/holder.log" 2>&1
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
  start_child drill env PGAPPNAME=c03-holder psql -XAt -v ON_ERROR_STOP=1 -f "$scratch/gate.sql" >"$scratch/holder.log" 2>&1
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
  node --input-type=module - "$scratch" "${1:-manager}" <<'JS'
import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';const require=createRequire(import.meta.url);
const {loadConfig}=require('./apps/api/dist/config.js');
const {DatabaseService}=require('./apps/api/dist/database.service.js');
const {AuthService,verifiedBearerExpiry}=require('./apps/api/dist/auth.service.js');
const dir=process.argv[2],auth=readFileSync(dir+'/'+process.argv[3],'utf8').trim().slice('Authorization: '.length);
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
mint_manager_short(){
 node --input-type=module - "$scratch" <<'JS'
import {createHmac} from 'node:crypto';import {writeFileSync,readFileSync} from 'node:fs';
const dir=process.argv[2],now=Math.floor(Date.now()/1000),exp=now+16,scope=JSON.parse(readFileSync(dir+'/manager-scope','utf8'));
const b=v=>Buffer.from(JSON.stringify(v)).toString('base64url');
const data=b({alg:'HS256',typ:'JWT'})+'.'+b({sub:scope.staffId,iss:'taukei-local-auth',aud:'taukei-api',sv:scope.sessionVersion,iat:now,exp,inst:'bakaris-synthetic'});
writeFileSync(dir+'/manager-short','Authorization: Bearer '+data+'.'+createHmac('sha256',process.env.AUTH_JWT_SECRET).update(data).digest('base64url'));
writeFileSync(dir+'/manager-short-exp',String(exp));
JS
}

stop_api
unset TAUKEI_STRICT_CATALOG_POSTING
export TAUKEI_STRICT_CATALOG_DRAWER_READ=enabled
sql -f tests/bakaris-strict-drawer-read-authority.sql >/dev/null
start_api pristine-c01.log
request 200 client pos.bakaris-synthetic.test /health/ready -
stop_api
unset TAUKEI_STRICT_CATALOG_DRAWER_READ
export TAUKEI_STRICT_CATALOG_DRAWER_COUNT=enabled
sql -f tests/bakaris-strict-drawer-count-authority.sql >/dev/null
start_api c02-seed.log
request 200 client pos.bakaris-synthetic.test /health/ready -
request 404 witness pos.bakaris-synthetic.test /catalog/strict/drawer/witness auth -X POST --json "$scratch/noop"
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
jq 'del(.schemaVersion,.role)' "$scratch/response" >"$scratch/manager-scope"
request 200 witness pos.bakaris-synthetic.test /catalog/strict/scope auth
jq 'del(.schemaVersion,.role)' "$scratch/response" >"$scratch/owner-scope"
jq -n --slurpfile sc "$scratch/manager-scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/read-manager"
jq -n --slurpfile sc "$scratch/owner-scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/read-owner"
read_manager(){ request "$1" manager pos.bakaris-synthetic.test /catalog/strict/drawer/read "${2:-manager}" -X POST --json "$scratch/read-manager"; }
read_owner(){ request "$1" witness pos.bakaris-synthetic.test /catalog/strict/drawer/read "${2:-auth}" -X POST --json "$scratch/read-owner"; }
witness_api(){ request "$1" witness pos.bakaris-synthetic.test "/catalog/strict/drawer/$2" "${4:-auth}" -X POST --json "$scratch/$3"; }
count_json(){ jq -n --arg id "$(uuid "$1")" --argjson sen "$2" --slurpfile b "$scratch/$3" --slurpfile sc "$scratch/manager-scope" '{countId:$id,shiftId:"strict-open",countedSen:$sen,observedRevision:$b[0].observedRevision,expectedScope:$sc[0]}' >"$scratch/$4"; }
sale_prepare(){
 quote_json "$1" rice quote
 jq --argjson items "$3" '.items=$items' "$scratch/quote" >"$scratch/qbody$1"
 post 200 /catalog/strict/quote "qbody$1"
 cp "$scratch/response" "$scratch/q$1"
 prepare_json "$2" "q$1" 2000 "prep$2"
 post 200 /catalog/strict/prepare "prep$2"
}
opening_json 12 strict-open open
post 200 /catalog/opening open
sale_prepare 23 32 '[{"productId":"rice","quantity":2,"modifiers":["egg"]}]'
if [[ $mode == no-count ]]; then
 snapshot pending
 stop_api
 if sql -f tests/bakaris-strict-drawer-witness-authority.sql >"$scratch/nocount.out" 2>"$scratch/nocount.err"; then exit 1; fi
 grep -q 'Expected one frozen count' "$scratch/nocount.err"
 [[ $(sql -c "SELECT to_regnamespace('strict_drawer_witness') IS NULL AND has_function_privilege('taukei_app','public.strict_drawer_count_ready()','EXECUTE')") == t ]]
 snapshot refused
 unchanged pending refused
 start_api preserved.log
 request 200 client pos.bakaris-synthetic.test /health/ready -
 post 200 /catalog/strict/lookup prep32
 jq -e '.decision=="PREPARED"' "$scratch/response" >/dev/null
 stop_api
 echo 'C03 no-count/pending seed refused; prior C02 intact'
 exit 0
fi
post 200 /catalog/strict/settle prep32
cp "$scratch/response" "$scratch/history32"
sale_prepare 24 33 '[{"productId":"rival","quantity":2,"modifiers":["egg"]}]'
post 200 /catalog/strict/settle prep33
sale_prepare 25 34 '[{"productId":"rice","quantity":1,"modifiers":["egg"]},{"productId":"rival","quantity":1,"modifiers":[]}]'
post 200 /catalog/strict/settle prep34
oracle 3 3750
read_manager 200
cp "$scratch/response" "$scratch/day"
basis_oracle day 3 3750 false
sen=23750
case "$mode" in shortage) sen=23749;; overage) sen=23751;; esac
count_json 101 "$sen" day count
snapshot day
if [[ $mode == old-expired ]]; then
 mint_manager_short
 request 200 manager pos.bakaris-synthetic.test /catalog/strict/drawer/count manager-short -X POST --json "$scratch/count"
else
 request 200 manager pos.bakaris-synthetic.test /catalog/strict/drawer/count manager -X POST --json "$scratch/count"
fi
cp "$scratch/response" "$scratch/count-receipt"
snapshot counted
changed_only day counted strict_drawer_count.counts,strict_drawer_count.permits
[[ $(sql -c "SELECT count(*)=1 FROM strict_drawer_count.counts") == t ]]
# API is stopped, then exactly this freshly constructed scratch count becomes
# the immutable proposal. No generic existing database migration is supported.
stop_api
[[ -z $api && $(sql -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='taukei-api-bakaris-synthetic'") == 0 ]]
[[ $(sql -c 'SHOW data_directory') -ef "$scratch/db" ]]
echo 'Fresh scratch seed: verified private data directory, actual C02 count, prior API stopped'
unset TAUKEI_STRICT_CATALOG_DRAWER_COUNT
export TAUKEI_STRICT_CATALOG_DRAWER_WITNESS=enabled
start_api missing-c03.log
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
sql -f tests/bakaris-strict-drawer-witness-authority.sql >/dev/null
printf 'Observed C03 fixture SHA256: %s\n' "$(sql -c 'SELECT strict_drawer_witness.contract_digest()')"
sql -c "SELECT n.nspname||'.'||p.proname,encode(sha256(convert_to(p.prosrc,'UTF8')),'hex'),p.proconfig FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE (n.nspname='public' AND p.proname IN ('strict_drawer_witness_ready','strict_drawer_witness_command')) OR (n.nspname='strict_drawer_witness' AND p.proname='contract_digest') ORDER BY 1"
snapshot fresh
if [[ $mode == full ]]; then
 if sql -f tests/bakaris-strict-drawer-witness-authority.sql >"$scratch/duplicate.out" 2>"$scratch/duplicate.err"; then exit 1; fi
 grep -q 'Expected newly seeded stopped C02' "$scratch/duplicate.err"
 snapshot duplicate_refused
 unchanged fresh duplicate_refused
fi
if [[ $mode == old-expired ]]; then
 wait_epoch "$(cat "$scratch/manager-short-exp")"
 [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())>=bearer_exp FROM strict_drawer_count.permits") == t ]]
 echo 'Original real manager bearer expired naturally after committed count; generation/device unchanged'
fi
if [[ $mode == full || $mode == manager-rotate-first ]]; then
 rr_url="$DATABASE_URL&options=-c%20default_transaction_isolation%3Drepeatable%5C%20read"
 psql "$rr_url" -XAt -v ON_ERROR_STOP=1 -c "SELECT current_setting('default_transaction_isolation')" | grep -qx 'repeatable read'
 start_api c03.log DATABASE_URL="$rr_url"
 echo 'C03 actual API alternate default REPEATABLE READ, guarded requests explicitly RC'
else
 start_api c03.log
fi
request 200 client pos.bakaris-synthetic.test /health/ready -
read_owner 200
cp "$scratch/response" "$scratch/proposal"
jq -e --argjson n "$sen" '.drawerHold and (.countAttemptEligible|not) and .expectedSen==23750 and .countedSen==$n and .varianceSen==($n-23750) and .witnessAttemptEligible==($n==23750) and (.closeAvailable|not) and (.witnessAvailable|not)' "$scratch/proposal" >/dev/null
jq -S .countEvidence "$scratch/proposal" >"$scratch/owner-count-evidence"
jq -S . "$scratch/count-receipt" >"$scratch/seed-count-evidence"
cmp "$scratch/owner-count-evidence" "$scratch/seed-count-evidence"
witness_json(){
 jq -n --arg id "$(uuid "$1")" --slurpfile proposal "$scratch/proposal" --slurpfile sc "$scratch/owner-scope"  '{witnessId:$id,countId:$proposal[0].countId,shiftId:$proposal[0].shiftId,observedRevision:$proposal[0].observedRevision,countProposalFingerprint:$proposal[0].countProposalFingerprint,priorPermitSetDigest:$proposal[0].priorPermitSetDigest,expectedScope:$sc[0]}' >"$scratch/$2"
}
witness_json 201 witness
snapshot before
[[ $(sql -c "SELECT public.strict_drawer_witness_ready() IS NOT NULL") == t ]]
runtime_functions=$(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT n.nspname||'.'||p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND p.prosecdef AND has_function_privilege(p.oid,'EXECUTE') ORDER BY 1")
[[ $runtime_functions == $'public.api_authorize_bearer\npublic.api_installation_ready\npublic.strict_drawer_witness_command\npublic.strict_drawer_witness_ready\npublic.synthetic_site_ready' ]]
sql_must_deny 'SELECT public.strict_drawer_count_ready()' 'permission denied'
sql_must_deny 'SELECT public.strict_drawer_read_ready()' 'permission denied'
sql_must_deny 'SELECT public.strict_post_ready()' 'permission denied'
sql_must_deny 'SELECT * FROM strict_drawer_witness.attestations' 'permission denied'
if [[ $mode != old-expired ]]; then
 request 200 manager pos.bakaris-synthetic.test /catalog/strict/drawer/count/lookup manager -X POST --json "$scratch/count"
 cmp "$scratch/count-receipt" "$scratch/response"
fi
post 200 /catalog/strict/lookup prep32
cmp "$scratch/history32" "$scratch/response"
post 200 /catalog/opening/lookup open
for route in /catalog/opening /catalog/opening/reconcile /catalog/strict/prepare /catalog/strict/quote /catalog/strict/settle /catalog/strict/drawer/count /catalog/strict/drawer/close /catalog/strict/drawer/release /catalog/strict/drawer/movement /catalog/strict/drawer/recount /reports/sales; do
 request 404 witness pos.bakaris-synthetic.test "$route" auth -X POST --json "$scratch/witness"
done
witness_api 409 witness/lookup witness
jq '.countProposalFingerprint="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$scratch/witness" >"$scratch/bad-proposal"
witness_api 409 witness bad-proposal
jq '.priorPermitSetDigest="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$scratch/witness" >"$scratch/bad-sets"
witness_api 409 witness bad-sets
jq '.observedRevision.ledgerCount+=1' "$scratch/witness" >"$scratch/bad-rev"
witness_api 409 witness bad-rev
jq --arg id "$(uuid 23)" '.witnessId=$id' "$scratch/witness" >"$scratch/old-id"
witness_api 409 witness old-id
jq '.witnessId=.countId' "$scratch/witness" >"$scratch/count-id-alias"
witness_api 400 witness count-id-alias
jq '.expectedScope.outletId="other"' "$scratch/witness" >"$scratch/bad-outlet"
witness_api 403 witness bad-outlet
jq '.expectedScope.installationId="other"' "$scratch/witness" >"$scratch/bad-site"
witness_api 403 witness bad-site
jq '.expectedSen=23750' "$scratch/witness" >"$scratch/injected"
witness_api 400 witness injected
jq --slurpfile sc "$scratch/manager-scope" '.expectedScope=$sc[0]' "$scratch/witness" >"$scratch/manager-witness"
if [[ $mode != old-expired ]]; then
 request 403 manager pos.bakaris-synthetic.test /catalog/strict/drawer/witness manager -X POST --json "$scratch/manager-witness"
fi
jq --slurpfile sc "$scratch/scope" '.expectedScope=$sc[0]' "$scratch/witness" >"$scratch/cashier-witness"
post 403 /catalog/strict/drawer/witness cashier-witness
request 403 manager pos.bakaris-synthetic.test /catalog/strict/drawer/witness auth -X POST --json "$scratch/witness"
snapshot bad
unchanged before bad

owner_expiry(){
 node --input-type=module - "$scratch" "${1:-auth}" <<'JS'
import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';const require=createRequire(import.meta.url);
const {loadConfig}=require('./apps/api/dist/config.js');const {DatabaseService}=require('./apps/api/dist/database.service.js');
const {AuthService,verifiedBearerExpiry}=require('./apps/api/dist/auth.service.js');
const [dir,name]=process.argv.slice(2),a=readFileSync(dir+'/'+name,'utf8').trim().slice('Authorization: '.length);
const scope=JSON.parse(readFileSync(dir+'/owner-scope','utf8')),cfg=loadConfig(),db=new DatabaseService(cfg);
try{const p=await new AuthService(cfg,db).authenticate({authorization:a,host:'pos.bakaris-synthetic.test',method:'POST'},'bearer');
 assert.equal(p.staffId,scope.staffId);assert.equal(p.sessionVersion,scope.sessionVersion);const e=verifiedBearerExpiry(p);assert.ok(Number.isSafeInteger(e)&&Date.now()/1000<e);process.stdout.write(String(e));
}finally{await db.onModuleDestroy();}
JS
}
mint_owner_short(){
 node --input-type=module - "$scratch" <<'JS'
import {createHmac} from 'node:crypto';import {writeFileSync,readFileSync} from 'node:fs';
const dir=process.argv[2],now=Math.floor(Date.now()/1000),exp=now+12,scope=JSON.parse(readFileSync(dir+'/owner-scope','utf8'));
const b=v=>Buffer.from(JSON.stringify(v)).toString('base64url');const data=b({alg:'HS256',typ:'JWT'})+'.'+b({sub:scope.staffId,iss:'taukei-local-auth',aud:'taukei-api',sv:scope.sessionVersion,iat:now,exp,inst:'bakaris-synthetic'});
writeFileSync(dir+'/owner-short','Authorization: Bearer '+data+'.'+createHmac('sha256',process.env.AUTH_JWT_SECRET).update(data).digest('base64url'));writeFileSync(dir+'/owner-short-exp',String(exp));
JS
}
start_witness_holder(){
 local end=$1 input=$2 exp=$3 expected_rc=${4:-0} ver
 ver=$(jq -r .sessionVersion "$scratch/owner-scope"); rm -f "$scratch/held" "$scratch/release"
 cat >"$scratch/witness-holder.sql" <<SQL
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT current_user,current_setting('synchronous_commit'),current_setting('fsync'),current_setting('full_page_writes');
SELECT public.strict_drawer_witness_command('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',$ver,'$witness_pin',$exp,'drawer-witness',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
$end;
SQL
 start_child drill env PGAPPNAME=c03-holder bash -c 'set +e; psql "$1" -XAt -v ON_ERROR_STOP=1 -v body="$2" -f "$3"; rc=$?; printf "Witness holder rc=%s expected=%s\n" "$rc" "$4"; [[ $rc == "$4" ]]' bash "$DATABASE_URL" "$(cat "$scratch/$input")" "$scratch/witness-holder.sql" "$expected_rc" >"$scratch/holder.log" 2>&1
 for _ in {1..120}; do [[ -f $scratch/held ]] && break; sleep .05; done
 [[ -f $scratch/held ]] || { cat "$scratch/holder.log" >&2; exit 1; }
}
new_owner(){
 node --input-type=module - "$1" >"$scratch/auth" <<'JS'
import {token} from './scripts/token.mjs'; console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','owner-bakaris-synthetic',Number(process.argv[2])));
JS
 request 200 witness pos.bakaris-synthetic.test /catalog/strict/scope auth
 jq 'del(.schemaVersion,.role)' "$scratch/response" >"$scratch/owner-scope"
 jq -n --slurpfile sc "$scratch/owner-scope" '{shiftId:"strict-open",expectedScope:$sc[0]}' >"$scratch/read-owner"
}
if [[ $mode == shortage || $mode == overage ]]; then
 witness_api 409 witness witness
 jq -e '.code=="DRAWER_HOLD"' "$scratch/response" >/dev/null
 snapshot variance_refused
 unchanged before variance_refused
 read_owner 200
 jq -e '.drawerHold and (.witnessAttemptEligible|not) and .countDecision=="VARIANCE_HOLD" and .witnessDecision==null' "$scratch/response" >/dev/null
 stop_api
 echo "C03 $mode PASS: variance untouched, no witness"
 exit 0
fi
exp=$(owner_expiry); ver=$(jq -r .sessionVersion "$scratch/owner-scope")
for op in drawer-count opening quote prepare settle close release movement report; do
 sql_must_deny "SELECT public.strict_drawer_witness_command('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',$ver,'$witness_pin',$exp,'$op','$(cat "$scratch/witness")'::jsonb)" 'STAFF_FORBIDDEN'
done
sql_must_deny "BEGIN ISOLATION LEVEL REPEATABLE READ; SELECT public.strict_drawer_witness_command('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',$ver,'$witness_pin',$exp,'drawer-witness','$(cat "$scratch/witness")'::jsonb); COMMIT" 'STAFF_FORBIDDEN'
if [[ $mode == manager-rotate-first || $mode == manager-revoke-first ]]; then
 start_gate_holder
 start_waiter /catalog/strict/drawer/witness witness auth witness
 wait_blocked 'first owner witness blocked before manager authorization change'
 if [[ $mode == manager-rotate-first ]]; then
  sql -c "UPDATE staff SET session_version=session_version+1 WHERE id='manager-bakaris-synthetic'" >/dev/null
  expected=401; table=public.staff
 else
  sql -c "UPDATE station_devices SET revoked=true WHERE fingerprint='$manager_pin'" >/dev/null
  expected=403; table=public.station_devices
 fi
 snapshot manager_changed
 rows_only before manager_changed "$table"
 cmp "$scratch/before.seq" "$scratch/manager_changed.seq"
 release_waiter "$expected"
 snapshot manager_refused
 unchanged manager_changed manager_refused
 read_owner 200
 jq -e '.drawerHold and (.witnessAttemptEligible|not) and .witnessDecision==null and .countEvidence.decision=="BALANCED_PENDING_WITNESS"' "$scratch/response" >/dev/null
 request 200 client pos.bakaris-synthetic.test /health/ready -
 snapshot manager_seen
 unchanged manager_refused manager_seen
 stop_api
 echo "C03 $mode PASS: current manager change denies first witness, held evidence visible"
 exit 0
fi
expected_witness_delta=strict_drawer_witness.attestations,strict_drawer_witness.permits
if [[ $mode == full ]]; then
 # Actual signed owner expiry waiting at the shared gate and at deferred COMMIT.
 mint_owner_short
 start_gate_holder
 start_waiter /catalog/strict/drawer/witness witness owner-short witness
 wait_blocked 'owner witness before actual signed expiry'
 wait_epoch "$(cat "$scratch/owner-short-exp")"
 release_waiter 401
 snapshot expired
 unchanged before expired
 mint_owner_short
 ex=$(owner_expiry owner-short)
 start_witness_holder COMMIT witness "$ex" 3
 wait_epoch "$ex"
 touch "$scratch/release"; finish_child "$drill"; drill=
 grep -q 'INVALID_SESSION' "$scratch/holder.log"
 snapshot commit_expired
 unchanged before commit_expired
 # Owner rotation-first actual blocked HTTP, current generation cannot rebind old scope.
 start_gate_holder
 start_waiter /catalog/strict/drawer/witness witness auth witness
 wait_blocked 'owner rotation-first'
 sql -c "UPDATE staff SET session_version=session_version+1 WHERE id='owner-bakaris-synthetic'" >/dev/null
 snapshot owner_rotated
 rows_only before owner_rotated public.staff
 cmp "$scratch/before.seq" "$scratch/owner_rotated.seq"
 release_waiter 401
 snapshot owner_refused
 unchanged owner_rotated owner_refused
 new_owner "$((ver+1))"
 witness_api 403 witness witness
 witness_json 201 witness
 snapshot before
 # Owner revocation-first with new valid generation; restore only disposable control.
 start_gate_holder
 start_waiter /catalog/strict/drawer/witness witness auth witness
 wait_blocked 'owner revocation-first'
 sql -c "UPDATE station_devices SET revoked=true WHERE fingerprint='$witness_pin'" >/dev/null
 snapshot owner_revoked
 rows_only before owner_revoked public.station_devices
 release_waiter 403
 snapshot owner_revoke_refused
 unchanged owner_revoked owner_revoke_refused
 sql -c "UPDATE station_devices SET revoked=false WHERE fingerprint='$witness_pin'" >/dev/null
 snapshot owner_restored
 unchanged before owner_restored
 # Valid actual permit missing terminal, then body-only and receipt-only invalid terminal.
 for fault in missing body receipt; do
  if sql -v b="$(cat "$scratch/witness")" -v expiry="$(owner_expiry)" -v fault="$fault" <<'SQL' >"$scratch/invalid-$fault.out" 2>"$scratch/invalid-$fault.err"
BEGIN ISOLATION LEVEL READ COMMITTED;
INSERT INTO strict_drawer_witness.permits VALUES(pg_current_xact_id(),'bakaris-synthetic','merchant-bakaris-synthetic','outlet-bakaris-synthetic',(:'b'::jsonb->>'countId')::uuid,:'b'::jsonb->'expectedScope',:'b'::jsonb,:'b'::jsonb->>'countProposalFingerprint',:'expiry'::bigint,clock_timestamp());
SELECT :'fault'='missing' AS missing \gset
\if :missing
\else
WITH base AS (
 SELECT p.*,c.shift_id,c.scope manager_scope,strict_drawer_witness.cashier_scope(c) cashier_scope,c.revision,c.permit_set_digest
 FROM strict_drawer_witness.permits p JOIN strict_drawer_count.counts c USING(site_id,count_id) WHERE p.tx=pg_current_xact_id()
), candidate AS (
 SELECT ROW(tx,site_id,merchant_id,outlet_id,(body->>'witnessId')::uuid,count_id,shift_id,scope,manager_scope,cashier_scope,body,proposal_fingerprint,revision,permit_set_digest,'BALANCED_WITNESSED',clock_timestamp(),NULL::jsonb)::strict_drawer_witness.attestations a FROM base
)
INSERT INTO strict_drawer_witness.attestations SELECT (a).tx,(a).site_id,(a).merchant_id,(a).outlet_id,(a).witness_id,(a).count_id,(a).shift_id,
 (a).scope,(a).manager_scope,(a).cashier_scope,CASE WHEN :'fault'='body' THEN jsonb_set((a).body,'{countId}',to_jsonb('00000000-0000-0000-0000-000000000404'::text)) ELSE (a).body END,
 (a).proposal_fingerprint,(a).revision,(a).prior_permit_set_digest,(a).outcome,(a).decided_at,
 CASE WHEN :'fault'='receipt' THEN strict_drawer_witness.receipt(a)||'{"injected":true}'::jsonb ELSE strict_drawer_witness.receipt(a) END FROM candidate;
\endif
COMMIT;
SQL
  then echo "Unexpected witness terminal $fault commit" >&2; exit 1; fi
  grep -qx 'INSERT 0 1' "$scratch/invalid-$fault.out"
  grep -q 'ERROR:  STRICT_DRAWER_WITNESS_INTEGRITY' "$scratch/invalid-$fault.err"
  snapshot "invalid_$fault"
  unchanged before "invalid_$fault"
  printf 'Valid permit accepted, %s witness terminal integrity rejected\n' "$fault"
 done
 # Deliberately discard response body only after logical commit; recovery is exact.
 [[ $(node "$scratch/waiter.mjs" "$scratch" "$port" /catalog/strict/drawer/witness witness auth drop witness) == dropped ]]
elif [[ $mode == same-race || $mode == competing || $mode == rollback-race ]]; then
 witness_json 202 other-witness
 case "$mode" in same-race) end=COMMIT; first=witness; expected=200;; competing) end=COMMIT; first=other-witness; expected=409;; rollback-race) end=ROLLBACK; first=other-witness; expected=200;; esac
 start_witness_holder "$end" "$first" "$(owner_expiry)"
 start_waiter /catalog/strict/drawer/witness witness auth witness
 wait_blocked "actual witness contention $mode"
 release_waiter "$expected"
 if [[ $mode == competing ]]; then
  jq -e '.code=="IDEMPOTENCY_CONFLICT"' "$scratch/waiter-response" >/dev/null
  cp "$scratch/other-witness" "$scratch/witness"
 else
  cp "$scratch/waiter-response" "$scratch/race-receipt"
 fi
elif [[ $mode == manager-operation-first || $mode == manager-revoke-after || $mode == owner-operation-first ]]; then
 start_witness_holder COMMIT witness "$(owner_expiry)"
 if [[ $mode == manager-operation-first ]]; then
  stmt="UPDATE staff SET session_version=session_version+1 WHERE id='manager-bakaris-synthetic'"
  table=public.staff
 elif [[ $mode == manager-revoke-after ]]; then
  stmt="UPDATE station_devices SET revoked=true WHERE fingerprint='$manager_pin'"
  table=public.station_devices
 else
  stmt="UPDATE station_devices SET revoked=true WHERE fingerprint='$witness_pin'"
  table=public.station_devices
 fi
 start_child listener env PGAPPNAME=c03-admin psql -XAt -v ON_ERROR_STOP=1 -c "$stmt" >"$scratch/admin.log"
 blocked=0
 for _ in {1..120}; do
  if [[ $(sql -c "SELECT count(*) FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='c03-admin' AND b.application_name='c03-holder' AND w.wait_event_type='Lock'") == 1 ]]; then blocked=1; break; fi
  sleep .05
 done
 [[ $blocked == 1 ]]
 sql -c "SELECT w.pid,w.wait_event,pg_blocking_pids(w.pid),b.pid FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='c03-admin' AND b.application_name='c03-holder'"
 touch "$scratch/release"; finish_child "$drill"; drill=; finish_child "$listener"; listener=
 snapshot changed_auth
 rows_only before changed_auth "$table,strict_drawer_witness.attestations,strict_drawer_witness.permits"
 cmp "$scratch/before.seq" "$scratch/changed_auth.seq"
 grep '^{' "$scratch/holder.log" | jq -S . >"$scratch/holder-receipt"
 if [[ $mode == owner-operation-first ]]; then
  witness_api 403 witness/lookup witness
  read_manager 200
  jq -e '.drawerHold and .witnessDecision=="BALANCED_WITNESSED"' "$scratch/response" >/dev/null
  snapshot rejected_replay
  unchanged changed_auth rejected_replay
  sql -c "UPDATE station_devices SET revoked=false WHERE fingerprint='$witness_pin'" >/dev/null
 else
  witness_api 200 witness/lookup witness
  jq -S . "$scratch/response" >"$scratch/current-receipt"
  cmp "$scratch/holder-receipt" "$scratch/current-receipt"
  snapshot manager_historical_replay
  unchanged changed_auth manager_historical_replay
  echo 'Accepted historical witness exact after later manager authorization change'
  expected_witness_delta="$table,strict_drawer_witness.attestations,strict_drawer_witness.permits"
 fi
else
 [[ $(node "$scratch/waiter.mjs" "$scratch" "$port" /catalog/strict/drawer/witness witness auth drop witness) == dropped ]]
fi
witness_api 200 witness/lookup witness
cp "$scratch/response" "$scratch/witness-receipt"
if [[ -f $scratch/race-receipt ]]; then cmp "$scratch/race-receipt" "$scratch/witness-receipt"; fi
jq -e '.decision=="BALANCED_WITNESSED" and .drawerHold and (.closeAvailable|not) and (.releaseAvailable|not) and (.cashAcceptanceAvailable|not) and (.settlementAvailable|not) and .scope.staffId!=.managerScope.staffId and .scope.staffId!=.cashierScope.staffId and .scope.deviceFingerprint!=.managerScope.deviceFingerprint and .scope.deviceFingerprint!=.cashierScope.deviceFingerprint' "$scratch/witness-receipt" >/dev/null
jq -S .countEvidence "$scratch/witness-receipt" >"$scratch/attested-count"
cmp "$scratch/attested-count" "$scratch/seed-count-evidence"
snapshot witnessed
changed_only before witnessed "$expected_witness_delta"
sql -v r="$(cat "$scratch/witness-receipt")" <<'SQL' >"$scratch/witness-oracle.out"
SET TimeZone='UTC';SET DateStyle='ISO, YMD';
SELECT 'Witness oracle',a.receipt=:'r'::jsonb AND a.manager_scope=c.scope
 AND a.count_id=c.count_id AND a.revision=c.revision AND a.prior_permit_set_digest=c.permit_set_digest
 AND a.proposal_fingerprint=encode(sha256(convert_to(jsonb_build_array('strict-drawer-witness-c03-v1',to_jsonb(c),to_jsonb(cp))::text,'UTF8')),'hex')
 AND c.variance_sen=0 AND c.outcome='BALANCED_PENDING_WITNESS' AND a.outcome='BALANCED_WITNESSED' AND s.closed_at IS NULL
 AND p.scope=a.scope AND p.body=a.body AND p.tx=a.tx AND a.decided_at>=p.authorized_at AND extract(epoch FROM a.decided_at)<p.bearer_exp
 AND (SELECT count(DISTINCT v->>'staffId')=3 AND count(DISTINCT v->>'deviceFingerprint')=3 FROM jsonb_array_elements(jsonb_build_array(a.scope,a.manager_scope,a.cashier_scope)) v)
 FROM strict_drawer_witness.attestations a JOIN strict_drawer_witness.permits p USING(tx)
 JOIN strict_drawer_count.counts c ON (c.site_id,c.count_id)=(a.site_id,a.count_id)
 JOIN strict_drawer_count.permits cp ON cp.tx=c.tx JOIN shifts s ON s.id=c.shift_id;
SQL
grep -qx 'Witness oracle|t' "$scratch/witness-oracle.out"; cat "$scratch/witness-oracle.out"
stop_api; start_api recovered.log
witness_api 200 witness witness
cmp "$scratch/witness-receipt" "$scratch/response"
witness_api 200 witness/lookup witness
cmp "$scratch/witness-receipt" "$scratch/response"
witness_json 203 conflicting
witness_api 409 witness conflicting
read_owner 200
jq -e '.drawerHold and .witnessDecision=="BALANCED_WITNESSED" and (.witnessAttemptEligible|not)' "$scratch/response" >/dev/null
snapshot replayed
unchanged witnessed replayed
# Canonical non-UTC SQL replay and current original scope.
exp=$(owner_expiry); ver=$(jq -r .sessionVersion "$scratch/owner-scope")
psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v b="$(cat "$scratch/witness")" <<SQL >"$scratch/canonical"
SET TimeZone='Asia/Kuala_Lumpur';SET DateStyle='SQL, DMY';
SELECT public.strict_drawer_witness_command('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',$ver,'$witness_pin',$exp,'drawer-witness-lookup',:'b'::jsonb);
SQL
grep '^{' "$scratch/canonical" | jq -S . >"$scratch/canonical-sorted"
jq -S . "$scratch/witness-receipt" >"$scratch/http-sorted"
cmp "$scratch/canonical-sorted" "$scratch/http-sorted"
snapshot canonical
unchanged witnessed canonical
# Accepted witness historical evidence remains ready after owner rotation;
# new generation can observe hold but cannot rebind accepted original scope.
sql -c "UPDATE staff SET session_version=session_version+1 WHERE id='owner-bakaris-synthetic'" >/dev/null
snapshot rotated_owner
rows_only witnessed rotated_owner public.staff
witness_api 401 witness/lookup witness
new_owner "$((ver+1))"
witness_api 403 witness/lookup witness
witness_json 201 rebound
witness_api 409 witness/lookup rebound
read_owner 200
jq -e '.drawerHold and .witnessDecision=="BALANCED_WITNESSED" and (.witnessAttemptEligible|not)' "$scratch/response" >/dev/null
snapshot rotated_denied
unchanged rotated_owner rotated_denied
sql -c 'GRANT EXECUTE ON FUNCTION public.strict_drawer_count_ready() TO taukei_app'
request 503 client pos.bakaris-synthetic.test /health/ready -
sql -c 'REVOKE EXECUTE ON FUNCTION public.strict_drawer_count_ready() FROM taukei_app'
sql -c "ALTER FUNCTION public.strict_drawer_witness_ready() SET TimeZone='Asia/Kuala_Lumpur'"
request 503 client pos.bakaris-synthetic.test /health/ready -
sql -c "ALTER FUNCTION public.strict_drawer_witness_ready() SET TimeZone='UTC'"
request 200 client pos.bakaris-synthetic.test /health/ready -
stop_api
unset TAUKEI_STRICT_CATALOG_DRAWER_WITNESS
start_api inverse-c02.log TAUKEI_STRICT_CATALOG_DRAWER_COUNT=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
export TAUKEI_STRICT_CATALOG_DRAWER_WITNESS=enabled
start_api final.log
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot final
unchanged rotated_owner final
oracle 3 3750
stop_api
echo "C03 $mode PASS: synthetic balanced witness evidence, count/shift remain frozen/open; no closure or release"
