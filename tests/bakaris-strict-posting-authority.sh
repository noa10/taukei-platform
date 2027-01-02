#!/usr/bin/env bash
set -Eeuo pipefail
# B2b fresh sibling: opening, quote, prepare, one unresolved claim, synthetic posting only.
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
case "$mode" in full|smoke|canonical|expiry|quote-commit-expiry|negative|revoke-order|rotation-first|rotation-order|price-order|retired-before|retired-after|b1-marker|b2a-marker) ;; *) exit 2 ;; esac
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
[[ -f apps/api/dist/main.js ]]
scratch=$(mktemp -d /tmp/bakaris-strict-b2b.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'if [[ $- == *e* ]]; then failed_stop=1; printf "Strict B2b fixture failed at line %s\n" "$LINENO" >&2; fi' ERR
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
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle','strict_post') AND c.relkind='r' ORDER BY n.nspname,c.relname
\gexec
SQL
  sql <<'SQL' >"$scratch/$1.seq"
SELECT format('SELECT %L,%s,last_value,is_called FROM %I.%I',n.nspname||'.'||c.relname,s.seqcache,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_sequence s ON s.seqrelid=c.oid
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle','strict_post') ORDER BY n.nspname,c.relname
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
if [[ $mode == retired-before ]]; then
  sql -c "INSERT INTO public.retired_idempotency_keys(idempotency_key) VALUES ('00000000-0000-0000-0000-000000000021')" >/dev/null
  snapshot retired
  if sql -f tests/bakaris-strict-posting-authority.sql >"$scratch/cutover.out" 2>"$scratch/cutover.err"; then
    echo 'Unexpected cutover with retired legacy key' >&2; exit 1
  fi
  grep -q 'Expected clean enrolled B0 sibling fixture without B1 or B2a' "$scratch/cutover.err"
  [[ $(sql -c "SELECT to_regnamespace('strict_post') IS NULL") == t ]]
  snapshot unchanged_retired
  unchanged retired unchanged_retired
  start_api wrong-retired.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_POSTING=enabled
  request 503 client pos.bakaris-synthetic.test /health/ready -
  stop_api
  echo 'RETIRED BEFORE B2b PASS'
  exit 0
fi
if [[ $mode == b1-marker || $mode == b2a-marker ]]; then
  if [[ $mode == b1-marker ]]; then
    old_flag=TAUKEI_STRICT_CATALOG_PREPARE; old_sql=tests/bakaris-strict-prepare-authority.sql
  else
    old_flag=TAUKEI_STRICT_CATALOG_SETTLEMENT; old_sql=tests/bakaris-strict-settlement-authority.sql
  fi
  sql -f "$old_sql" >/dev/null
  start_api old.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled "$old_flag=enabled"
  request 200 client pos.bakaris-synthetic.test /health/ready -
  request 404 client pos.bakaris-synthetic.test /catalog/strict/settle cashier -X POST --json "$scratch/body"
  request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
  jq 'del(.schemaVersion,.openingEvidenceEligible)' "$scratch/response" >"$scratch/scope"
  jq -n --slurpfile sc "$scratch/scope" '{intentId:"00000000-0000-0000-0000-000000000012",shiftId:"strict-open",openingSen:20000,expectedScope:$sc[0]}' >"$scratch/open"
  request 200 client pos.bakaris-synthetic.test /catalog/opening cashier -X POST --json "$scratch/open"
  jq -n --slurpfile sc "$scratch/scope" '{requestId:"00000000-0000-0000-0000-000000000023",shiftId:"strict-open",items:[{productId:"rice",quantity:1,modifiers:[]}],expectedScope:$sc[0]}' >"$scratch/quote"
  request 200 client pos.bakaris-synthetic.test /catalog/strict/quote cashier -X POST --json "$scratch/quote"
  cp "$scratch/response" "$scratch/q"
  jq -n --slurpfile q "$scratch/q" --slurpfile sc "$scratch/scope" '{intentId:"00000000-0000-0000-0000-000000000032",requestId:$q[0].requestId,shiftId:$q[0].shiftId,quoteFingerprint:$q[0].quoteFingerprint,totalSen:$q[0].totalSen,tenderedSen:1000,changeSen:(1000-$q[0].totalSen),expectedScope:$sc[0]}' >"$scratch/prepare"
  request 200 client pos.bakaris-synthetic.test /catalog/strict/prepare cashier -X POST --json "$scratch/prepare"
  cp "$scratch/response" "$scratch/prior-history"
  snapshot prior
  stop_api
  if sql -f tests/bakaris-strict-posting-authority.sql >"$scratch/cutover.out" 2>"$scratch/cutover.err"; then
    echo 'Unexpected conversion of earlier sibling' >&2; exit 1
  fi
  grep -q 'Expected clean enrolled B0 sibling fixture without B1 or B2a' "$scratch/cutover.err"
  [[ $(sql -c "SELECT to_regnamespace('strict_post') IS NULL") == t ]]
  start_api wrong-sibling.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_POSTING=enabled
  request 503 client pos.bakaris-synthetic.test /health/ready -
  stop_api
  start_api original.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled "$old_flag=enabled"
  request 200 client pos.bakaris-synthetic.test /health/ready -
  request 200 client pos.bakaris-synthetic.test /catalog/strict/lookup cashier -X POST --json "$scratch/prepare"
  cmp "$scratch/prior-history" "$scratch/response"
  snapshot prior_after
  unchanged prior prior_after
  stop_api
  echo "Earlier populated sibling $mode retained, POSTING refused"
  exit 0
fi
sql -f tests/bakaris-strict-posting-authority.sql >/dev/null
printf 'Observed B2b sibling fixture contract SHA256: %s\n' "$(sql -c 'SELECT strict_post.contract_digest()')"
sql -c "SELECT n.nspname||'.'||p.proname,encode(sha256(convert_to(p.prosrc,'UTF8')),'hex'),p.proconfig FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE (n.nspname='public' AND p.proname IN ('strict_post_ready','strict_post_command')) OR (n.nspname='strict_post' AND p.proname='contract_digest') ORDER BY 1"
snapshot clean
cat "$scratch/clean.seq"
export TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_POSTING=enabled
start_api b2b.log
request 200 client pos.bakaris-synthetic.test /health/ready -
request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
jq 'del(.schemaVersion,.openingEvidenceEligible)' "$scratch/response" >"$scratch/scope"
if [[ $mode == retired-after ]]; then
  sql -c "INSERT INTO public.retired_idempotency_keys(idempotency_key) VALUES ('00000000-0000-0000-0000-000000000021')" >/dev/null
  snapshot retired
  changed_only clean retired 'public.retired_idempotency_keys'
  request 503 client pos.bakaris-synthetic.test /health/ready -
  request 503 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
  [[ $(sql -c 'SELECT count(*) FROM strict_post.permits') == 0 ]]
  snapshot retired_after
  unchanged retired retired_after
  stop_api
  echo 'RETIRED AFTER B2b PASS'
  exit 0
fi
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
const [dir,port,path,input,auth,mode]=process.argv.slice(2);
const token=readFileSync(dir+'/'+auth,'utf8').trim().slice('Authorization: '.length);
const body=readFileSync(dir+'/'+input);
const req=https.request({hostname:'127.0.0.1',servername:'pos.bakaris-synthetic.test',port:Number(port),
 path:'/api/v1'+path,method:'POST',minVersion:'TLSv1.3',rejectUnauthorized:true,
 ca:readFileSync(dir+'/ca.crt'),cert:readFileSync(dir+'/client.crt'),key:readFileSync(dir+'/client.key'),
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
req.setTimeout(420000,()=>req.destroy(new Error('strict waiter timeout')));
req.end(body);
JS
wait_blocked(){
  local label=$1 n blocked=0
  for _ in {1..120}; do
    n=$(sql -c "SELECT count(*) FROM pg_stat_activity w WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_post_command%' AND w.wait_event_type='Lock' AND EXISTS (SELECT FROM pg_stat_activity b WHERE b.application_name='b2b-holder' AND b.pid=ANY(pg_blocking_pids(w.pid)))")
    if [[ $n == 1 ]]; then blocked=1; break; fi
    sleep .05
  done
  [[ $blocked == 1 ]] || { echo "Missing actual API blocker: $label" >&2; exit 1; }
  sql -c "SELECT w.pid,w.wait_event_type,w.wait_event,pg_blocking_pids(w.pid),b.pid,b.application_name FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_post_command%' AND b.application_name='b2b-holder'"
  echo "Actual pg_blocking_pids RPC waiter: $label"
}
start_runtime_holder(){
  local op=$1 body=$2 end=$3 expiry
  rm -f "$scratch/held" "$scratch/release"
  expiry=$(verified_expiry cashier)
  cat >"$scratch/holder.sql" <<SQL
BEGIN;
SELECT current_user,current_setting('synchronous_commit'),current_setting('fsync'),current_setting('full_page_writes');
SELECT public.strict_post_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$expiry,:'op',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
$end;
SQL
  start_child drill env PGAPPNAME=b2b-holder psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v op="$op" -v body="$(cat "$scratch/$body")" -f "$scratch/holder.sql" >"$scratch/holder.log" 2>&1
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
  start_child drill env PGAPPNAME=b2b-holder psql -XAt -v ON_ERROR_STOP=1 -f "$scratch/gate.sql" >"$scratch/holder.log" 2>&1
  for _ in {1..100}; do [[ -f $scratch/held ]] && break; sleep .05; done
  [[ -f $scratch/held ]]
}
start_waiter(){
  start_child listener node "$scratch/waiter.mjs" "$scratch" "$port" "$1" "$2" "${3:-cashier}" normal >"$scratch/waiter-status"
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
mint_short(){
  node --input-type=module - "$scratch" "$1" <<'JS'
import {createHmac} from 'node:crypto';import {writeFileSync} from 'node:fs';
const [dir,name]=process.argv.slice(2),now=Math.floor(Date.now()/1000),exp=now+14;
const b=v=>Buffer.from(JSON.stringify(v)).toString('base64url');
const data=b({alg:'HS256',typ:'JWT'})+'.'+b({sub:'clerk-bakaris-synthetic',iss:'taukei-local-auth',aud:'taukei-api',
  sv:1,iat:now,exp,inst:'bakaris-synthetic'});
writeFileSync(dir+'/'+name,'Authorization: Bearer '+data+'.'+createHmac('sha256',process.env.AUTH_JWT_SECRET).update(data).digest('base64url'));
writeFileSync(dir+'/'+name+'-exp',String(exp));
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
wait_quote(){
  local rid=$1 ahead=$2
  for _ in {1..340}; do
    [[ $(sql -c "SELECT clock_timestamp()>=expires_at-interval '$ahead seconds' FROM strict_post.quotes WHERE request_id='$rid'") == t ]] && return 0
    sleep 1
  done
  echo 'Actual five-minute quote expiry wait timed out' >&2; return 1
}
start_owner_holder(){
  local statement=$1 end=$2
  rm -f "$scratch/held" "$scratch/release"
  cat >"$scratch/holder.sql" <<SQL
BEGIN;
$statement;
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
$end;
SQL
  start_child drill env PGAPPNAME=b2b-holder psql -XAt -v ON_ERROR_STOP=1 -f "$scratch/holder.sql" >"$scratch/holder.log" 2>&1
  for _ in {1..120}; do [[ -f $scratch/held ]] && break; sleep .05; done
  [[ -f $scratch/held ]]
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
# Exact denied routes and grants, reversible private fixture metadata poisoning.
if [[ $mode == full ]]; then
 runtime_functions=$(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT n.nspname||'.'||p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND p.prosecdef AND has_function_privilege(p.oid,'EXECUTE') ORDER BY 1")
 [[ $runtime_functions == $'public.api_authorize_bearer\npublic.api_installation_ready\npublic.strict_post_command\npublic.strict_post_ready\npublic.synthetic_site_ready' ]]
 printf 'Exact runtime definer grants:\n%s\n' "$runtime_functions"
 sql_must_deny "SELECT * FROM strict_post.ledger" 'permission denied'
 sql_must_deny "SELECT public.practice_cash('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','opening-scope','{}'::jsonb)" 'permission denied'
 sql_must_deny "SELECT public.create_sale_v6(NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL)" 'permission denied'
 for value in NULL 0 -1 1 9007199254740992; do
   sql_must_deny "SELECT public.strict_post_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$value,'scope','{}'::jsonb)" INVALID_SESSION
 done
 printf '{}' >"$scratch/noop"
 for path in /catalog/open /catalog/quote /catalog/recover /catalog/practice /catalog/receipt /catalog/reconcile /catalog/enroll /catalog/menu /catalog/price /catalog/dispatch /catalog/consume /catalog/inspection /catalog/strict/no-cash/propose /catalog/strict/no-cash/witness /catalog/strict/drawer/count /catalog/strict/drawer/release /sales /auth/session /synthetic/shifts/nonexistent/close /cash/drawer/nonexistent; do
   request 404 client pos.bakaris-synthetic.test "$path" cashier -X POST --json "$scratch/noop"
 done
 request 400 client pos.bakaris-synthetic.test /catalog/strict/settle cashier -X POST --json "$scratch/noop"
 request 403 manager pos.bakaris-synthetic.test /catalog/strict/scope cashier
 request 403 other pos.bakaris-synthetic.test /catalog/strict/scope cashier
 request 403 manager pos.bakaris-synthetic.test /catalog/opening/scope manager
 request 421 client wrong.example.org /catalog/strict/scope cashier
 sql -c 'ALTER SEQUENCE public.order_number_seq CACHE 2' >/dev/null
 request 503 client pos.bakaris-synthetic.test /health/ready -
 sql -c 'ALTER SEQUENCE public.order_number_seq CACHE 1' >/dev/null
 request 200 client pos.bakaris-synthetic.test /health/ready -
 sql -c 'GRANT EXECUTE ON FUNCTION public.create_sale_v6(text,text,text,text,text,jsonb,text,integer,timestamptz) TO taukei_app' >/dev/null
 request 503 client pos.bakaris-synthetic.test /health/ready -
 sql -c 'REVOKE EXECUTE ON FUNCTION public.create_sale_v6(text,text,text,text,text,jsonb,text,integer,timestamptz) FROM taukei_app' >/dev/null
 request 200 client pos.bakaris-synthetic.test /health/ready -
 snapshot all_denials
 unchanged clean all_denials
 stop_api
 for old in baseline a b0 b1 b2a; do
   case "$old" in
    baseline) start_api wrong-baseline.log -u TAUKEI_STRICT_CATALOG -u TAUKEI_STRICT_CATALOG_CASH -u TAUKEI_STRICT_CATALOG_POSTING ;;
    a) start_api wrong-a.log -u TAUKEI_STRICT_CATALOG_CASH -u TAUKEI_STRICT_CATALOG_POSTING ;;
    b0) start_api wrong-b0.log -u TAUKEI_STRICT_CATALOG_POSTING ;;
    b1) start_api wrong-b1.log -u TAUKEI_STRICT_CATALOG_POSTING TAUKEI_STRICT_CATALOG_PREPARE=enabled ;;
    b2a) start_api wrong-b2a.log -u TAUKEI_STRICT_CATALOG_POSTING TAUKEI_STRICT_CATALOG_SETTLEMENT=enabled ;;
   esac
   request 503 client pos.bakaris-synthetic.test /health/ready -
   request 404 client pos.bakaris-synthetic.test /catalog/strict/settle cashier -X POST --json "$scratch/noop"
   stop_api
 done
 start_api b2b-restored.log
 request 200 client pos.bakaris-synthetic.test /health/ready -
fi

opening_json 12 strict-open open
post 200 /catalog/opening open
quote_json 23 rice quote1
jq '.items=[{productId:"rice",quantity:2,modifiers:["egg"]}]' "$scratch/quote1" >"$scratch/quote"
post 200 /catalog/strict/quote quote
cp "$scratch/response" "$scratch/q1"
if [[ $mode == full ]]; then
 quote_json 24 rival quote2
 jq '.items=[{productId:"rival",quantity:2,modifiers:["egg"]}]' "$scratch/quote2" >"$scratch/quote2-ordered"
 post 200 /catalog/strict/quote quote2-ordered
 cp "$scratch/response" "$scratch/q2"
 quote_json 25 rice quote3
 jq '.items=[{productId:"rice",quantity:1,modifiers:["egg"]},{productId:"rival",quantity:1,modifiers:[]}]' "$scratch/quote3" >"$scratch/quote3-ordered"
 post 200 /catalog/strict/quote quote3-ordered
 cp "$scratch/response" "$scratch/q3"
 prepare_json 33 q2 1800 prep2
 prepare_json 34 q3 1500 prep3
fi
prepare_json 32 q1 1500 prep1
post 200 /catalog/strict/prepare prep1
jq -e '.decision=="PREPARED" and .hold and .syntheticAttemptEligible and (.cashAcceptanceAvailable|not) and (.settlementAvailable|not)' "$scratch/response" >/dev/null
snapshot held
if [[ $mode == smoke ]]; then
  post 200 /catalog/strict/settle prep1
  jq -e '.decision=="COMMITTED" and .receipt.totalSen==1300 and (.hold|not) and (.syntheticAttemptEligible|not)' "$scratch/response"
  snapshot posted
  seq_one held posted
  cp "$scratch/response" "$scratch/committed"
  for op in prepare lookup settle; do post 200 "/catalog/strict/$op" prep1; cmp "$scratch/committed" "$scratch/response"; done
  snapshot replay
  unchanged posted replay
  [[ $(sql -c 'SELECT strict_post.valid_state()') == t ]]
  stop_api
  echo 'B2b smoke PASS'
  exit 0
fi

# Real current runtime sessions, not changing server/global settings. A
# function's SET applies inside its body only: explicitly observe the
# caller's noncanonical session before/after RPC and after actual COMMIT.
if [[ $mode == canonical ]]; then
 session_rpc(){
  local zone=$1 style=$2 op=$3 body=$4 label=$5 exp
  exp=$(verified_expiry cashier)
  psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v zone="$zone" -v style="$style" -v op="$op" \
    -v body="$(cat "$scratch/$body")" -v pin="$pin" -v exp="$exp" <<'SQL' >"$scratch/$label.out"
SET TIME ZONE :'zone';
SET SESSION DateStyle TO :'style';
SELECT 'BEFORE',current_user,current_setting('TimeZone'),current_setting('DateStyle');
BEGIN;
SELECT 'READY',public.strict_post_ready() IS NOT NULL;
SELECT public.strict_post_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,:'pin',:'exp'::bigint,:'op',:'body'::jsonb);
SELECT 'AFTER_RPC',current_user,current_setting('TimeZone'),current_setting('DateStyle');
COMMIT;
SELECT 'AFTER_COMMIT',current_user,current_setting('TimeZone'),current_setting('DateStyle');
SQL
  grep -Fx "BEFORE|taukei_app|$zone|$style" "$scratch/$label.out"
  grep -qx 'READY|t' "$scratch/$label.out"
  grep -Fx "AFTER_RPC|taukei_app|$zone|$style" "$scratch/$label.out"
  grep -qx COMMIT "$scratch/$label.out"
  grep -Fx "AFTER_COMMIT|taukei_app|$zone|$style" "$scratch/$label.out"
  grep '^{' "$scratch/$label.out" >"$scratch/$label.json"
  [[ $(wc -l <"$scratch/$label.json" | tr -d ' ') == 1 ]]
 }
 # First *actual* new posting in an explicitly UTC/ISO YMD runtime session.
 session_rpc UTC 'ISO, YMD' settle prep1 utc-post
 jq -e '.decision=="COMMITTED" and .receipt.totalSen==1300 and
   (.preparedAt|test("(Z|\\+00:00)$")) and (.quoteExpiresAt|test("(Z|\\+00:00)$")) and
   (.receipt.businessDate|test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))' "$scratch/utc-post.json" >/dev/null
 snapshot utc_posted
 seq_one held utc_posted
 oracle 1 1300
 # Actual separate sessions with noncanonical zone and DateStyle must return
 # the *exact byte-expressed JSON* and leave all rows/sequence state unchanged.
 for op in prepare lookup settle; do
   session_rpc Asia/Kuala_Lumpur 'SQL, DMY' "$op" prep1 "kl-$op"
   cmp "$scratch/utc-post.json" "$scratch/kl-$op.json"
 done
 session_rpc UTC 'ISO, YMD' lookup prep1 utc-replay
 cmp "$scratch/utc-post.json" "$scratch/utc-replay.json"
 snapshot alternate_history
 unchanged utc_posted alternate_history
 echo 'Separate current authorized Asia/Kuala_Lumpur SQL,DMY sessions: readiness true, identical COMMITTED history bytes, unchanged rows+seq'

 # Exact config drift detection. Change only private disposable definitions;
 # restore literal order and values, never weaken or bypass readiness.
 sql -c "ALTER FUNCTION strict_post.record_mark() RESET TimeZone" >/dev/null
 request 503 client pos.bakaris-synthetic.test /health/ready -
 post 503 /catalog/strict/lookup prep1
 [[ $(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT public.strict_post_ready() IS NULL") == t ]]
 sql -c "ALTER FUNCTION strict_post.record_mark() RESET DateStyle; ALTER FUNCTION strict_post.record_mark() SET TimeZone TO 'UTC'; ALTER FUNCTION strict_post.record_mark() SET DateStyle TO 'ISO, YMD'" >/dev/null
 request 200 client pos.bakaris-synthetic.test /health/ready -
 sql -c "ALTER FUNCTION public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb) RESET DateStyle" >/dev/null
 request 503 client pos.bakaris-synthetic.test /health/ready -
 post 503 /catalog/strict/lookup prep1
 [[ $(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT public.strict_post_ready() IS NULL") == t ]]
 exp=$(verified_expiry cashier)
 if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v body="$(cat "$scratch/prep1")" -v pin="$pin" -v exp="$exp" <<'SQL' >"$scratch/poison-rpc.out" 2>"$scratch/poison-rpc.err"
SELECT public.strict_post_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,:'pin',:'exp'::bigint,'lookup',:'body'::jsonb);
SQL
 then echo 'Raw runtime command accepted after public config drift' >&2; exit 1; fi
 grep -q 'STAFF_FORBIDDEN' "$scratch/poison-rpc.err"
 sql -c "ALTER FUNCTION public.strict_post_command(text,text,text,integer,text,bigint,text,jsonb) SET DateStyle TO 'ISO, YMD'" >/dev/null
 request 200 client pos.bakaris-synthetic.test /health/ready -
 sql -c "ALTER FUNCTION public.strict_post_ready() RESET TimeZone" >/dev/null
 request 503 client pos.bakaris-synthetic.test /health/ready -
 [[ $(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT public.strict_post_ready() IS NULL") == t ]]
 sql -c "ALTER FUNCTION public.strict_post_ready() RESET DateStyle; ALTER FUNCTION public.strict_post_ready() SET TimeZone TO 'UTC'; ALTER FUNCTION public.strict_post_ready() SET DateStyle TO 'ISO, YMD'" >/dev/null
 request 200 client pos.bakaris-synthetic.test /health/ready -
 snapshot restored_pins
 unchanged utc_posted restored_pins
 echo 'Private mark and public command/readiness canonical GUC drift failed closed; raw command refused; exact restoration unchanged'

 # New quote, preparation and settlement from actual alternate runtime
 # sessions. Each RPC must restore caller GUCs; deferred COMMIT must validate
 # canonical historical marks even after dispatcher settings have gone.
 quote_json 24 rival alt-quote-base
 jq '.items=[{productId:"rival",quantity:2,modifiers:["egg"]}]' "$scratch/alt-quote-base" >"$scratch/alt-quote"
 session_rpc Asia/Kuala_Lumpur 'SQL, DMY' quote alt-quote alt-new-quote
 jq -e '.totalSen==1300 and (.expiresAt|test("(Z|\\+00:00)$"))' "$scratch/alt-new-quote.json" >/dev/null
 prepare_json 33 alt-new-quote.json 1800 alt-prep
 session_rpc Asia/Kuala_Lumpur 'SQL, DMY' prepare alt-prep alt-new-prepare
 jq -e '.decision=="PREPARED" and .hold and (.preparedAt|test("(Z|\\+00:00)$"))' "$scratch/alt-new-prepare.json" >/dev/null
 snapshot alt_held
 session_rpc Asia/Kuala_Lumpur 'SQL, DMY' settle alt-prep alt-new-settle
 jq -e '.decision=="COMMITTED" and .receipt.totalSen==1300 and
    (.preparedAt|test("(Z|\\+00:00)$")) and (.quoteExpiresAt|test("(Z|\\+00:00)$")) and
    (.receipt.businessDate|test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))' "$scratch/alt-new-settle.json" >/dev/null
 snapshot alt_committed
 seq_one alt_held alt_committed
 oracle 2 2600
 session_rpc UTC 'ISO, YMD' lookup alt-prep second-utc
 cmp "$scratch/alt-new-settle.json" "$scratch/second-utc.json"
 session_rpc Asia/Kuala_Lumpur 'SQL, DMY' settle alt-prep second-kl
 cmp "$scratch/alt-new-settle.json" "$scratch/second-kl.json"
 snapshot alt_replayed
 unchanged alt_committed alt_replayed
 # HTTP guarded readiness + exact raw historical receipt still valid.
 request 200 client pos.bakaris-synthetic.test /health/ready -
 post 200 /catalog/strict/lookup alt-prep
 jq -S . "$scratch/alt-new-settle.json" >"$scratch/alt-canonical.sorted"
 jq -S . "$scratch/response" >"$scratch/alt-http.sorted"
 cmp "$scratch/alt-canonical.sorted" "$scratch/alt-http.sorted"
 snapshot final_canonical
 unchanged alt_committed final_canonical
 stop_api
 echo 'B2b canonical TimeZone/DateStyle PASS: UTC then actual alternate-session new posting/COMMIT and exact historical bytes, no config drift acceptance'
 exit 0
fi

# Distinct owner-only negative transactions call the real original helper.
# Nothing disables a guard, grants a new runtime capability or edits a quote.
if [[ $mode == negative ]]; then
  exp=$(verified_expiry cashier)
  if sql -v body="$(cat "$scratch/prep1")" -v pin="$pin" <<'SQL' >"$scratch/no-permit.out" 2>"$scratch/no-permit.err"
BEGIN;
SELECT public.practice_cash('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,:'pin','practice',
 jsonb_build_object('requestId',:'body'::jsonb->'requestId','shiftId',:'body'::jsonb->'shiftId','tenderedSen',:'body'::jsonb->'tenderedSen'));
COMMIT;
SQL
  then echo 'Unexpected owner helper without permit' >&2; exit 1; fi
  grep -q 'STRICT_POST_INTEGRITY' "$scratch/no-permit.err"
  snapshot no_permit
  unchanged held no_permit
  echo 'No-permit helper refused at checkout before either nextval'
  previous=no_permit
  for variant in missing-terminal missing-ledger retained-claim extra-mark; do
    cat >"$scratch/negative.sql" <<'SQL'
BEGIN;
SELECT pg_advisory_xact_lock(hashtextextended('strict-post-v3:bakaris-synthetic:outlet-bakaris-synthetic',0));
SELECT pg_advisory_xact_lock(hashtextextended('bakaris-synthetic'||(:'body'::jsonb->>'requestId'),0));
SELECT pg_advisory_xact_lock(hashtextextended(:'body'::jsonb->>'requestId',0));
SELECT pg_advisory_xact_lock(hashtextextended('taukei-checkout:'||(:'body'::jsonb->>'requestId'),0));
LOCK TABLE public.retired_idempotency_keys IN SHARE MODE;
SELECT strict_post.auth('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,:'pin',:'exp'::bigint);
SELECT strict_post.live_quote_matches(q) FROM strict_post.quotes q WHERE request_id=(:'body'::jsonb->>'requestId')::uuid;
INSERT INTO strict_post.permits
 SELECT pg_current_xact_id(),q.site_id,'SETTLE',q.scope,q.merchant_id,:'body'::jsonb,:'exp'::bigint,q.expires_at,clock_timestamp()
 FROM strict_post.quotes q WHERE q.request_id=(:'body'::jsonb->>'requestId')::uuid;
SELECT public.practice_cash('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,:'pin','practice',
 jsonb_build_object('requestId',:'body'::jsonb->'requestId','shiftId',:'body'::jsonb->'shiftId','tenderedSen',:'body'::jsonb->'tenderedSen'));
SELECT 'ACTUAL_HELPER_COMPLETE', (SELECT count(*) FROM public.orders),(SELECT count(*) FROM public.payments),
 (SELECT count(*) FROM public.receipts),(SELECT count(*) FROM public.outbox_events),(SELECT count(*) FROM public.station_print_pairs);
SELECT 'SEQUENCE_DURING',last_value,is_called FROM public.order_number_seq;
SELECT 'SEQUENCE_DURING',last_value,is_called FROM public.receipt_number_seq;
SQL
    if [[ $variant == retained-claim || $variant == extra-mark ]]; then
      cat >>"$scratch/negative.sql" <<'SQL'
SELECT strict_post.record_ledger(pg_current_xact_id(),i,r.result) FROM strict_post.intents i
 JOIN public.practice_receipts r USING(site_id,request_id) WHERE i.intent_id=(:'body'::jsonb->>'intentId')::uuid;
SQL
    fi
    if [[ $variant == extra-mark ]]; then
      cat >>"$scratch/negative.sql" <<'SQL'
DELETE FROM strict_post.active_claims WHERE intent_id=(:'body'::jsonb->>'intentId')::uuid;
INSERT INTO strict_post.write_marks VALUES(pg_current_xact_id(),'order_items','INSERT',
 '["00000000-0000-0000-0000-000000000099",99]'::jsonb,NULL,
 '{"order_id":"00000000-0000-0000-0000-000000000099","line_number":99}'::jsonb);
SQL
    fi
    if [[ $variant != missing-terminal ]]; then
      echo "INSERT INTO strict_post.terminals VALUES(pg_current_xact_id(),clock_timestamp(),'COMMITTED');" >>"$scratch/negative.sql"
    fi
    cat >>"$scratch/negative.sql" <<'SQL'
SELECT 'ACTUAL_PRIVATE_STATE',(SELECT count(*) FROM strict_post.ledger),(SELECT count(*) FROM strict_post.active_claims),
 (SELECT count(*) FROM strict_post.terminals WHERE tx=pg_current_xact_id());
SET LOCAL ROLE taukei_app;
SELECT current_user,current_setting('synchronous_commit');
COMMIT;
SQL
    rc=0
    sql -v body="$(cat "$scratch/prep1")" -v pin="$pin" -v exp="$exp" -f "$scratch/negative.sql" >"$scratch/$variant.out" 2>"$scratch/$variant.err" || rc=$?
    [[ $rc == 3 ]]
    grep -qx 'ACTUAL_HELPER_COMPLETE|1|1|1|1|1' "$scratch/$variant.out"
    grep -qx 'taukei_app|on' "$scratch/$variant.out"
    grep -q 'STRICT_POST_INTEGRITY' "$scratch/$variant.err"
    case "$variant" in
      missing-terminal) grep -qx 'ACTUAL_PRIVATE_STATE|0|1|0' "$scratch/$variant.out"; grep -q 'Missing terminal' "$scratch/$variant.err" ;;
      missing-ledger) grep -qx 'ACTUAL_PRIVATE_STATE|0|1|1' "$scratch/$variant.out"; grep -q 'Missing ledger' "$scratch/$variant.err" ;;
      retained-claim) grep -qx 'ACTUAL_PRIVATE_STATE|1|1|1' "$scratch/$variant.out"; grep -q 'Retained claim XOR' "$scratch/$variant.err" ;;
      extra-mark) grep -qx 'ACTUAL_PRIVATE_STATE|1|0|1' "$scratch/$variant.out"; grep -q 'Incorrect immutable transition or posting marks' "$scratch/$variant.err" ;;
    esac
    if grep -q 'permission denied' "$scratch/$variant.err"; then exit 1; fi
    snapshot "$variant"
    cmp "$scratch/held.rows" "$scratch/$variant.rows"
    seq_one "$previous" "$variant"
    sed -n 's/^SEQUENCE_DURING|//p' "$scratch/$variant.out" >"$scratch/during.seq"
    cut -d '|' -f3-4 "$scratch/$variant.seq" >"$scratch/after.seq"
    cmp "$scratch/during.seq" "$scratch/after.seq"
    grep -E 'ACTUAL_(HELPER_COMPLETE|PRIVATE_STATE)|taukei_app\|' "$scratch/$variant.out"
    grep -E 'ERROR:|DETAIL:' "$scratch/$variant.err"
    previous=$variant
    echo "Actual runtime COMMIT rejected $variant; all 52 row fingerprints equal; exactly observed CACHE1 rollback allocations"
  done
  oracle 0 0
  post 200 /catalog/strict/settle prep1
  snapshot control
  seq_one "$previous" control
  oracle 1 1300
  stop_api
  echo 'B2b negative deferred COMMIT cases PASS'
  exit 0
fi

# Fully completed runtime posting returned before deadline, then actual COMMIT
# is attempted only after it crosses. Snapshot visible seq state while held
# establishes the real nontransactional allocation, not an inferred gap.
expiry_commit(){
  local auth="$1" reason="$2" deadline="$3" exp
  exp=$(verified_expiry "$auth")
  rm -f "$scratch/held" "$scratch/release"
  cat >"$scratch/commit.sql" <<SQL
BEGIN;
SELECT current_user,current_setting('synchronous_commit'),current_setting('fsync'),current_setting('full_page_writes');
SELECT public.strict_post_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$exp,'settle',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
COMMIT;
SQL
  start_child drill env PGAPPNAME=b2b-expiring-commit bash -c '
    set +e
    psql "$1" -XAt -v ON_ERROR_STOP=1 -v body="$2" -f "$3" >"$4" 2>"$5"
    rc=$?
    printf "%s\n" "$rc" >"$6"
    [[ $rc == 3 ]]
  ' bash "$DATABASE_URL" "$(cat "$scratch/prep1")" "$scratch/commit.sql" "$scratch/commit.out" "$scratch/commit.err" "$scratch/commit.status"
  for _ in {1..120}; do [[ -f $scratch/held ]] && break; sleep .05; done
  [[ -f $scratch/held ]] || { cat "$scratch/commit.err" >&2; exit 1; }
  grep -qx 'taukei_app|on|on|on' "$scratch/commit.out"
  grep '^{' "$scratch/commit.out" | jq -e '.decision=="COMMITTED" and .receipt.totalSen==1300' >/dev/null
  [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())<$exp") == t ]]
  [[ $(sql -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='b2b-expiring-commit' AND usename='taukei_app' AND state='idle in transaction'") == 1 ]]
  snapshot commit_held
  cmp "$scratch/before_commit.rows" "$scratch/commit_held.rows"
  seq_one before_commit commit_held
  if [[ $reason == INVALID_SESSION ]]; then wait_epoch "$deadline"; else wait_quote "$(uuid 23)" 0; fi
  touch "$scratch/release"
  finish_child "$drill"; drill=
  [[ $(cat "$scratch/commit.status") == 3 ]]
  grep -q "ERROR:  $reason" "$scratch/commit.err"
  if grep -Eq 'STRICT_POST_INTEGRITY|permission denied' "$scratch/commit.err"; then exit 1; fi
  snapshot commit_failed
  unchanged commit_held commit_failed
  [[ $(sql -c 'SELECT count(*) FROM strict_post.active_claims') == 1 ]]
  oracle 0 0
  printf 'Actual runtime COMMIT rejected %s; all durable rows rolled back and only observed sequence allocations retained\n' "$reason"
}
if [[ $mode == expiry ]]; then
  # Real selected product/modifier membership row waiter, not just outer gate.
  start_owner_holder "SELECT * FROM public.product_modifiers WHERE product_id='rice' AND modifier_id='egg' FOR UPDATE" ROLLBACK
  mint_short internal-expiry
  exp=$(cat "$scratch/internal-expiry-exp")
  start_waiter /catalog/strict/settle prep1 internal-expiry
  wait_blocked 'first new HTTP settle blocked on actual selected product_modifiers row before signed expiry'
  [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())<$exp") == t ]]
  snapshot internal_still_held
  unchanged held internal_still_held
  wait_epoch "$exp"
  release_waiter 401
  jq -e '.code=="INVALID_SESSION"' "$scratch/waiter-response" >/dev/null
  snapshot internal_refused
  unchanged held internal_refused
  echo 'Internal selected association wait crossed actual signed expiry; no permit/nextval'
  # Same gate actual verified bearer short expiry after complete helper+ledger.
  mint_short commit-expiry
  snapshot before_commit
  expiry_commit commit-expiry INVALID_SESSION "$(cat "$scratch/commit-expiry-exp")"
  # Then exercise actual natural five-minute quote expiry during modifier row wait.
  wait_quote "$(uuid 23)" 20
  start_owner_holder "SELECT * FROM public.modifiers WHERE id='egg' FOR UPDATE" ROLLBACK
  start_waiter /catalog/strict/settle prep1
  wait_blocked 'new settle blocked on selected modifier row before actual quote expiry'
  [[ $(sql -c "SELECT clock_timestamp()<expires_at FROM strict_post.quotes WHERE request_id='$(uuid 23)'") == t ]]
  snapshot pre_quote_expiry
  unchanged commit_failed pre_quote_expiry
  wait_quote "$(uuid 23)" 0
  release_waiter 409
  jq -e '.code=="QUOTE_CHANGED"' "$scratch/waiter-response" >/dev/null
  snapshot expired_hold
  unchanged pre_quote_expiry expired_hold
  post 200 /catalog/strict/lookup prep1
  jq -e '.decision=="PREPARED" and .hold and .quoteStatus=="expired" and (.syntheticAttemptEligible|not)' "$scratch/response" >/dev/null
  request 200 client pos.bakaris-synthetic.test /health/ready -
  stop_api
  echo 'B2b internal lock + bearer/quote expiry PASS'
  exit 0
fi
if [[ $mode == quote-commit-expiry ]]; then
  wait_quote "$(uuid 23)" 20
  snapshot before_commit
  expiry_commit cashier QUOTE_CHANGED 0
  post 200 /catalog/strict/lookup prep1
  jq -e '.decision=="PREPARED" and .hold and .quoteStatus=="expired"' "$scratch/response" >/dev/null
  request 200 client pos.bakaris-synthetic.test /health/ready -
  stop_api
  echo 'B2b complete posting natural quote expiry COMMIT PASS'
  exit 0
fi

if [[ $mode == rotation-first ]]; then
  start_gate_holder
  start_waiter /catalog/strict/settle prep1
  wait_blocked 'rotation-first actual settle gate'
  sql -c "UPDATE public.staff SET session_version=session_version+1 WHERE id='clerk-bakaris-synthetic'" >/dev/null
  snapshot rotated
  rows_only held rotated 'public.staff'
  cmp "$scratch/held.seq" "$scratch/rotated.seq"
  release_waiter 401
  snapshot rotated_refusal
  unchanged rotated rotated_refusal
  oracle 0 0
  request 200 client pos.bakaris-synthetic.test /health/ready -
  stop_api
  echo 'B2b rotation-first denial retained exact pending hold'
  exit 0
fi
if [[ $mode == rotation-order || $mode == price-order ]]; then
  start_runtime_holder settle prep1 COMMIT
  grep -qx 'taukei_app|on|on|on' "$scratch/holder.log"
  snapshot operation_held
  cmp "$scratch/held.rows" "$scratch/operation_held.rows"
  seq_one held operation_held
  if [[ $mode == rotation-order ]]; then
    admin_sql="UPDATE public.staff SET session_version=session_version+1 WHERE id='clerk-bakaris-synthetic'"
  else
    admin_sql="UPDATE public.menu_items SET price_sen=550 WHERE id='rice'; UPDATE public.modifiers SET price_sen=100 WHERE id='egg'"
  fi
  start_child listener env PGAPPNAME=b2b-admin psql -XAt -v ON_ERROR_STOP=1 -c "$admin_sql" >"$scratch/admin.log"
  blocked=0
  for _ in {1..120}; do
    if [[ $(sql -c "SELECT count(*) FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='b2b-admin' AND b.application_name='b2b-holder' AND w.wait_event_type='Lock'") == 1 ]]; then blocked=1; break; fi
    sleep .05
  done
  [[ $blocked == 1 ]]
  sql -c "SELECT w.pid,w.wait_event,pg_blocking_pids(w.pid),b.pid FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='b2b-admin' AND b.application_name='b2b-holder'"
  touch "$scratch/release"
  finish_child "$drill"; drill=
  finish_child "$listener"; listener=
  snapshot operation_first
  cmp "$scratch/operation_held.seq" "$scratch/operation_first.seq"
  oracle 1 1300
  if [[ $mode == rotation-order ]]; then
    post 401 /catalog/strict/lookup prep1
  else
    grep '^{' "$scratch/holder.log" >"$scratch/original"
    post 200 /catalog/strict/lookup prep1
    jq -S . "$scratch/original" >"$scratch/original.sorted"; jq -S . "$scratch/response" >"$scratch/response.sorted"
    cmp "$scratch/original.sorted" "$scratch/response.sorted"
  fi
  request 200 client pos.bakaris-synthetic.test /health/ready -
  snapshot final_operation
  unchanged operation_first final_operation
  stop_api
  echo "B2b actual operation-first and blocked $mode admin decision PASS"
  exit 0
fi
if [[ $mode == revoke-order ]]; then
  # Revocation wins after genuine gate wait: request held before auth locks.
  start_gate_holder
  start_waiter /catalog/strict/settle prep1
  wait_blocked 'revocation-first actual settle gate'
  sql -c "UPDATE public.station_devices SET revoked=true WHERE fingerprint='$pin'" >/dev/null
  snapshot revoked
  rows_only held revoked 'public.station_devices'
  cmp "$scratch/held.seq" "$scratch/revoked.seq"
  release_waiter 403
  snapshot revoked_refusal
  unchanged revoked revoked_refusal
  request 200 client pos.bakaris-synthetic.test /health/ready -
  # Isolated enrollment control fixture restored solely for opposite ordering.
  sql -c "UPDATE public.station_devices SET revoked=false WHERE fingerprint='$pin'" >/dev/null
  snapshot restored
  unchanged held restored
  start_runtime_holder settle prep1 COMMIT
  grep -qx 'taukei_app|on|on|on' "$scratch/holder.log"
  snapshot new_post_held
  cmp "$scratch/held.rows" "$scratch/new_post_held.rows"
  seq_one held new_post_held
  start_child listener env PGAPPNAME=b2b-revoker psql -XAt -v ON_ERROR_STOP=1 -c "UPDATE public.station_devices SET revoked=true WHERE fingerprint='$pin'" >"$scratch/admin.log"
  blocked=0
  for _ in {1..120}; do
    if [[ $(sql -c "SELECT count(*) FROM pg_stat_activity w JOIN pg_stat_activity b ON b.pid=ANY(pg_blocking_pids(w.pid)) WHERE w.application_name='b2b-revoker' AND b.application_name='b2b-holder' AND w.wait_event_type='Lock'") == 1 ]]; then blocked=1; break; fi
    sleep .05
  done
  [[ $blocked == 1 ]]
  touch "$scratch/release"
  finish_child "$drill"; drill=
  finish_child "$listener"; listener=
  snapshot operation_first
  cmp "$scratch/new_post_held.seq" "$scratch/operation_first.seq"
  oracle 1 1300
  post 403 /catalog/strict/lookup prep1
  request 200 client pos.bakaris-synthetic.test /health/ready -
  snapshot revoked_history
  unchanged operation_first revoked_history
  stop_api
  echo 'B2b actual revocation-first denial and operation-first commit, revoked historical receipt denied'
  exit 0
fi

[[ $mode == full ]]
# Equal totals, distinct carts, exact frozen digest and alternate intent,
# altered tender/change, malformed or foreign scope, no new writes.
jq '.tenderedSen=1600|.changeSen=300' "$scratch/prep1" >"$scratch/tender-changed"
post 409 /catalog/strict/settle tender-changed
jq --arg id "$(uuid 39)" '.intentId=$id' "$scratch/prep1" >"$scratch/alternate"
post 409 /catalog/strict/settle alternate
post 409 /catalog/strict/prepare alternate
jq --slurpfile q "$scratch/q2" '.quoteFingerprint=$q[0].quoteFingerprint' "$scratch/prep1" >"$scratch/swapped-digest"
post 409 /catalog/strict/settle swapped-digest
jq --slurpfile q "$scratch/q2" '.requestId=$q[0].requestId|.quoteFingerprint=$q[0].quoteFingerprint' "$scratch/prep1" >"$scratch/swapped-cart"
post 409 /catalog/strict/settle swapped-cart
jq '.expectedScope.outletId="foreign-outlet"' "$scratch/prep1" >"$scratch/foreign"
post 403 /catalog/strict/settle foreign
jq '.changeSen=0' "$scratch/prep1" >"$scratch/malformed"
post 400 /catalog/strict/settle malformed
post 409 /catalog/strict/prepare prep2
post 409 /catalog/strict/settle prep2
snapshot mismatch
unchanged held mismatch
oracle 0 0

# Same-id first settlement rolls back after actual allocation, waiting HTTP
# retry commits once and intentionally drops the first committed body.
start_runtime_holder settle prep1 ROLLBACK
grep -qx 'taukei_app|on|on|on' "$scratch/holder.log"
snapshot first_uncommitted
cmp "$scratch/held.rows" "$scratch/first_uncommitted.rows"
seq_one held first_uncommitted
start_child listener node "$scratch/waiter.mjs" "$scratch" "$port" /catalog/strict/settle prep1 cashier drop >"$scratch/waiter-status"
wait_blocked 'same settle waits on actual rollback holder before first HTTP commit and response loss'
touch "$scratch/release"
finish_child "$drill"; drill=
finish_child "$listener"; listener=
[[ $(cat "$scratch/waiter-status") == dropped ]]
snapshot first_committed
rows_only held first_committed 'public.checkout_requests,public.checkouts,public.kitchen_tickets,public.order_items,public.orders,public.outbox_events,public.payment_allocations,public.payments,public.practice_receipts,public.receipts,public.station_print_pairs,strict_post.active_claims,strict_post.ledger,strict_post.permits,strict_post.terminals,strict_post.write_marks'
seq_one first_uncommitted first_committed
oracle 1 1300
post 200 /catalog/strict/lookup prep1
cp "$scratch/response" "$scratch/history1"
jq -e '.decision=="COMMITTED" and .receipt.totalSen==1300 and (.cashAcceptanceAvailable|not) and (.settlementAvailable|not)' "$scratch/history1" >/dev/null
for op in prepare lookup settle; do post 200 "/catalog/strict/$op" prep1; cmp "$scratch/history1" "$scratch/response"; done
snapshot first_replayed
unchanged first_committed first_replayed

post 200 /catalog/strict/prepare prep2
snapshot second_held
# Competing prepared request must not enter until first settle releases;
# rollback retains original hold, while actual commit admits next prepare once.
start_runtime_holder settle prep2 ROLLBACK
snapshot second_uncommitted
cmp "$scratch/second_held.rows" "$scratch/second_uncommitted.rows"
seq_one second_held second_uncommitted
start_waiter /catalog/strict/prepare prep3
wait_blocked 'competing prepare blocked behind settlement ROLLBACK'
release_waiter 409
jq -e '.code=="DRAWER_HOLD"' "$scratch/waiter-response" >/dev/null
snapshot second_rollback
unchanged second_uncommitted second_rollback
oracle 1 1300
start_runtime_holder settle prep2 COMMIT
snapshot second_commit_held
cmp "$scratch/second_rollback.rows" "$scratch/second_commit_held.rows"
seq_one second_rollback second_commit_held
start_waiter /catalog/strict/prepare prep3
wait_blocked 'competing prepare blocked behind settlement COMMIT'
release_waiter 200
jq -e '.decision=="PREPARED" and .totalSen==1150' "$scratch/waiter-response" >/dev/null
snapshot next_after_commit
cmp "$scratch/second_commit_held.seq" "$scratch/next_after_commit.seq"
oracle 2 2600
post 200 /catalog/strict/lookup prep2
cp "$scratch/response" "$scratch/history2"
for op in prepare lookup settle; do post 200 "/catalog/strict/$op" prep1; cmp "$scratch/history1" "$scratch/response"; done
snapshot history_later_hold
unchanged next_after_commit history_later_hold

# Same-id actual commit waiter observes the one committed posting, no duplicate.
start_runtime_holder settle prep3 COMMIT
snapshot third_uncommitted
cmp "$scratch/history_later_hold.rows" "$scratch/third_uncommitted.rows"
seq_one history_later_hold third_uncommitted
start_waiter /catalog/strict/settle prep3
wait_blocked 'same settlement waits behind actual COMMIT winner'
release_waiter 200
jq -e '.decision=="COMMITTED" and .receipt.totalSen==1150' "$scratch/waiter-response" >/dev/null
cp "$scratch/waiter-response" "$scratch/history3"
snapshot third_committed
cmp "$scratch/third_uncommitted.seq" "$scratch/third_committed.seq"
oracle 3 3750
[[ $(sql -c 'SELECT opening_float_sen+(SELECT sum(total_sen) FROM public.payments) FROM public.shifts') == 23750 ]]
echo 'Three immutable synthetic postings RM13+RM13+RM11.50, float RM200, arithmetic RM237.50; no drawer authority'

# Actual historical read after natural original quote expiry and later active hold.
wait_quote "$(uuid 23)" 0
quote_json 26 rice quote4
jq '.items=[{productId:"rice",quantity:2,modifiers:["egg"]}]' "$scratch/quote4" >"$scratch/quote4-ordered"
post 200 /catalog/strict/quote quote4-ordered
cp "$scratch/response" "$scratch/q4"
prepare_json 35 q4 1500 prep4
post 200 /catalog/strict/prepare prep4
snapshot later
# Actual selected internal lock waits behind same-total repricing. Owner
# changes only this disposable fixture; frozen output may not be rebound.
start_owner_holder "UPDATE public.menu_items SET price_sen=550 WHERE id='rice'; UPDATE public.modifiers SET price_sen=100 WHERE id='egg'" COMMIT
start_waiter /catalog/strict/settle prep4
wait_blocked 'new settle actually blocked by selected product/menu repricing'
release_waiter 409
jq -e '.code=="QUOTE_CHANGED"' "$scratch/waiter-response" >/dev/null
snapshot repriced
rows_only later repriced 'public.menu_items,public.modifiers'
cmp "$scratch/later.seq" "$scratch/repriced.seq"
post 200 /catalog/strict/lookup prep4
jq -e '.decision=="PREPARED" and .hold and (.syntheticAttemptEligible|not)' "$scratch/response" >/dev/null
for pair in 'prep1 history1' 'prep2 history2' 'prep3 history3'; do
  read -r body history <<< "$pair"
  for op in prepare lookup settle; do post 200 "/catalog/strict/$op" "$body"; cmp "$scratch/$history" "$scratch/response"; done
done
snapshot repriced_history
unchanged repriced repriced_history
oracle 3 3750
request 200 client pos.bakaris-synthetic.test /health/ready -
[[ $(sql -c 'SELECT count(*) FROM strict_post.active_claims') == 1 ]]
stop_api
echo 'B2b FULL PASS: real synthetic atomic posting/replay/races, current menu mismatch held, historical expiry preserved; LIVE HOLD'
