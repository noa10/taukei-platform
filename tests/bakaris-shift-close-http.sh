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

psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO staff(id,display_name,role) VALUES ('clerk-bakaris-synthetic','Cashier','cashier');
INSERT INTO outlet_memberships VALUES ('clerk-bakaris-synthetic','outlet-bakaris-synthetic','cashier',true);
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id) VALUES ('close-http','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic');
SQL
printf '%s\n' '{"eventId":"11111111-1111-1111-1111-111111111111","countedSen":100}' >"$scratch/count.json"
request 201 client pos.bakaris-synthetic.test /synthetic/shifts/close-http/close auth -X POST --json "$scratch/count.json"
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.state,"balanced");a.equal(v.expectedSen,100)' "$scratch/response"
request 201 client pos.bakaris-synthetic.test /synthetic/shifts/close-http/close auth -X POST --json "$scratch/count.json"
printf '%s\n' '{"eventId":"11111111-1111-1111-1111-111111111111","countedSen":101}' >"$scratch/count.json"
request 409 client pos.bakaris-synthetic.test /synthetic/shifts/close-http/close auth -X POST --json "$scratch/count.json"
request 200 client pos.bakaris-synthetic.test /health/ready auth
export WORKER_HEARTBEAT="$scratch/worker.heartbeat"
start_child worker node apps/api/dist/worker.js >"$scratch/worker.log" 2>&1
for _ in {1..50}; do
  [[ -f $WORKER_HEARTBEAT ]] && break
  kill -0 "$worker" 2>/dev/null || { printf 'Worker failed readiness\n' >&2; exit 1; }
  sleep .1
done
[[ -f $WORKER_HEARTBEAT ]]
psql -Xq -v ON_ERROR_STOP=1 -c "INSERT INTO installations(installation_id,merchant_id,outlet_id,allowed_host,active) VALUES ('extra','merchant-bakaris-synthetic','outlet-bakaris-synthetic','extra.example.org',false)" >/dev/null
request 503 client pos.bakaris-synthetic.test /health/ready auth
psql -Xq -v ON_ERROR_STOP=1 -c "ALTER TABLE installations DISABLE TRIGGER immutable_site; DELETE FROM installations WHERE installation_id='extra'; ALTER TABLE installations ENABLE TRIGGER immutable_site" >/dev/null
request 200 client pos.bakaris-synthetic.test /health/ready auth
psql -Xq -v ON_ERROR_STOP=1 -c "ALTER TABLE cash_intents DISABLE TRIGGER synthetic_intent_guard" >/dev/null
request 503 client pos.bakaris-synthetic.test /health/ready auth
printf '%s\n' 'Synthetic HTTP close and readiness checks passed.'
