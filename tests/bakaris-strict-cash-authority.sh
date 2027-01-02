#!/usr/bin/env bash
set -euo pipefail
# B0 read-only verified-expiry qualification; no financial mutations.
# Isolated private Unix socket, fresh loopback HTTPS, no external gateway.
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
scratch=$(mktemp -d /tmp/bakaris-strict-b0.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'failed_stop=1; printf "Strict cash B0 fixture failed at line %s\n" "$LINENO" >&2' ERR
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
INSERT INTO menu_items VALUES ('rice','Rice',500,true);
INSERT INTO outlet_products VALUES ('outlet-bakaris-synthetic','rice');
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
# Full rows and sequence state across both schemas; no actual rows in logs.
snapshot(){
  psql -XAt -v ON_ERROR_STOP=1 <<'SQL' >"$scratch/$1.rows"
SELECT format('SELECT %L,count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),''[]''::jsonb)::text) FROM %I.%I t',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','strict_catalog','strict_cash') AND c.relkind='r' ORDER BY n.nspname,c.relname
\gexec
SQL
  psql -XAt -v ON_ERROR_STOP=1 <<'SQL' >"$scratch/$1.seq"
SELECT format('SELECT %L,last_value,is_called FROM %I.%I',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','strict_catalog','strict_cash') AND c.relkind='S' ORDER BY n.nspname,c.relname
\gexec
SQL
}
unchanged(){
  cmp "$scratch/$1.rows" "$scratch/$2.rows"
  cmp "$scratch/$1.seq" "$scratch/$2.seq"
  printf 'All public+strict state retained: %s -> %s; rows=%s sequences=%s\n' "$1" "$2" "$(wc -l <"$scratch/$1.rows" | tr -d ' ')" "$(wc -l <"$scratch/$1.seq" | tr -d ' ')"
  shasum -a 256 "$scratch/$1.rows" "$scratch/$1.seq"
}
snapshot baseline
# An ordinary or Stage A profile must refuse the B0 overlay.
start_api old-off.log
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
start_api old-a.log TAUKEI_STRICT_CATALOG=enabled
request 503 client pos.bakaris-synthetic.test /health/ready -
request 503 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
stop_api
start_api strict-b0.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled
request 200 client pos.bakaris-synthetic.test /health/ready -
for role in cashier manager auth; do
  case "$role" in cashier) cert=client; expected_role=cashier; actor=clerk-bakaris-synthetic; bound_pin=$pin ;;
    manager) cert=manager; expected_role=manager; actor=manager-bakaris-synthetic; bound_pin=$manager_pin ;;
    auth) cert=witness; expected_role=owner; actor=owner-bakaris-synthetic; bound_pin=$witness_pin ;;
  esac
  actor_version=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='$actor'")
  request 200 "$cert" pos.bakaris-synthetic.test /catalog/strict/scope "$role"
  jq -e --arg actor "$actor" --arg pin "$bound_pin" --arg role "$expected_role" --argjson version "$actor_version" \
    '.=={schemaVersion:1,installationId:"bakaris-synthetic",outletId:"outlet-bakaris-synthetic",staffId:$actor,sessionVersion:$version,deviceFingerprint:$pin,role:$role}' "$scratch/response" >/dev/null
  request 200 "$cert" pos.bakaris-synthetic.test /catalog "$role"
  jq -e '.installationId=="bakaris-synthetic" and .outletId=="outlet-bakaris-synthetic" and .products[0].id=="rice"' "$scratch/response" >/dev/null
done
request 403 client pos.bakaris-synthetic.test /catalog/strict/scope manager
request 403 manager pos.bakaris-synthetic.test /catalog/strict/scope auth
request 403 witness pos.bakaris-synthetic.test /catalog/strict/scope cashier
request 403 other pos.bakaris-synthetic.test /catalog/strict/scope cashier
request 421 client wrong.example.org /catalog/strict/scope cashier
request 401 client pos.bakaris-synthetic.test /catalog/strict/scope wrong-auth
request rejected - pos.bakaris-synthetic.test /catalog/strict/scope cashier

