#!/usr/bin/env bash
set -euo pipefail
# B2a fresh sibling: opening, quote, prepare and one unresolved claim. No sales or cash acceptance.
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
case "$mode" in full|retired-before|retired-after|prepare-expiry|b1-marker) ;; *) exit 2 ;; esac
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
[[ -f apps/api/dist/main.js ]]
scratch=$(mktemp -d /tmp/bakaris-strict-b2a.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'failed_stop=1; printf "Strict pre-settlement B2a fixture failed at line %s\n" "$LINENO" >&2' ERR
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
INSERT INTO product_modifiers VALUES ('rice','egg');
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
start_api missing-b1.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_SETTLEMENT=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
sql(){ psql -XAt -v ON_ERROR_STOP=1 "$@"; }
# Full row fingerprints and actual cache/last_value/is_called for all sequences.
snapshot(){
  sql <<'SQL' >"$scratch/$1.rows"
SELECT format('SELECT %L,count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),''[]''::jsonb)::text) FROM %I.%I t',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle') AND c.relkind='r' ORDER BY n.nspname,c.relname
\gexec
SQL
  sql <<'SQL' >"$scratch/$1.seq"
SELECT format('SELECT %L,%s,last_value,is_called FROM %I.%I',n.nspname||'.'||c.relname,s.seqcache,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_sequence s ON s.seqrelid=c.oid
WHERE n.nspname IN ('public','strict_catalog','strict_cash','strict_prepare','strict_settle') ORDER BY n.nspname,c.relname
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
# A retired key alone is durable legacy state. Separate private fixtures
# prove both rejected cutover and post-marker readiness; never delete/reopen
# the tombstone (the whole disposable cluster stops at each mode's end).
if [[ $mode == retired-before ]]; then
  snapshot before_retirement
  sql -c "INSERT INTO public.retired_idempotency_keys(idempotency_key) VALUES ('00000000-0000-0000-0000-000000000021')" >/dev/null
  snapshot retired
  changed_only before_retirement retired 'public.retired_idempotency_keys'
  [[ $(sql -c 'SELECT public.strict_cash_ready() IS NOT NULL') == t ]]
  if psql -Xq -v ON_ERROR_STOP=1 -f tests/bakaris-strict-settlement-authority.sql >"$scratch/cutover.out" 2>"$scratch/cutover.err"; then
    echo 'Unexpected B1 cutover with retired legacy key' >&2; exit 1
  fi
  grep -q 'Expected clean enrolled B0 sibling fixture without B1' "$scratch/cutover.err"
  [[ $(sql -c "SELECT to_regnamespace('strict_settle') IS NULL AND to_regprocedure('public.strict_settle_command(text,text,text,integer,text,bigint,text,jsonb)') IS NULL") == t ]]
  [[ $(sql -c 'SELECT count(*) FROM public.retired_idempotency_keys') == 1 ]]
  start_api retired-before.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_SETTLEMENT=enabled
  request 503 client pos.bakaris-synthetic.test /health/ready -
  jq -n --arg pin "$pin" '{intentId:"00000000-0000-0000-0000-000000000012",shiftId:"strict-open",openingSen:20000,expectedScope:{installationId:"bakaris-synthetic",outletId:"outlet-bakaris-synthetic",staffId:"clerk-bakaris-synthetic",sessionVersion:1,deviceFingerprint:$pin}}' >"$scratch/attempt"
  request 503 client pos.bakaris-synthetic.test /catalog/opening cashier -X POST --json "$scratch/attempt"
  snapshot cutover_refused
  unchanged retired cutover_refused
  stop_api
  echo 'RETIRED BEFORE B2a PASS: cutover refused, marker/command absent, tombstone retained and no permit possible'
  exit 0
fi
if [[ $mode == b1-marker ]]; then
  # Independent fresh B0 fixture installs the original untouched B1 overlay.
  # Test even a populated B1 marker/hold: no conversion, schema or row change.
  psql -Xq -v ON_ERROR_STOP=1 -f tests/bakaris-strict-prepare-authority.sql
  export TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_PREPARE=enabled
  start_api populated-b1.log
  request 200 client pos.bakaris-synthetic.test /health/ready -
  request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
  jq 'del(.schemaVersion,.openingEvidenceEligible)' "$scratch/response" >"$scratch/scope"
  jq -n --slurpfile sc "$scratch/scope" '{intentId:"00000000-0000-0000-0000-000000000012",shiftId:"strict-open",openingSen:20000,expectedScope:$sc[0]}' >"$scratch/b1-open"
  request 200 client pos.bakaris-synthetic.test /catalog/opening cashier -X POST --json "$scratch/b1-open"
  jq -n --slurpfile sc "$scratch/scope" '{requestId:"00000000-0000-0000-0000-000000000023",shiftId:"strict-open",items:[{productId:"rice",quantity:1,modifiers:[]}],expectedScope:$sc[0]}' >"$scratch/b1-quote"
  request 200 client pos.bakaris-synthetic.test /catalog/strict/quote cashier -X POST --json "$scratch/b1-quote"
  cp "$scratch/response" "$scratch/b1-quote-result"
  jq -n --slurpfile q "$scratch/b1-quote-result" --slurpfile sc "$scratch/scope" '{intentId:"00000000-0000-0000-0000-000000000032",requestId:$q[0].requestId,shiftId:$q[0].shiftId,quoteFingerprint:$q[0].quoteFingerprint,totalSen:$q[0].totalSen,tenderedSen:1000,changeSen:(1000-$q[0].totalSen),expectedScope:$sc[0]}' >"$scratch/b1-prepare"
  request 200 client pos.bakaris-synthetic.test /catalog/strict/prepare cashier -X POST --json "$scratch/b1-prepare"
  cp "$scratch/response" "$scratch/b1-history"
  [[ $(sql -c 'SELECT count(*) FROM strict_prepare.intents') == 1 ]]
  snapshot b1_held
  stop_api
  unset TAUKEI_STRICT_CATALOG_PREPARE
  if psql -Xq -v ON_ERROR_STOP=1 -f tests/bakaris-strict-settlement-authority.sql >"$scratch/b1-cutover.out" 2>"$scratch/b1-cutover.err"; then
    echo 'Unexpected B2a overlay onto B1 fixture' >&2; exit 1
  fi
  grep -q 'Expected clean enrolled B0 sibling fixture without B1' "$scratch/b1-cutover.err"
  [[ $(sql -c "SELECT to_regnamespace('strict_settle') IS NULL") == t ]]
  start_api b1-wrong-b2a.log TAUKEI_STRICT_CATALOG_SETTLEMENT=enabled
  request 503 client pos.bakaris-synthetic.test /health/ready -
  request 503 client pos.bakaris-synthetic.test /catalog/strict/lookup cashier -X POST --json "$scratch/b1-prepare"
  stop_api
  export TAUKEI_STRICT_CATALOG_PREPARE=enabled
  start_api b1-preserved.log
  request 200 client pos.bakaris-synthetic.test /health/ready -
  request 200 client pos.bakaris-synthetic.test /catalog/strict/lookup cashier -X POST --json "$scratch/b1-prepare"
  cmp "$scratch/b1-history" "$scratch/response"
  snapshot b1_unchanged
  unchanged b1_held b1_unchanged
  stop_api
  echo 'B1 POPULATED SIBLING REFUSAL PASS: original marker/constraint/intent/history intact, no B2a creation'
  exit 0
fi
psql -Xq -v ON_ERROR_STOP=1 -f tests/bakaris-strict-settlement-authority.sql
printf 'Observed B2a sibling fixture contract SHA256: %s\n' "$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT strict_settle.contract_digest()')"
psql -XAt -v ON_ERROR_STOP=1 -c "SELECT n.nspname||'.'||p.proname,encode(sha256(convert_to(p.prosrc,'UTF8')),'hex') FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE (n.nspname='public' AND p.proname IN ('strict_settle_ready','strict_settle_command')) OR (n.nspname='strict_settle' AND p.proname='contract_digest') ORDER BY 1"
snapshot clean
cat "$scratch/clean.seq"
# No configuration fallback to prior APIs on the B2a marker.
start_api no-strict.log
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
start_api a-again.log TAUKEI_STRICT_CATALOG=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
start_api b0-again.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
start_api wrong-b1.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_PREPARE=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
export TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_STRICT_CATALOG_SETTLEMENT=enabled
start_api b2a.log
request 200 client pos.bakaris-synthetic.test /health/ready -
request 200 client pos.bakaris-synthetic.test /catalog/opening/scope cashier
jq 'del(.schemaVersion,.openingEvidenceEligible)' "$scratch/response" >"$scratch/scope"
if [[ $mode == retired-after ]]; then
  [[ $(sql -c 'SELECT public.strict_settle_ready() IS NOT NULL') == t ]]
  sql -c "INSERT INTO public.retired_idempotency_keys(idempotency_key) VALUES ('00000000-0000-0000-0000-000000000021')" >/dev/null
  snapshot retired
  changed_only clean retired 'public.retired_idempotency_keys'
  [[ $(sql -c 'SELECT public.strict_settle_ready() IS NULL AND strict_settle.valid_state() IS FALSE') == t ]]
  request 503 client pos.bakaris-synthetic.test /health/ready -
  request 503 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
  jq -n --slurpfile scope "$scratch/scope" '{intentId:"00000000-0000-0000-0000-000000000012",shiftId:"strict-open",openingSen:20000,expectedScope:$scope[0]}' >"$scratch/attempt"
  request 503 client pos.bakaris-synthetic.test /catalog/opening cashier -X POST --json "$scratch/attempt"
  # Actual runtime connection independently refuses the command even if the
  # guarded HTTP readiness check is bypassed in this trusted private fixture.
  exp=$(sql -c 'SELECT floor(extract(epoch FROM clock_timestamp()))::bigint+600')
  if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v body="$(cat "$scratch/attempt")" -v pin="$pin" -v exp="$exp" <<'SQL' >"$scratch/raw.out" 2>"$scratch/raw.err"
SELECT public.strict_settle_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,:'pin',:'exp'::bigint,'opening',:'body'::jsonb);
SQL
  then echo 'Unexpected direct B1 command with retired legacy key' >&2; exit 1; fi
  grep -q 'STAFF_FORBIDDEN' "$scratch/raw.err"
  [[ $(sql -c 'SELECT count(*) FROM strict_settle.permits') == 0 ]]
  [[ $(sql -c 'SELECT count(*) FROM public.retired_idempotency_keys') == 1 ]]
  snapshot readiness_refused
  unchanged retired readiness_refused
  stop_api
  echo 'RETIRED AFTER B2a PASS: readiness503, HTTP/direct refusal, zero permit, tombstone retained'
  exit 0
fi
request 200 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
jq -e '.role=="cashier"' "$scratch/response" >/dev/null
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
request 200 witness pos.bakaris-synthetic.test /catalog/strict/scope auth
request 403 manager pos.bakaris-synthetic.test /catalog/opening/scope manager
request 403 other pos.bakaris-synthetic.test /catalog/strict/scope cashier
request 403 manager pos.bakaris-synthetic.test /catalog/strict/scope cashier
request 421 client wrong.example.org /catalog/strict/scope cashier
request 400 client pos.bakaris-synthetic.test '/catalog/strict/scope?exp=9999999999' cashier
request 200 client pos.bakaris-synthetic.test /catalog cashier
runtime_functions=$(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT n.nspname||'.'||p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND p.prosecdef AND has_function_privilege(p.oid,'EXECUTE') ORDER BY 1")
[[ $runtime_functions == $'public.api_authorize_bearer\npublic.api_installation_ready\npublic.strict_settle_command\npublic.strict_settle_ready\npublic.synthetic_site_ready' ]]
printf 'Exact runtime definer grants:\n%s\n' "$runtime_functions"
sql_must_deny(){
  local statement=$1 match=$2
  if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "$statement" >"$scratch/refusal.out" 2>"$scratch/refusal.err"; then
    echo "Unexpected direct runtime call success" >&2; exit 1
  fi
  grep -q "$match" "$scratch/refusal.err"
}
for sig in 'public.strict_catalog_ready()' 'public.strict_cash_ready()'; do sql_must_deny "SELECT $sig" 'permission denied'; done
sql_must_deny "SELECT public.practice_cash('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','opening-scope','{}'::jsonb)" 'permission denied'
sql_must_deny "SELECT public.station_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','catalog','{}'::jsonb)" 'permission denied'
sql_must_deny "SELECT * FROM strict_settle.intents" 'permission denied'
sql_must_deny "DELETE FROM strict_settle.active_claims" 'permission denied'
[[ $(sql -c "SELECT to_regnamespace('strict_prepare') IS NULL AND to_regclass('strict_settle.ledger') IS NULL") == t ]]
sql_must_deny "UPDATE public.shifts SET opening_float_sen=0" 'permission denied'
for invalid_exp in NULL 0 -1 1 9007199254740992; do
  sql_must_deny "SELECT public.strict_settle_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$invalid_exp,'scope','{}'::jsonb)" INVALID_SESSION
done
sql_must_deny "SELECT public.strict_settle_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',9007199254740991,'prepare','null'::jsonb)" STAFF_FORBIDDEN
for op in settle practice count witness release open recover; do
  sql_must_deny "SELECT public.strict_settle_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',9007199254740991,'$op','{}'::jsonb)" STAFF_FORBIDDEN
done
printf '{}' >"$scratch/noop"
for path in /catalog/open /catalog/quote /catalog/recover /catalog/practice /catalog/receipt /catalog/reconcile /catalog/enroll /catalog/menu /catalog/price /catalog/dispatch /catalog/consume /catalog/inspection /catalog/strict/settle /catalog/strict/no-cash/propose /catalog/strict/no-cash/witness /catalog/strict/drawer/count /catalog/strict/drawer/release /sales /auth/session /synthetic/shifts/nonexistent/close /cash/drawer/nonexistent; do
  request 404 client pos.bakaris-synthetic.test "$path" cashier -X POST --json "$scratch/noop"
done
snapshot denies
unchanged clean denies
# Actual deferred-trigger COMMIT under runtime role, incomplete permit
# injected by the fixture owner without altering triggers or pins.
scope=$(cat "$scratch/scope")
if sql -v scope="$scope" <<'SQL' >"$scratch/incomplete.out" 2>"$scratch/incomplete.err"
BEGIN;
INSERT INTO strict_settle.permits VALUES(pg_current_xact_id(),'bakaris-synthetic','OPEN',:'scope'::jsonb,'merchant-bakaris-synthetic',
 jsonb_build_object('expectedScope',:'scope'::jsonb,'intentId','00000000-0000-0000-0000-000000000001','shiftId','incomplete','openingSen',20000),
 extract(epoch FROM clock_timestamp())::bigint+600,NULL);
SET LOCAL ROLE taukei_app;
COMMIT;
SQL
then echo 'Incomplete permit unexpectedly committed' >&2; exit 1; fi
grep -q 'STRICT_SETTLE_INTEGRITY' "$scratch/incomplete.err"
snapshot incomplete_rolled_back
unchanged clean incomplete_rolled_back
echo 'Actual runtime COMMIT rejected incomplete permit with integrity error'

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
    // Response headers can only arrive after DatabaseService COMMIT. No body readback.
    res.destroy();req.destroy();process.stdout.write('dropped');return;
  }
  const chunks=[];res.on('data',d=>chunks.push(d));res.on('end',()=>{
    writeFileSync(dir+'/waiter-response',Buffer.concat(chunks));process.stdout.write(String(res.statusCode));
  });
 });
req.on('error',e=>{console.error(e.code||e.message);process.exitCode=1});
req.setTimeout(30000,()=>req.destroy(new Error('strict waiter timeout')));
req.end(body);
JS
wait_blocked(){
  local label=$1 n blocked=0
  for _ in {1..120}; do
    n=$(sql -c "SELECT count(*) FROM pg_stat_activity w WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_settle_command%' AND w.wait_event_type='Lock' AND EXISTS (SELECT FROM pg_stat_activity b WHERE b.application_name='b2a-holder' AND b.pid=ANY(pg_blocking_pids(w.pid)))")
    if [[ $n == 1 ]]; then blocked=1; break; fi
    sleep .05
  done
  [[ $blocked == 1 ]] || { echo "Missing actual API blocker: $label" >&2; exit 1; }
  echo "Actual pg_blocking_pids RPC waiter: $label"
}
start_runtime_holder(){
  local op=$1 body=$2 end=$3 expiry
  rm -f "$scratch/held" "$scratch/release"
  expiry=$(sql -c 'SELECT floor(extract(epoch FROM clock_timestamp()))::bigint+600')
  cat >"$scratch/holder.sql" <<SQL
BEGIN;
SELECT public.strict_settle_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$expiry,:'op',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
$end;
SQL
  start_child drill env PGAPPNAME=b2a-holder psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -v op="$op" -v body="$(cat "$scratch/$body")" -f "$scratch/holder.sql" >"$scratch/holder.log" 2>&1
  for _ in {1..100}; do [[ -f $scratch/held ]] && break; sleep .05; done
  [[ -f $scratch/held ]] || { cat "$scratch/holder.log" >&2; exit 1; }
}
start_gate_holder(){
  rm -f "$scratch/held" "$scratch/release"
  cat >"$scratch/gate.sql" <<SQL
BEGIN;
SELECT pg_advisory_xact_lock(hashtextextended('strict-settle-v2:bakaris-synthetic:outlet-bakaris-synthetic',0));
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
ROLLBACK;
SQL
  start_child drill env PGAPPNAME=b2a-holder psql -XAt -v ON_ERROR_STOP=1 -f "$scratch/gate.sql" >"$scratch/holder.log" 2>&1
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
# Fresh fixture for the two distinct expiry boundaries of the FIRST
# PREPARE. No current hold and no prior prepare ever committed here.
if [[ $mode == prepare-expiry ]]; then
  opening_json 12 strict-open open
  post 200 /catalog/opening open
  snapshot opened
  changed_only clean opened 'public.practice_opening_intents,public.shifts,strict_settle.identities,strict_settle.openings,strict_settle.permits,strict_settle.terminals'
  quote_json 23 rice quote
  jq '.items=[{productId:"rice",quantity:2,modifiers:["egg"]},{productId:"rival",quantity:1,modifiers:[]}]' "$scratch/quote" >"$scratch/ordered-quote"
  post 200 /catalog/strict/quote ordered-quote
  cp "$scratch/response" "$scratch/quote-result"
  jq -e '.totalSen==1800 and .quoteStatus=="valid" and .hold==false' "$scratch/response" >/dev/null
  # Preissue a distinct valid quote before any unresolved hold. It is used
  # to prove the actual DB primary key rejects a competing correct claim,
  # independently of the dispatcher gate.
  quote_json 24 rival second-quote
  post 200 /catalog/strict/quote second-quote
  cp "$scratch/response" "$scratch/second-quote-result"
  snapshot quoted
  changed_only opened quoted 'public.station_quotes,strict_settle.identities,strict_settle.permits,strict_settle.quotes,strict_settle.terminals'
  jq -n --arg id "$(uuid 32)" --slurpfile q "$scratch/quote-result" --slurpfile scope "$scratch/scope"    '{intentId:$id,requestId:$q[0].requestId,shiftId:$q[0].shiftId,quoteFingerprint:$q[0].quoteFingerprint,totalSen:$q[0].totalSen,tenderedSen:2000,changeSen:200,expectedScope:$scope[0]}' >"$scratch/prepare"
  [[ $(sql -c 'SELECT count(*) FROM strict_settle.intents') == 0 && $(sql -c 'SELECT count(*) FROM strict_settle.active_claims') == 0 ]]
  # Independent owner-only malformed-state probes. Construct the exact valid
  # immutable intent + registry using the frozen quote, without changing any
  # guard/pin. One attempt injects a mismatched actual NEW claim; another
  # creates a complete PREPARE terminal but deliberately omits the claim.
  # Neither can persist; in the latter case enforcement is real runtime COMMIT.
  cat >"$scratch/claim-prefix.sql" <<'SQL'
BEGIN;
INSERT INTO strict_settle.permits
 SELECT pg_current_xact_id(),q.site_id,'PREPARE',q.scope,q.merchant_id,:'body'::jsonb,:'exp'::bigint,q.expires_at
 FROM strict_settle.quotes q WHERE q.request_id=(:'body'::jsonb->>'requestId')::uuid;
INSERT INTO strict_settle.identities
 SELECT q.site_id,:'body'::jsonb->>'intentId',:'body'::jsonb->>'intentId','PREPARE_INTENT',pg_current_xact_id()
 FROM strict_settle.quotes q WHERE q.request_id=(:'body'::jsonb->>'requestId')::uuid;
INSERT INTO strict_settle.intents
 SELECT q.site_id,(:'body'::jsonb->>'intentId')::uuid,q.request_id,pg_current_xact_id(),q.scope->>'outletId',
 q.scope,q.merchant_id,q.shift_id,q.fingerprint,q.total_sen,(:'body'::jsonb->>'tenderedSen')::int,
 (:'body'::jsonb->>'changeSen')::int,strict_settle.basket_for(q.cart),strict_settle.lines_for(q.snapshot),
 strict_settle.helper_digest(q.request_id,strict_settle.basket_for(q.cart),(:'body'::jsonb->>'tenderedSen')::int),clock_timestamp()
 FROM strict_settle.quotes q WHERE q.request_id=(:'body'::jsonb->>'requestId')::uuid;
SQL
  exp=$(sql -c 'SELECT floor(extract(epoch FROM clock_timestamp()))::bigint+600')
  cat "$scratch/claim-prefix.sql" >"$scratch/wrong-claim.sql"
  cat >>"$scratch/wrong-claim.sql" <<'SQL'
INSERT INTO strict_settle.active_claims
 SELECT site_id,outlet_id,intent_id,'00000000-0000-0000-0000-000000000099'::uuid,tx
 FROM strict_settle.intents WHERE tx=pg_current_xact_id();
COMMIT;
SQL
  if sql -v body="$(cat "$scratch/prepare")" -v exp="$exp" -f "$scratch/wrong-claim.sql" >"$scratch/wrong-claim.out" 2>"$scratch/wrong-claim.err"; then
    echo 'Unexpected mismatched actual NEW claim success' >&2; exit 1
  fi
  grep -q 'STRICT_SETTLE_INTEGRITY' "$scratch/wrong-claim.err"
  snapshot wrong_claim
  unchanged quoted wrong_claim
  cat "$scratch/claim-prefix.sql" >"$scratch/missing-claim.sql"
  cat >>"$scratch/missing-claim.sql" <<'SQL'
INSERT INTO strict_settle.terminals VALUES(pg_current_xact_id(),clock_timestamp());
SELECT 'EXACT_INTENT_AND_TERMINAL_WITH_NO_CLAIM', (SELECT count(*) FROM strict_settle.intents WHERE tx=pg_current_xact_id()),
 (SELECT count(*) FROM strict_settle.terminals WHERE tx=pg_current_xact_id()),
 (SELECT count(*) FROM strict_settle.active_claims WHERE tx=pg_current_xact_id());
SET LOCAL ROLE taukei_app;
COMMIT;
SQL
  if sql -v body="$(cat "$scratch/prepare")" -v exp="$exp" -f "$scratch/missing-claim.sql" >"$scratch/missing-claim.out" 2>"$scratch/missing-claim.err"; then
    echo 'Unexpected completed prepared terminal without claim' >&2; exit 1
  fi
  grep -qx 'EXACT_INTENT_AND_TERMINAL_WITH_NO_CLAIM|1|1|0' "$scratch/missing-claim.out"
  grep -q 'STRICT_SETTLE_INTEGRITY' "$scratch/missing-claim.err"
  if grep -q 'permission denied' "$scratch/missing-claim.err"; then exit 1; fi
  snapshot missing_claim
  unchanged quoted missing_claim
  echo 'Actual NEW claim mismatch denied; complete PREPARED + terminal without active claim failed real runtime COMMIT integrity, exact rollback'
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
  wait_real_expiry(){
    local expiry=$1 crossed=0
    for _ in {1..450}; do
      if [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())>=$expiry") == t ]]; then crossed=1; break; fi
      sleep .05
    done
    [[ $crossed == 1 ]]
  }
  # Actual API request with current short-lived signed bearer waits at the
  # stable gate before it can create any PREPARE permit. No clock override.
  start_gate_holder
  mint_short first-prepare-short
  exp=$(cat "$scratch/first-prepare-short-exp")
  start_waiter /catalog/strict/prepare prepare first-prepare-short
  wait_blocked 'first mTLS PREPARE genuinely blocked before signed expiry'
  [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())<$exp") == t ]]
  snapshot still_blocked
  unchanged quoted still_blocked
  wait_real_expiry "$exp"
  release_waiter 401
  jq -e '.code=="INVALID_SESSION"' "$scratch/waiter-response" >/dev/null
  snapshot first_refused
  unchanged quoted first_refused
  [[ $(sql -c 'SELECT count(*) FROM strict_settle.intents') == 0 && $(sql -c 'SELECT count(*) FROM strict_settle.active_claims') == 0 ]]
  echo 'FIRST mTLS PREPARE expired behind actual gate; HTTP401 INVALID_SESSION and no state change'

  # Exercise the *complete* PREPARE transaction's deferred COMMIT guard.
  # Obtain the expiry from the unchanged real AuthService and its verified
  # identity-keyed carrier on the private DB. Passing it positionally to SQL
  # is the explicitly trusted runtime fixture boundary, not a client claim.
  mint_short commit-short
  exp=$(node --input-type=module - "$scratch" <<'JS'
import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';const require=createRequire(import.meta.url);
const {loadConfig}=require('./apps/api/dist/config.js');
const {DatabaseService}=require('./apps/api/dist/database.service.js');
const {AuthService,verifiedBearerExpiry}=require('./apps/api/dist/auth.service.js');
const dir=process.argv[2],auth=readFileSync(dir+'/commit-short','utf8').trim().slice('Authorization: '.length);
const cfg=loadConfig(),db=new DatabaseService(cfg);
try {
  const principal=await new AuthService(cfg,db).authenticate({authorization:auth,host:'pos.bakaris-synthetic.test',method:'POST'},'bearer');
  assert.equal(principal.staffId,'clerk-bakaris-synthetic');assert.equal(principal.sessionVersion,1);
  const expiry=verifiedBearerExpiry(principal);
  assert.equal(expiry,Number(readFileSync(dir+'/commit-short-exp','utf8')));
  assert.ok(Number.isSafeInteger(expiry)&&Date.now()/1000<expiry);
  process.stdout.write(String(expiry));
} finally { await db.onModuleDestroy(); }
JS
)
  [[ $exp =~ ^[0-9]+$ && $(sql -c "SELECT extract(epoch FROM clock_timestamp())<$exp") == t ]]
  rm -f "$scratch/held" "$scratch/release"
  cat >"$scratch/expiry-commit.sql" <<SQL
BEGIN;
SELECT current_user;
SELECT public.strict_settle_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$exp,'prepare',:'body'::jsonb);
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
COMMIT;
SQL
  # Parent checks the actual psql status and specific error, not just a
  # successful wrapper or a permission error. Exit 3 is ON_ERROR_STOP.
  start_child drill env PGAPPNAME=b2a-expiring-commit bash -c '
    set +e
    psql "$1" -XAt -v ON_ERROR_STOP=1 -v body="$2" -f "$3" >"$4" 2>"$5"
    rc=$?
    printf "%s
" "$rc" >"$6"
    [[ $rc == 3 ]]
  ' bash "$DATABASE_URL" "$(cat "$scratch/prepare")" "$scratch/expiry-commit.sql"     "$scratch/commit.out" "$scratch/commit.err" "$scratch/commit.status"
  for _ in {1..120}; do [[ -f $scratch/held ]] && break; sleep .05; done
  [[ -f $scratch/held ]] || { cat "$scratch/commit.err" >&2; exit 1; }
  grep -qx 'taukei_app' "$scratch/commit.out"
  grep '^{' "$scratch/commit.out" | jq -e '.decision=="PREPARED" and .totalSen==1800 and .tenderedSen==2000 and .changeSen==200 and .cashAcceptanceAvailable==false and .settlementAvailable==false' >/dev/null
  [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())<$exp") == t ]]
  [[ $(sql -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='b2a-expiring-commit' AND usename='taukei_app' AND state='idle in transaction' AND query LIKE '%strict_settle_command%'") == 1 ]]
  snapshot uncommitted
  unchanged quoted uncommitted
  echo 'Complete runtime PREPARE returned expected decision before actual signed expiry; transaction still uncommitted'
  wait_real_expiry "$exp"
  touch "$scratch/release"
  finish_child "$drill"; drill=
  [[ $(cat "$scratch/commit.status") == 3 ]]
  grep -q 'ERROR:  INVALID_SESSION' "$scratch/commit.err"
  if grep -Eq 'STRICT_SETTLE_INTEGRITY|permission denied' "$scratch/commit.err"; then
    echo 'Incorrect deferred COMMIT failure reason' >&2; exit 1
  fi
  snapshot commit_rolled_back
  unchanged quoted commit_rolled_back
  [[ $(sql -c 'SELECT count(*) FROM strict_settle.intents') == 0 && $(sql -c 'SELECT count(*) FROM strict_settle.active_claims') == 0 ]]
  echo 'Complete PREPARE real runtime COMMIT rejected INVALID_SESSION after verified expiry; all rows and sequence state rolled back'

  # Control: same exact current valid first request commits through real TLS.
  # Deliberately drop the first successful body, then exact lookup/replay.
  node "$scratch/waiter.mjs" "$scratch" "$port" /catalog/strict/prepare prepare cashier drop >"$scratch/first-valid-lost"
  [[ $(cat "$scratch/first-valid-lost") == dropped ]]
  snapshot prepared
  changed_only quoted prepared 'strict_settle.active_claims,strict_settle.identities,strict_settle.intents,strict_settle.permits,strict_settle.terminals'
  [[ $(sql -c 'SELECT count(*) FROM strict_settle.intents') == 1 && $(sql -c 'SELECT count(*) FROM strict_settle.active_claims') == 1 ]]
  [[ $(sql -c "SELECT total_sen||'|'||tendered_sen||'|'||change_sen FROM strict_settle.intents") == '1800|2000|200' ]]
  post 200 /catalog/strict/lookup prepare
  cp "$scratch/response" "$scratch/first-valid-result"
  jq -e '.decision=="PREPARED" and .hold and .cashAcceptanceAvailable==false and .settlementAvailable==false' "$scratch/response" >/dev/null
  post 200 /catalog/strict/prepare prepare
  cmp "$scratch/first-valid-result" "$scratch/response"
  post 404 /catalog/strict/settle prepare
  post 404 /catalog/practice prepare
  request 200 client pos.bakaris-synthetic.test /health/ready -
  snapshot replayed
  unchanged prepared replayed
  # Even an internally consistent competing permit, intent and actual NEW
  # claim cannot duplicate the outlet's unresolved primary key in B2a.
  jq -n --arg id "$(uuid 33)" --slurpfile q "$scratch/second-quote-result" --slurpfile scope "$scratch/scope" \
   '{intentId:$id,requestId:$q[0].requestId,shiftId:$q[0].shiftId,quoteFingerprint:$q[0].quoteFingerprint,totalSen:$q[0].totalSen,tenderedSen:1000,changeSen:(1000-$q[0].totalSen),expectedScope:$scope[0]}' >"$scratch/competing-claim"
  exp=$(sql -c 'SELECT floor(extract(epoch FROM clock_timestamp()))::bigint+600')
  cat "$scratch/claim-prefix.sql" >"$scratch/duplicate-claim.sql"
  cat >>"$scratch/duplicate-claim.sql" <<'SQL'
INSERT INTO strict_settle.active_claims
 SELECT site_id,outlet_id,intent_id,request_id,tx FROM strict_settle.intents WHERE tx=pg_current_xact_id();
COMMIT;
SQL
  if sql -v body="$(cat "$scratch/competing-claim")" -v exp="$exp" -f "$scratch/duplicate-claim.sql" >"$scratch/duplicate-claim.out" 2>"$scratch/duplicate-claim.err"; then
    echo 'Unexpected second unresolved claim for same outlet' >&2; exit 1
  fi
  grep -q 'duplicate key value violates unique constraint "active_claims_pkey"' "$scratch/duplicate-claim.err"
  snapshot duplicate_claim_refused
  unchanged prepared duplicate_claim_refused
  echo 'Actual outlet primary key rejected a second otherwise matching unresolved claim; exact rollback'
  [[ $(sql -c 'SELECT strict_settle.valid_state() AND (SELECT count(*) FROM strict_settle.permits)=4') == t ]]
  cmp "$scratch/clean.seq" "$scratch/replayed.seq"
  shasum -a256 "$scratch/clean.seq" "$scratch/replayed.seq"
  stop_api
  echo 'B2a FIRST PREPARE EXPIRY PASS: mTLS first refusal, real complete runtime COMMIT refusal, actual valid first prepare/lost reply/readback once'
  exit 0
fi
# Genuine competing typed opening decision: fence commits first; late open
# conflicts; failed opener readback exact terminal evidence, no shift.
opening_json 11 "$(uuid 15)" fence
start_runtime_holder opening-reconcile fence COMMIT
start_waiter /catalog/opening fence
wait_blocked 'fence COMMIT -> opening refusal'
release_waiter 409
snapshot fenced
changed_only clean fenced 'public.practice_opening_intents,strict_settle.identities,strict_settle.openings,strict_settle.permits,strict_settle.terminals'
post 200 /catalog/opening/lookup fence
jq -e '.decision=="FENCED_NO_OPENING" and .cashAcceptanceAvailable==false and .settlementAvailable==false' "$scratch/response" >/dev/null
post 409 /catalog/opening fence
post 200 /catalog/opening/reconcile fence
snapshot fence_replay
unchanged fenced fence_replay
# Opening first rolls back; competing fence is the only committed decision.
opening_json 13 strict-aborted abort
start_runtime_holder opening abort ROLLBACK
start_waiter /catalog/opening/reconcile abort
wait_blocked 'opening ROLLBACK -> fence commits'
release_waiter 200
jq -e '.decision=="FENCED_NO_OPENING"' "$scratch/waiter-response" >/dev/null
snapshot aborted
changed_only fenced aborted 'public.practice_opening_intents,strict_settle.identities,strict_settle.openings,strict_settle.permits,strict_settle.terminals'
# Opening first COMMIT wins, late reconciliation may not fence or open twice.
opening_json 12 strict-open open
start_runtime_holder opening open COMMIT
start_waiter /catalog/opening/reconcile open
wait_blocked 'opening COMMIT -> committed historical reconciliation'
release_waiter 200
jq -e '.decision=="COMMITTED" and .status=="open" and .openingSen==20000 and .cashAcceptanceAvailable==false and .settlementAvailable==false' "$scratch/waiter-response" >/dev/null
snapshot opened
changed_only aborted opened 'public.practice_opening_intents,public.shifts,strict_settle.identities,strict_settle.openings,strict_settle.permits,strict_settle.terminals'
post 200 /catalog/opening open
cp "$scratch/response" "$scratch/open-result"
post 200 /catalog/opening/reconcile open
cmp "$scratch/open-result" "$scratch/response"
post 200 /catalog/opening/lookup open
cmp "$scratch/open-result" "$scratch/response"
request 200 client pos.bakaris-synthetic.test /catalog cashier
request 200 client pos.bakaris-synthetic.test /health/ready -
opening_json 14 competing-open competing
post 409 /catalog/opening competing
post 409 /catalog/opening/reconcile competing
jq '.openingSen=19999' "$scratch/open" >"$scratch/changed-open"
post 409 /catalog/opening changed-open
jq '.shiftId="STRICT-OPEN"' "$scratch/open" >"$scratch/alias-open"
post 409 /catalog/opening alias-open
snapshot open_replay
unchanged opened open_replay
# Same-request quote actual COMMIT + waiter exact replay. First quote will
# expire before the later sibling, allowing distinct no-hold expiry proof.
quote_json 21 rice quote-old
start_runtime_holder quote quote-old COMMIT
start_waiter /catalog/strict/quote quote-old
wait_blocked 'quote COMMIT -> exact replay'
release_waiter 200
cp "$scratch/waiter-response" "$scratch/quote-old-result"
jq -e '.totalSen==500 and .quoteStatus=="valid" and .cashAcceptanceAvailable==false and .settlementAvailable==false' "$scratch/quote-old-result" >/dev/null
snapshot quoted
changed_only opened quoted 'public.station_quotes,strict_settle.identities,strict_settle.permits,strict_settle.quotes,strict_settle.terminals'
post 200 /catalog/strict/quote quote-old
cmp "$scratch/response" "$scratch/quote-old-result"
# Actual first quote response dropped on headers, verify exact replay (third
# quote; the first still supplies the natural expiration case).
quote_json 22 rival quote-dropped
node "$scratch/waiter.mjs" "$scratch" "$port" /catalog/strict/quote quote-dropped cashier drop >"$scratch/drop-status"
[[ $(cat "$scratch/drop-status") == dropped ]]
snapshot dropped
changed_only quoted dropped 'public.station_quotes,strict_settle.identities,strict_settle.permits,strict_settle.quotes,strict_settle.terminals'
post 200 /catalog/strict/quote quote-dropped
cp "$scratch/response" "$scratch/quote-dropped-result"
[[ $(jq -r .quoteFingerprint "$scratch/quote-old-result") != $(jq -r .quoteFingerprint "$scratch/quote-dropped-result") ]]
jq -e '.totalSen==500 and .items[0].id=="rival"' "$scratch/response" >/dev/null
# Equal amount different cart on same request and cross opening ID refuse.
jq '.items[0].productId="rival"' "$scratch/quote-old" >"$scratch/changed-cart"
post 409 /catalog/strict/quote changed-cart
jq --arg v "$(uuid 12)" '.requestId=$v' "$scratch/quote-old" >"$scratch/cross-opening"
post 409 /catalog/strict/quote cross-opening
jq --arg v "$(uuid 15)" '.requestId=$v' "$scratch/quote-old" >"$scratch/cross-fenced-shift"
post 409 /catalog/strict/quote cross-fenced-shift
jq '.expectedScope.deviceFingerprint=("AA:"*31+"AA")' "$scratch/quote-old" >"$scratch/foreign"
post 403 /catalog/strict/quote foreign
jq '.items[0].quantity=0' "$scratch/quote-old" >"$scratch/malformed"
post 400 /catalog/strict/quote malformed
snapshot quote_replays
unchanged dropped quote_replays

# Actual signed token expires while typed mutation waits behind the stable
# gate, BEFORE it can acquire auth or create a permit.
quote_json 24 rice quote-expiry
start_gate_holder
node --input-type=module - "$scratch" <<'JS'
import {createHmac} from 'node:crypto';import {writeFileSync} from 'node:fs';
const dir=process.argv[2],now=Math.floor(Date.now()/1000),exp=now+12;
const b=v=>Buffer.from(JSON.stringify(v)).toString('base64url');
const d=b({alg:'HS256',typ:'JWT'})+'.'+b({sub:'clerk-bakaris-synthetic',iss:'taukei-local-auth',aud:'taukei-api',sv:1,iat:now,exp,inst:'bakaris-synthetic'});
writeFileSync(dir+'/short','Authorization: Bearer '+d+'.'+createHmac('sha256',process.env.AUTH_JWT_SECRET).update(d).digest('base64url'));
writeFileSync(dir+'/short-exp',String(exp));
JS
exp=$(cat "$scratch/short-exp")
start_waiter /catalog/strict/quote quote-expiry short
wait_blocked 'new quote blocked before actual signed expiry'
[[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())<$exp") == t ]]
for _ in {1..350}; do [[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())>=$exp") == t ]] && break; sleep .05; done
[[ $(sql -c "SELECT extract(epoch FROM clock_timestamp())>=$exp") == t ]]
release_waiter 401
jq -e '.code=="INVALID_SESSION"' "$scratch/waiter-response" >/dev/null
snapshot expiry_token
unchanged dropped expiry_token

# Revocation-first while an actual SQL waiter is at the outlet gate.
start_gate_holder
start_waiter /catalog/strict/quote quote-expiry
wait_blocked 'new quote blocked before device revocation'
sql -c "UPDATE station_devices SET revoked=true WHERE fingerprint='$pin'" >/dev/null
snapshot revoked
changed_only dropped revoked 'public.station_devices'
release_waiter 403
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot revoked_refused
unchanged revoked revoked_refused
sql -c "UPDATE station_devices SET revoked=false WHERE fingerprint='$pin'" >/dev/null
snapshot restored_device
unchanged dropped restored_device
echo 'Actual mutation waiter expiry and revoke-first denials retained all business state'
# Operation-first authorization: a real new quote holds the mapped device row
# while a separately named administrator waiter attempts revocation.
quote_json 26 rice quote-ordered
jq '.items=[{productId:"rice",quantity:2,modifiers:["egg"]},{productId:"rival",quantity:1,modifiers:[]}]' "$scratch/quote-ordered" >"$scratch/ordered-body"
start_runtime_holder quote ordered-body COMMIT
start_child listener env PGAPPNAME=b2a-revoker psql -XAt -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true WHERE fingerprint='$pin'" >"$scratch/revoker.log" 2>&1
blocked=0
for _ in {1..120}; do
  if [[ $(sql -c "SELECT count(*) FROM pg_stat_activity w WHERE w.application_name='b2a-revoker' AND w.wait_event_type='Lock' AND EXISTS (SELECT FROM pg_stat_activity b WHERE b.application_name='b2a-holder' AND b.pid=ANY(pg_blocking_pids(w.pid)))") == 1 ]]; then blocked=1; break; fi
  sleep .05
done
[[ $blocked == 1 ]]
echo 'Actual pg_blocking_pids administrator revocation waiter; quote operation first'
touch "$scratch/release"; finish_child "$drill"; drill=
finish_child "$listener"; listener=
snapshot ordered_revoked
changed_only dropped ordered_revoked 'public.station_devices,public.station_quotes,strict_settle.identities,strict_settle.permits,strict_settle.quotes,strict_settle.terminals'
request 403 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot ordered_revoked_refused
unchanged ordered_revoked ordered_revoked_refused
sql -c "UPDATE station_devices SET revoked=false WHERE fingerprint='$pin'" >/dev/null
snapshot ordered
changed_only dropped ordered 'public.station_quotes,strict_settle.identities,strict_settle.permits,strict_settle.quotes,strict_settle.terminals'
post 200 /catalog/strict/quote ordered-body
jq -e '.totalSen==1800 and .items[0].id=="rice" and .items[0].quantity==2 and .items[0].modifiers[0].id=="egg" and .items[0].lineSen==1300 and .items[1].id=="rival" and .items[1].lineSen==500' "$scratch/response" >/dev/null
jq '.items|=reverse' "$scratch/ordered-body" >"$scratch/reordered"
post 409 /catalog/strict/quote reordered
jq '.items[0].modifiers=[]' "$scratch/ordered-body" >"$scratch/remodified"
post 409 /catalog/strict/quote remodified
snapshot ordered_replay
unchanged ordered ordered_replay
# Give later quote at least 60 seconds of real lifetime after older quote's expiry.
# No clock override, no alteration of the immutable quote timestamps.
old_exp=$(jq -r .expiresAt "$scratch/quote-old-result")
for _ in {1..150}; do
  [[ $(sql -v e="$old_exp" <<'SQL'
SELECT clock_timestamp() >= :'e'::timestamptz - interval '4 minutes';
SQL
) == t ]] && break
  sleep 1
done
[[ $(sql -v e="$old_exp" <<'SQL'
SELECT clock_timestamp() >= :'e'::timestamptz - interval '4 minutes';
SQL
) == t ]]
quote_json 23 rival quote-new
# Holder generates a quote then ROLLBACK; actual same-request waiter creates
# the sole final immutable quote with a real fresh server timestamp.
start_runtime_holder quote quote-new ROLLBACK
start_waiter /catalog/strict/quote quote-new
wait_blocked 'quote ROLLBACK -> sole fresh quote commits'
release_waiter 200
cp "$scratch/waiter-response" "$scratch/quote-new-result"
snapshot quote_new
changed_only ordered quote_new 'public.station_quotes,strict_settle.identities,strict_settle.permits,strict_settle.quotes,strict_settle.terminals'
prepare_json(){
  jq -n --arg id "$(uuid "$1")" --slurpfile q "$scratch/$2-result" --slurpfile scope "$scratch/scope"    '{intentId:$id,requestId:$q[0].requestId,shiftId:$q[0].shiftId,quoteFingerprint:$q[0].quoteFingerprint,totalSen:$q[0].totalSen,tenderedSen:1000,changeSen:(1000-$q[0].totalSen),expectedScope:$scope[0]}' >"$scratch/$3"
}
prepare_json 31 quote-old prepare-expired
prepare_json 32 quote-new prepare
prepare_json 33 quote-new alternate-prepare
# Swapped sibling digest, altered tender/change, and cross-kind IDs.
jq --arg hash "$(jq -r .quoteFingerprint "$scratch/quote-old-result")" '.quoteFingerprint=$hash' "$scratch/prepare" >"$scratch/swapped"
post 409 /catalog/strict/prepare swapped
jq '.totalSen=501 | .changeSen=499' "$scratch/prepare" >"$scratch/wrong-total"
post 409 /catalog/strict/prepare wrong-total
jq '.changeSen=499' "$scratch/prepare" >"$scratch/bad-change"
post 400 /catalog/strict/prepare bad-change
jq --arg id "$(uuid 11)" '.intentId=$id' "$scratch/prepare" >"$scratch/cross-fence"
post 409 /catalog/strict/prepare cross-fence
jq --arg id "$(uuid 21)" '.intentId=$id' "$scratch/prepare" >"$scratch/cross-quote"
post 409 /catalog/strict/prepare cross-quote
post 409 /catalog/strict/lookup prepare
snapshot no_prepare
unchanged quote_new no_prepare
# Pure readiness while unrelated control row locked.
start_gate_holder
request 200 client pos.bakaris-synthetic.test /health/ready -
touch "$scratch/release"; finish_child "$drill"; drill=
# Wait for actual expiry of first quote with NO prepare/hold yet.
wait_quote_expiry(){
 local instant=$1
 local crossed=0
 for _ in {1..320}; do
  if [[ $(sql -v e="$instant" <<'SQL'
SELECT clock_timestamp()>=:'e'::timestamptz;
SQL
) == t ]]; then crossed=1; break; fi
  sleep 1
 done
 [[ $crossed == 1 ]]
}
wait_quote_expiry "$old_exp"
[[ $(sql -c 'SELECT count(*) FROM strict_settle.intents') == 0 && $(sql -c 'SELECT count(*) FROM strict_settle.active_claims') == 0 ]]
post 409 /catalog/strict/prepare prepare-expired
jq -e '.code=="QUOTE_CHANGED"' "$scratch/response" >/dev/null
post 200 /catalog/strict/quote quote-old
jq -e '.quoteStatus=="expired" and .shiftStatus=="open" and .hold==false and .settlementAvailable==false and .cashAcceptanceAvailable==false' "$scratch/response" >/dev/null
snapshot expired_unprepared
unchanged no_prepare expired_unprepared
echo 'Natural five-minute unprepared quote expiry refused without existing hold'
# Actual prepared transaction rolls back, waiter lookup sees no evidence and
# no irreversible absence claim; then fresh prepare wins versus live competitor.
start_runtime_holder prepare prepare ROLLBACK
start_waiter /catalog/strict/lookup prepare
wait_blocked 'prepare ROLLBACK -> lookup incomplete'
release_waiter 409
snapshot rolled_prepare
unchanged no_prepare rolled_prepare
start_runtime_holder prepare prepare COMMIT
start_waiter /catalog/strict/prepare alternate-prepare
wait_blocked 'prepare COMMIT -> competing prepare refused'
release_waiter 409
snapshot prepared
changed_only no_prepare prepared 'strict_settle.active_claims,strict_settle.identities,strict_settle.intents,strict_settle.permits,strict_settle.terminals'
post 200 /catalog/strict/lookup prepare
cp "$scratch/response" "$scratch/prepared-result"
jq -e '.decision=="PREPARED" and .totalSen==500 and .tenderedSen==1000 and .changeSen==500 and .hold and .cashAcceptanceAvailable==false and .settlementAvailable==false' "$scratch/response" >/dev/null
post 200 /catalog/strict/prepare prepare
cmp "$scratch/prepared-result" "$scratch/response"
# The new prepare committed in the runtime holder. Separately discard a
# genuine HTTP exact-replay response before the body, then cold lookup.
node "$scratch/waiter.mjs" "$scratch" "$port" /catalog/strict/prepare prepare cashier drop >"$scratch/drop-prepare"
[[ $(cat "$scratch/drop-prepare") == dropped ]]
post 200 /catalog/strict/lookup prepare
cmp "$scratch/prepared-result" "$scratch/response"
# First caller is not permitted to switch both the valid sibling ID/digest or
# the tender amount under the immutable prepared intent.
jq --arg id "$(uuid 22)" --arg hash "$(jq -r .quoteFingerprint "$scratch/quote-dropped-result")" '.requestId=$id | .quoteFingerprint=$hash' "$scratch/prepare" >"$scratch/sibling"
post 409 /catalog/strict/prepare sibling
jq '.tenderedSen=1500 | .changeSen=1000' "$scratch/prepare" >"$scratch/altered-tender"
post 409 /catalog/strict/prepare altered-tender
post 409 /catalog/strict/prepare alternate-prepare
quote_json 25 rice held-quote
post 409 /catalog/strict/quote held-quote
post 409 /catalog/opening competing
post 404 /catalog/strict/settle prepare
post 404 /catalog/practice prepare
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot replayed
unchanged prepared replayed
if sql -c 'DELETE FROM strict_settle.active_claims' >"$scratch/claim-delete.out" 2>"$scratch/claim-delete.err"; then
  echo 'Unexpected B2a claim release by direct deletion' >&2; exit 1
fi
grep -q 'IMMUTABLE_STRICT_MAPPING' "$scratch/claim-delete.err"
snapshot no_release
unchanged prepared no_release
new_exp=$(jq -r .expiresAt "$scratch/quote-new-result")
wait_quote_expiry "$new_exp"
post 200 /catalog/strict/lookup prepare
jq -e '.decision=="PREPARED" and .quoteStatus=="expired" and .shiftStatus=="open" and .hold and .cashAcceptanceAvailable==false and .settlementAvailable==false' "$scratch/response" >/dev/null
jq -S 'del(.quoteStatus)' "$scratch/response" >"$scratch/expired-immutable"
jq -S 'del(.quoteStatus)' "$scratch/prepared-result" >"$scratch/prior-immutable"
cmp "$scratch/expired-immutable" "$scratch/prior-immutable"
post 200 /catalog/strict/prepare prepare
post 409 /catalog/strict/quote held-quote
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot expired_held
unchanged prepared expired_held
echo 'Natural prepared quote expiry: immutable PREPARED remains held/readable, readiness 200 and no cash/settlement permission'

# Poison actual grants, private constraints, prior metadata and public guards.
poison(){
 sql -c "$1" >/dev/null
 request 503 client pos.bakaris-synthetic.test /health/ready -
 request 503 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
 sql -c "$2" >/dev/null
 request 200 client pos.bakaris-synthetic.test /health/ready -
}
poison 'GRANT EXECUTE ON FUNCTION public.strict_cash_ready() TO taukei_app' 'REVOKE ALL ON FUNCTION public.strict_cash_ready() FROM taukei_app'
poison 'GRANT EXECUTE ON FUNCTION public.strict_settle_ready() TO PUBLIC' 'REVOKE ALL ON FUNCTION public.strict_settle_ready() FROM PUBLIC'
poison 'ALTER TABLE public.station_quotes ADD COLUMN b1_poison text' 'ALTER TABLE public.station_quotes DROP COLUMN b1_poison'
poison 'GRANT SELECT ON public.shifts TO PUBLIC' 'REVOKE SELECT ON public.shifts FROM PUBLIC'
poison 'ALTER TABLE public.station_quotes DISABLE TRIGGER strict_settle_insert' 'ALTER TABLE public.station_quotes ENABLE TRIGGER strict_settle_insert'
poison 'ALTER TABLE strict_settle.active_claims DISABLE TRIGGER strict_settle_insert' 'ALTER TABLE strict_settle.active_claims ENABLE TRIGGER strict_settle_insert'
poison 'ALTER TABLE strict_settle.intents DISABLE TRIGGER strict_settle_commit' 'ALTER TABLE strict_settle.intents ENABLE TRIGGER strict_settle_commit'
poison 'ALTER TABLE strict_settle.marker ALTER COLUMN stage DROP NOT NULL' 'ALTER TABLE strict_settle.marker ALTER COLUMN stage SET NOT NULL'
poison 'GRANT USAGE ON SCHEMA strict_cash TO taukei_app' 'REVOKE ALL ON SCHEMA strict_cash FROM taukei_app'
snapshot poison_restored
unchanged prepared poison_restored
# Rotation-first on actual blocked readback; no rebind under new version.
start_gate_holder
start_waiter /catalog/strict/lookup prepare
wait_blocked 'lookup blocked before staff rotation'
sql -c "UPDATE staff SET session_version=2 WHERE id='clerk-bakaris-synthetic'" >/dev/null
snapshot rotated
changed_only prepared rotated 'public.staff'
release_waiter 401
node --input-type=module >"$scratch/current-cashier" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','clerk-bakaris-synthetic',2));
JS
request 200 client pos.bakaris-synthetic.test /catalog/opening/scope current-cashier
request 403 client pos.bakaris-synthetic.test /catalog/strict/lookup current-cashier -X POST --json "$scratch/prepare"
jq '.expectedScope.sessionVersion=2' "$scratch/prepare" >"$scratch/rebound"
request 409 client pos.bakaris-synthetic.test /catalog/strict/lookup current-cashier -X POST --json "$scratch/rebound"
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot rotated_refused
unchanged rotated rotated_refused
# Independent final oracle: exact relational counts, authoritative quote details,
# no financial mutations and seq CACHE=1 equality since initial state.
[[ $(sql -c 'SELECT count(*) FROM public.shifts') == 1 ]]
[[ $(sql -c 'SELECT sum(opening_float_sen) FROM public.shifts') == 20000 ]]
[[ $(sql -c "SELECT count(*) FROM public.practice_opening_intents WHERE decision='FENCED_NO_OPENING'") == 2 ]]
[[ $(sql -c 'SELECT count(*) FROM public.station_quotes') == 4 ]]
[[ $(sql -c 'SELECT count(*) FROM strict_settle.intents') == 1 && $(sql -c 'SELECT count(*) FROM strict_settle.active_claims') == 1 ]]
[[ $(sql -c 'SELECT count(*) FROM strict_settle.permits') == 8 ]]
[[ $(sql -c 'SELECT strict_settle.valid_state()') == t ]]
[[ $(sql -c "SELECT total_sen||'|'||tendered_sen||'|'||change_sen FROM strict_settle.intents") == '500|1000|500' ]]
cmp "$scratch/clean.seq" "$scratch/rotated_refused.seq"
shasum -a 256 "$scratch/clean.rows" "$scratch/rotated_refused.rows" "$scratch/clean.seq" "$scratch/rotated_refused.seq"
stop_api
echo 'STRICT B2a SIBLING PASS: typed opening / authoritative quote / immutable prepare + exact unresolved claim only; no acceptance or settlement'
