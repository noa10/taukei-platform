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
request rejected - pos.bakaris-synthetic.test /auth/identity -
request 403 other pos.bakaris-synthetic.test /auth/identity auth
request 421 client wrong.example.org /auth/identity auth
request 401 client pos.bakaris-synthetic.test /auth/identity wrong-auth
request 200 client pos.bakaris-synthetic.test /auth/identity auth
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.staffId,"owner-bakaris-synthetic");a.equal(v.installationId,"bakaris-synthetic");a.equal(v.outletId,"outlet-bakaris-synthetic")' "$scratch/response"
request 200 client pos.bakaris-synthetic.test /kitchen/tickets auth
node -e 'const a=require("node:assert/strict"),v=JSON.parse(require("node:fs").readFileSync(process.argv[1]));a.equal(v.installationId,"bakaris-synthetic");a.equal(v.outletId,"outlet-bakaris-synthetic");a.deepEqual(v.tickets,[])' "$scratch/response"
request 201 client pos.bakaris-synthetic.test /auth/session auth -X POST -D "$scratch/headers"
csrf=$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1])).csrfToken)' "$scratch/response")
cookie=$(tr -d '\r' <"$scratch/headers" | perl -ne 'if (/^set-cookie:\s*([^;]+)/i) {print $1; exit}')
[[ -n $csrf && -n $cookie ]]
: >"$scratch/no-auth"
request 200 client pos.bakaris-synthetic.test /auth/session no-auth -H "Cookie: $cookie"
request 200 client pos.bakaris-synthetic.test /kitchen/tickets no-auth -H "Cookie: $cookie"
request 403 client pos.bakaris-synthetic.test /auth/session no-auth -X DELETE -H "Cookie: $cookie"
request 204 client pos.bakaris-synthetic.test /auth/session no-auth -X DELETE -H "Cookie: $cookie" -H "X-CSRF-Token: $csrf"
request 401 client pos.bakaris-synthetic.test /auth/session no-auth -H "Cookie: $cookie"
printf '%s\n' 'Synthetic HTTPS identity, mTLS, host, kitchen, and session checks passed.'

# Seed a sale only in the disposable cluster. Publication and subsequent kitchen
# mutations must go through the worker and HTTPS, not the SQL stand-in.
order_id=$(psql -XAtq -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
INSERT INTO menu_items VALUES ('rice','Rice',500,true);
INSERT INTO outlet_products VALUES ('outlet-bakaris-synthetic','rice');
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id)
VALUES ('test-shift','owner-bakaris-synthetic',now()-interval '1 minute',0,'outlet-bakaris-synthetic');
DO $$ BEGIN
  PERFORM api_create_sale_scoped('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',
    (SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,
    'synthetic-checkout','test-shift','synthetic-request-0001',repeat('a',64),
    '[{"productId":"rice","quantity":2,"modifierIds":[]}]','cash',1000,now());
END $$;
SELECT order_id FROM outbox_events WHERE revision=1 AND status='pending';
COMMIT;
SQL
)
[[ $order_id =~ ^[0-9a-f-]{36}$ ]] || { printf 'Expected one pending sale event\n' >&2; exit 1; }
export WORKER_HEARTBEAT="$scratch/worker.heartbeat"
start_child worker node apps/api/dist/worker.js >"$scratch/worker.log" 2>&1
wait_for_stage() {
  local revision=$1 stage=$2 event_id=${3:-} attempt
  for attempt in {1..40}; do
    kill -0 "$worker" 2>/dev/null || { printf 'Worker exited before revision %s\n' "$revision" >&2; return 1; }
    request 200 client pos.bakaris-synthetic.test /kitchen/tickets auth || return 1
    if node --input-type=module - "$scratch/response" "$order_id" "$revision" "$stage" "$event_id" <<'JS'
import { readFileSync } from 'node:fs';
const [file, order, revision, stage, eventId] = process.argv.slice(2);
const { installationId, outletId, tickets } = JSON.parse(readFileSync(file));
const t = tickets[0];
if (installationId !== 'bakaris-synthetic' || outletId !== 'outlet-bakaris-synthetic' ||
    tickets.length !== 1 || t.orderId !== order || t.revision !== Number(revision) ||
    t.stage !== stage || (eventId && t.eventId !== eventId) ||
    t.items.length !== 1 || t.items[0].name !== 'Rice' || t.items[0].quantity !== 2) process.exit(1);
JS
    then return 0; fi
    sleep .2
  done
  printf 'Worker did not publish kitchen stage %s (revision %s)\n' "$stage" "$revision" >&2
  return 1
}
wait_for_stage 1 queued
for revision in 1 2; do
  printf '{"revision":%s}\n' "$revision" >"$scratch/advance.json"
  request 202 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
  event_id=$(node -e 'const {eventId}=JSON.parse(require("node:fs").readFileSync(process.argv[1]));if(!/^[0-9a-f-]{36}$/.test(eventId))process.exit(1);process.stdout.write(eventId)' "$scratch/response")
  if [[ $revision == 1 ]]; then stage=preparing; else stage=ready; fi
  wait_for_stage "$((revision + 1))" "$stage" "$event_id"
  request 409 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
done
printf '%s\n' '{"revision":3}' >"$scratch/advance.json"
request 409 client pos.bakaris-synthetic.test "/kitchen/tickets/$order_id/advance" auth -X POST --json "$scratch/advance.json"
wait_for_stage 3 ready "$event_id"
published=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT string_agg(revision::text||':'||status||':'||attempts,',' ORDER BY revision) FROM outbox_events")
[[ $published == '1:published:1,2:published:1,3:published:1' && -f $WORKER_HEARTBEAT ]] || {
  printf 'Expected three single-attempt publications and a worker heartbeat\n' >&2; exit 1;
}
printf '%s\n' 'Synthetic worker published queued, preparing, and ready in one attempt each; stale and ready advances were rejected over HTTPS.'