# No route registration, not a simulated or stubbed implementation.
printf '{}' >"$scratch/noop.json"
for path in /catalog/open /catalog/opening /catalog/opening/lookup /catalog/opening/reconcile \
  /catalog/quote /catalog/recover /catalog/practice /catalog/receipt /catalog/reconcile /catalog/enroll /catalog/menu /catalog/price \
  /catalog/dispatch /catalog/consume /catalog/inspection /catalog/strict/quote /catalog/strict/prepare /catalog/strict/settle \
  /catalog/strict/lookup /catalog/strict/no-cash/propose /catalog/strict/no-cash/witness \
  /catalog/strict/drawer/read /catalog/strict/drawer/count /catalog/strict/drawer/propose /catalog/strict/drawer/witness \
  /cash/drawer/nonexistent /sales /auth/session /synthetic/shifts/nonexistent/close /kitchen/tickets/nonexistent/advance; do
  request 404 client pos.bakaris-synthetic.test "$path" cashier -X POST --json "$scratch/noop.json"
done
for path in /catalog/opening/scope /cash/drawer/nonexistent /auth/identity /kitchen/tickets /reports/sales /checkouts/nonexistent; do
  request 404 witness pos.bakaris-synthetic.test "$path" auth
done
# Do not accept an expiry from the HTTP caller, regardless of value.
request 400 client pos.bakaris-synthetic.test '/catalog/strict/scope?exp=9999999999' cashier

