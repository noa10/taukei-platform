#!/usr/bin/env bash
set -euo pipefail
# Stage A strict profile read-only qualification; no financial mutations.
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
scratch=$(mktemp -d /tmp/bakaris-strict-profile.XXXXXXXX)
alert_id=
source tests/drill-cleanup.sh
trap 'failed_stop=1; printf "Strict Stage A fixture failed at line %s\n" "$LINENO" >&2' ERR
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

# Full rows and sequence state across both schemas; no actual rows in logs.
snapshot(){
  psql -XAt -v ON_ERROR_STOP=1 <<'SQL' >"$scratch/$1.rows"
SELECT format('SELECT %L,count(*),md5(coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text),''[]''::jsonb)::text) FROM %I.%I t',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','strict_catalog') AND c.relkind='r' ORDER BY n.nspname,c.relname
\gexec
SQL
  psql -XAt -v ON_ERROR_STOP=1 <<'SQL' >"$scratch/$1.seq"
SELECT format('SELECT %L,last_value,is_called FROM %I.%I',n.nspname||'.'||c.relname,n.nspname,c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname IN ('public','strict_catalog') AND c.relkind='S' ORDER BY n.nspname,c.relname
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

# Inverse mismatch: old profile cannot open a strict-marked database.
start_api wrong-off.log
request 503 client pos.bakaris-synthetic.test /health/ready -
request 404 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
stop_api
start_api strict.log TAUKEI_STRICT_CATALOG=enabled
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
# Independently enumerate the actual runtime SECURITY DEFINER grant set.
# Every other SECURITY DEFINER (including raw legacy helpers) must be denied.
runtime_functions=$(psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT n.nspname||'.'||p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND p.prosecdef AND has_function_privilege(p.oid,'EXECUTE') ORDER BY 1")
[[ $runtime_functions == $'public.api_authorize_bearer\npublic.api_installation_ready\npublic.strict_catalog_command\npublic.strict_catalog_ready\npublic.synthetic_site_ready' ]]
printf 'Exact runtime SECURITY DEFINER grant set (five):\n%s\n' "$runtime_functions"

# SQL allowlist is independently fail-closed and raw legacy helpers denied.
sql_must_deny(){
  local statement=$1 match=$2
  if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "$statement" >"$scratch/refusal.out" 2>"$scratch/refusal.err"; then
    echo "Unexpected direct runtime call success" >&2; exit 1
  fi
  grep -q "$match" "$scratch/refusal.err"
}
for op in opening quote prepare settle practice count witness release reconcile enroll; do
  sql_must_deny "SELECT public.strict_catalog_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','$op','{}'::jsonb)" STAFF_FORBIDDEN
done
sql_must_deny "SELECT public.practice_cash('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','opening-scope','{}'::jsonb)" 'permission denied'
sql_must_deny "SELECT public.station_command('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',1,'$pin','catalog','{}'::jsonb)" 'permission denied'
sql_must_deny "SELECT public.api_create_sale_scoped(NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL)" 'permission denied'
sql_must_deny "SELECT public.api_cash_intent(NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL)" 'permission denied'
sql_must_deny 'SELECT * FROM strict_catalog.actor_devices' 'permission denied'
snapshot refusals
unchanged baseline refusals

# Prove readiness does not acquire row locks: a real uncommitted row update
# conflicts with scope auth but the health read must complete BEFORE release.
cat >"$scratch/hold.sql" <<SQL
BEGIN;
UPDATE station_devices SET revoked=true WHERE site_id='bakaris-synthetic' AND fingerprint='$pin';
\! touch "$scratch/held"
\! while [ ! -f "$scratch/release" ]; do sleep .05; done
ROLLBACK;
SQL
start_child drill psql -X -v ON_ERROR_STOP=1 -f "$scratch/hold.sql" >"$scratch/hold.log" 2>&1
for _ in {1..100}; do [[ -f $scratch/held ]] && break; sleep .05; done
[[ -f $scratch/held ]]
request 200 client pos.bakaris-synthetic.test /health/ready -
touch "$scratch/release"
finish_child "$drill"; drill=
echo 'Readiness completed while current mapped station device row was locked by another transaction'
snapshot health_locked
unchanged baseline health_locked

# Device revocation denies current mapped actor without a global outage.
psql -Xq -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true WHERE fingerprint='$manager_pin'"
snapshot revoked
request 403 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
request 200 client pos.bakaris-synthetic.test /health/ready -
snapshot revoked_refused
unchanged revoked revoked_refused
psql -Xq -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE fingerprint='$manager_pin'"
snapshot restored
unchanged baseline restored

# Trusted fixture administrator may tamper with metadata; every selected
# tamper must fail readiness. Restore precisely after each negative case.
poison(){
  psql -Xq -v ON_ERROR_STOP=1 -c "$1"
  request 503 client pos.bakaris-synthetic.test /health/ready -
  request 503 client pos.bakaris-synthetic.test /catalog/strict/scope cashier
  psql -Xq -v ON_ERROR_STOP=1 -c "$2"
  request 200 client pos.bakaris-synthetic.test /health/ready -
}
poison "GRANT EXECUTE ON FUNCTION public.practice_cash(text,text,text,integer,text,text,jsonb) TO taukei_app" \
       "REVOKE ALL ON FUNCTION public.practice_cash(text,text,text,integer,text,text,jsonb) FROM taukei_app"
poison "GRANT EXECUTE ON FUNCTION public.strict_catalog_command(text,text,text,integer,text,text,jsonb) TO PUBLIC" \
       "REVOKE ALL ON FUNCTION public.strict_catalog_command(text,text,text,integer,text,text,jsonb) FROM PUBLIC"
poison 'GRANT USAGE ON SCHEMA strict_catalog TO taukei_app' 'REVOKE ALL ON SCHEMA strict_catalog FROM taukei_app'
poison 'ALTER TABLE strict_catalog.actor_devices DISABLE TRIGGER actor_devices_immutable' \
       'ALTER TABLE strict_catalog.actor_devices ENABLE TRIGGER actor_devices_immutable'
poison 'ALTER TABLE strict_catalog.actor_devices ALTER COLUMN role DROP NOT NULL' \
       'ALTER TABLE strict_catalog.actor_devices ALTER COLUMN role SET NOT NULL'
poison 'ALTER FUNCTION strict_catalog.freeze_mapping() SET search_path=public' \
       'ALTER FUNCTION strict_catalog.freeze_mapping() SET search_path=pg_catalog'
snapshot poison_restored
unchanged baseline poison_restored
if psql -X -v ON_ERROR_STOP=1 -c "UPDATE strict_catalog.actor_devices SET role=role" >"$scratch/freeze.out" 2>"$scratch/freeze.err"; then
  echo 'Frozen mapping unexpectedly mutable' >&2; exit 1
fi
grep -q IMMUTABLE_STRICT_MAPPING "$scratch/freeze.err"
snapshot frozen
unchanged baseline frozen
stop_api

# Exact certificate pin set mismatch refuses readiness despite valid TLS.
start_api pin-mismatch.log TAUKEI_STRICT_CATALOG=enabled TAUKEI_MTLS_PINS="$pin,$manager_pin,$other_pin"
request 503 client pos.bakaris-synthetic.test /health/ready -
stop_api
snapshot final
unchanged baseline final

# Rotation is an intentional administrator mutation, not a strict operation.
# All other rows and every sequence must remain identical; stale bearer
# cannot see scope and a current bearer on the frozen peer is read-only.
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
start_api rotated.log TAUKEI_STRICT_CATALOG=enabled
request 401 manager pos.bakaris-synthetic.test /catalog/strict/scope manager
node --input-type=module - "$next_version" >"$scratch/current-manager" <<'JS'
import {token} from './scripts/token.mjs';
console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'bakaris-synthetic','manager-bakaris-synthetic',Number(process.argv[2])));
JS
request 200 manager pos.bakaris-synthetic.test /catalog/strict/scope current-manager
jq -e --argjson version "$next_version" --arg pin "$manager_pin" '.sessionVersion==$version and .deviceFingerprint==$pin and .role=="manager"' "$scratch/response" >/dev/null
snapshot current_scope
unchanged rotated current_scope
stop_api
echo 'Rotation rejected stale bearer; only intended manager version changed, exact current frozen-device scope recovered without writes'
echo 'STRICT CATALOG STAGE A READ-ONLY PROFILE PASS; every financial authority and worker remains disabled'