runtime_functions=$(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT n.nspname||'.'||p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND p.prosecdef AND has_function_privilege(p.oid,'EXECUTE') ORDER BY 1")
[[ $runtime_functions == $'public.api_authorize_bearer\npublic.api_installation_ready\npublic.strict_cash_command\npublic.strict_cash_ready\npublic.synthetic_site_ready' ]]
printf 'Exact runtime SECURITY DEFINER grant set (five):\n%s\n' "$runtime_functions"
sql_must_deny(){
  local statement=$1 match=$2
  if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "$statement" >"$scratch/refusal.out" 2>"$scratch/refusal.err"; then
    echo "Unexpected direct runtime call success" >&2; exit 1
  fi
  grep -q "$match" "$scratch/refusal.err"
}
for invalid_exp in NULL 0 -1 1 9007199254740992; do
  sql_must_deny "SELECT public.strict_cash_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',$invalid_exp,'scope','{}'::jsonb)" INVALID_SESSION
done
for op in opening quote prepare settle practice count witness release; do
  sql_must_deny "SELECT public.strict_cash_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin',9007199254740991,'$op','{}'::jsonb)" STAFF_FORBIDDEN
done
sql_must_deny "SELECT public.strict_catalog_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','scope','{}'::jsonb)" 'permission denied'
sql_must_deny "SELECT public.strict_catalog_ready()" 'permission denied'
sql_must_deny "SELECT public.practice_cash('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','opening-scope','{}'::jsonb)" 'permission denied'
sql_must_deny "SELECT public.station_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','catalog','{}'::jsonb)" 'permission denied'
sql_must_deny 'SELECT * FROM strict_cash.marker' 'permission denied'
snapshot refused
unchanged baseline refused

# Readiness is pure MVCC: it must complete with a mapped row locked, before
# an authenticated scope would be able to acquire its normal SHARE lock.
cat >"$scratch/hold.sql" <<SQL
BEGIN;
SELECT fingerprint FROM station_devices WHERE site_id='bakaris-synthetic' AND fingerprint='$manager_pin' FOR UPDATE;
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
ROLLBACK;
SQL
start_child drill env PGAPPNAME=b0-expiry-holder psql -X -v ON_ERROR_STOP=1 -f "$scratch/hold.sql" >"$scratch/hold.log" 2>&1
for _ in {1..100}; do [[ -f $scratch/held ]] && break; sleep .05; done
[[ -f $scratch/held ]]
request 200 client pos.bakaris-synthetic.test /health/ready -
# Mint a genuinely short-lived signed bearer using only the private scratch
# test secret and current real wall clock. Do not modify token policy/clock.
node --input-type=module - "$scratch" <<'JS'
import {createHmac} from 'node:crypto';import {writeFileSync} from 'node:fs';
const dir=process.argv[2],now=Math.floor(Date.now()/1000),exp=now+12;
const b=v=>Buffer.from(JSON.stringify(v)).toString('base64url');
const d=b({alg:'HS256',typ:'JWT'})+'.'+b({sub:'manager-bakaris-synthetic',iss:'taukei-local-auth',aud:'taukei-api',sv:1,iat:now,exp,inst:'bakaris-synthetic'});
writeFileSync(dir+'/short','Authorization: Bearer '+d+'.'+createHmac('sha256',process.env.AUTH_JWT_SECRET).update(d).digest('base64url'));
writeFileSync(dir+'/short-exp',String(exp));
JS
exp=$(cat "$scratch/short-exp")
# Longer bounded actual HTTPS only in this fixture: the normal helper aborts
# at 5s, before the deliberate real-expiry crossing. No auth/header logging.
cat >"$scratch/waiter.mjs" <<'JS'
import {readFileSync,writeFileSync} from 'node:fs';
import https from 'node:https';
const [dir,port]=process.argv.slice(2);
const token=readFileSync(dir+'/short','utf8').trim().slice('Authorization: '.length);
const request=https.request({hostname:'127.0.0.1',servername:'pos.bakaris-synthetic.test',port:Number(port),
  path:'/api/v1/catalog/strict/scope',method:'GET',minVersion:'TLSv1.3',rejectUnauthorized:true,
  ca:readFileSync(dir+'/ca.crt'),cert:readFileSync(dir+'/manager.crt'),key:readFileSync(dir+'/manager.key'),
  headers:{Host:'pos.bakaris-synthetic.test',Authorization:token}},res=>{
    const chunks=[];res.on('data',d=>chunks.push(d));res.on('end',()=>{
      writeFileSync(dir+'/expiry-response',Buffer.concat(chunks));process.stdout.write(String(res.statusCode));
    });
  });
request.on('error',e=>{console.error(e.code||e.message);process.exitCode=1});
request.setTimeout(30000,()=>request.destroy(new Error('expiry request timeout')));
request.end();
JS
start_child listener node "$scratch/waiter.mjs" "$scratch" "$port" >"$scratch/expiry-status"
blocked=0
for _ in {1..100}; do
  n=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity w WHERE w.application_name='taukei-api-bakaris-synthetic' AND w.query LIKE '%strict_cash_command%' AND w.wait_event_type='Lock' AND EXISTS (SELECT FROM pg_stat_activity b WHERE b.application_name='b0-expiry-holder' AND b.pid=ANY(pg_blocking_pids(w.pid)))")
  if [[ $n == 1 ]]; then blocked=1; break; fi
  sleep .05
done
[[ $blocked == 1 && $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT extract(epoch FROM clock_timestamp()) < $exp") == t ]]
echo 'Exact actual API SQL waiter confirmed by pg_blocking_pids before verified JWT expiry'
expired=0
for _ in {1..350}; do
  if [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT extract(epoch FROM clock_timestamp()) >= $exp") == t ]]; then expired=1; break; fi
  sleep .05
done
[[ $expired == 1 ]]
touch "$scratch/release"
finish_child "$drill"; drill=
finish_child "$listener"; listener=
[[ $(cat "$scratch/expiry-status") == 401 ]]
jq -e '.code=="INVALID_SESSION"' "$scratch/expiry-response" >/dev/null
request 401 manager pos.bakaris-synthetic.test /catalog/strict/scope short
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
snapshot actual_expiry
unchanged baseline actual_expiry
echo 'Real verified signed JWT expiry crossed during actual device-row lock wait; after-wait 401, no rows or sequence changes'

# Intentional administrator device revocation, while readiness stays available.
psql -Xq -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true WHERE fingerprint='$manager_pin'"
snapshot revoked
request 403 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot revoked_refused
unchanged revoked revoked_refused
psql -Xq -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE fingerprint='$manager_pin'"
snapshot restored
unchanged baseline restored

poison(){
  psql -Xq -v ON_ERROR_STOP=1 -c "$1"
  request 503 client pos.bakaris-synthetic.test /health/ready -
  request 503 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
  psql -Xq -v ON_ERROR_STOP=1 -c "$2"
  request 200 client pos.bakaris-synthetic.test /health/ready -
}
poison 'GRANT EXECUTE ON FUNCTION public.strict_catalog_command(text,text,text,integer,text,text,jsonb) TO taukei_app' \
  'REVOKE ALL ON FUNCTION public.strict_catalog_command(text,text,text,integer,text,text,jsonb) FROM taukei_app'
poison 'GRANT EXECUTE ON FUNCTION public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb) TO PUBLIC' \
  'REVOKE ALL ON FUNCTION public.strict_cash_command(text,text,text,integer,text,bigint,text,jsonb) FROM PUBLIC'
poison 'GRANT USAGE ON SCHEMA strict_cash TO taukei_app' 'REVOKE ALL ON SCHEMA strict_cash FROM taukei_app'
poison 'ALTER TABLE strict_cash.marker DISABLE TRIGGER marker_immutable' 'ALTER TABLE strict_cash.marker ENABLE TRIGGER marker_immutable'
poison 'ALTER FUNCTION strict_cash.contract_digest() SET search_path=public' \
  'ALTER FUNCTION strict_cash.contract_digest() SET search_path=pg_catalog,public,strict_catalog,strict_cash,pg_temp'
poison 'ALTER FUNCTION strict_catalog.freeze_mapping() SET search_path=public' \
  'ALTER FUNCTION strict_catalog.freeze_mapping() SET search_path=pg_catalog'
poison 'ALTER TABLE strict_cash.marker ALTER COLUMN stage DROP NOT NULL' \
  'ALTER TABLE strict_cash.marker ALTER COLUMN stage SET NOT NULL'
snapshot poison_restored
unchanged baseline poison_restored

stop_api
start_api wrong-pins.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled TAUKEI_MTLS_PINS="$pin,$manager_pin,$other_pin"
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
snapshot final
unchanged baseline final

# Intentional rotation: prove only the exact version changed, then stale bearer
# inaccessible and fresh verified bearer gets current scope without writes.
manager_version=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='manager-bakaris-synthetic'")
staff_other_fields(){
  psql -XAt -v ON_ERROR_STOP=1 -c "SELECT jsonb_agg(CASE WHEN id='manager-bakaris-synthetic' THEN to_jsonb(s)-'session_version' ELSE to_jsonb(s) END ORDER BY id) FROM staff s"
}
staff_before=$(staff_other_fields)
next_version=$((manager_version+1))
psql -Xq -v ON_ERROR_STOP=1 -c "UPDATE staff SET session_version=$next_version WHERE id='manager-bakaris-synthetic'"
snapshot rotated
grep -v '^public.staff|' "$scratch/final.rows" >"$scratch/pre-rotation.other"
grep -v '^public.staff|' "$scratch/rotated.rows" >"$scratch/rotated.other"
cmp "$scratch/pre-rotation.other" "$scratch/rotated.other"
cmp "$scratch/final.seq" "$scratch/rotated.seq"
[[ $(staff_other_fields) == "$staff_before" && $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='manager-bakaris-synthetic'") == "$next_version" ]]
start_api rotated.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_STRICT_CATALOG_CASH=enabled
request 401 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
node --input-type=module - "$next_version" >"$scratch/current-manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',Number(process.argv[2])));
JS
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope current-manager
jq -e --argjson version "$next_version" '.sessionVersion==$version and .role=="manager"' "$scratch/response" >/dev/null
snapshot fresh_scope
unchanged rotated fresh_scope
stop_api
echo 'STRICT CASH B0 READ-ONLY VERIFIED EXPIRY PASS; no mutation authority implemented'
