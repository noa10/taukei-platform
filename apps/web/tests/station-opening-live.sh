#!/usr/bin/env bash
# Disposable local PostgreSQL and mTLS API only. Run from the candidate root
# after pnpm build; never point this probe at an existing outlet or gateway.
set -euo pipefail
umask 077
[[ $PWD -ef $(git rev-parse --show-toplevel) ]]
unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGOPTIONS PGTARGETSESSIONATTRS PGPASSWORD PGPASSFILE PGSSLMODE
export PGPORT=5432 PGUSER="$(id -un)" PGDATABASE=postgres
scratch=$(mktemp -d /tmp/m1-web-opening.XXXXXXXX)
export PGHOST=$scratch
alert_id=
source tests/drill-cleanup.sh
trap 'failed_stop=1; echo "Opening browser fixture failed at line $LINENO" >&2' ERR
initdb -D "$scratch/db" -A trust --no-locale -E UTF8 >/dev/null
start_cluster db "$scratch"
[[ $(psql -XAt -v ON_ERROR_STOP=1 -c 'SHOW data_directory') -ef "$scratch/db" ]]
sql(){ psql -X -v ON_ERROR_STOP=1 "$@"; }
sql -q -v site=central -v host=pos.example.org -v merchant=Practice -v outlet=Central -v operator_name=Owner -f db/bootstrap/outlet.sql
sql -q <<'SQL'
ALTER ROLE taukei_app LOGIN;
UPDATE installations SET active=true;
INSERT INTO staff(id,display_name,role) VALUES ('clerk','Clerk','cashier');
INSERT INTO outlet_memberships VALUES ('clerk','outlet-central','cashier',true);
INSERT INTO menu_items VALUES ('rice','Rice',500,true);
INSERT INTO outlet_products VALUES ('outlet-central','rice');
GRANT EXECUTE ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) TO taukei_app;
SQL
sql -q -f tests/practice-cash-opening.sql
# Fresh disposable TLS credentials; never read or alter any existing certificates.
(
  cd "$scratch"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=OpeningBrowserTest -keyout ca.key -out ca.crt 2>/dev/null
  for id in server till other; do
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN="$id" -keyout "$id.key" -out "$id.csr" 2>/dev/null
    echo 'extendedKeyUsage=clientAuth' >ext
    if [[ $id == server ]]; then printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1,DNS:pos.example.org\n' >ext; fi
    openssl x509 -req -in "$id.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out "$id.crt" 2>/dev/null
  done
)
till_pin=$(openssl x509 -in "$scratch/till.crt" -noout -fingerprint -sha256|cut -d= -f2)
other_pin=$(openssl x509 -in "$scratch/other.crt" -noout -fingerprint -sha256|cut -d= -f2)
sql -q -v till="$till_pin" -v other="$other_pin" <<'SQL'
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at,enrolled_at,enrolled_by,revoked)
VALUES ('central','outlet-central',:'till',decode(repeat('aa',32),'hex'),'owner-central',now()+interval '1 day',now(),'owner-central',false),
       ('central','outlet-central',:'other',decode(repeat('bb',32),'hex'),'owner-central',now()+interval '1 day',now(),'owner-central',false);
SQL
# Separate ephemeral HTTP port; no existing A/B or persistent target is used.
port=$(node --input-type=module -e 'import {createServer} from "node:net";const s=createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
export OPENING_BROWSER_SECRET=$(openssl rand -hex 32)
start_child api env -i PATH="$PATH" HOME="$HOME" NODE_ENV=test TAUKEI_STAFF_CATALOG=enabled TAUKEI_CASH_LAB=synthetic TAUKEI_OPENING_EVIDENCE=enabled \
  INSTALLATION_ID=central API_ALLOWED_HOSTS=pos.example.org BRAND_NAME=Central API_HOST=127.0.0.1 PORT="$port" \
  AUTH_JWT_SECRET="$OPENING_BROWSER_SECRET" AUTH_AUDIENCE=taukei-api AUTH_ISSUER=taukei-local-auth \
  DATABASE_URL="postgresql://taukei_app@localhost:5432/postgres?host=$scratch" PGPORT=5432 \
  TAUKEI_MTLS_PINS="$till_pin,$other_pin" TAUKEI_MTLS_KEY="$scratch/server.key" TAUKEI_MTLS_CA="$scratch/ca.crt" TAUKEI_MTLS_CERT="$scratch/server.crt" \
  node apps/api/dist/main.js >"$scratch/api.log" 2>&1
for i in {1..100}; do grep -q api_started "$scratch/api.log" && break; sleep .1; done
grep -q api_started "$scratch/api.log"
export OPENING_BROWSER_PORT=$port OPENING_BROWSER_TILL_PIN=$till_pin
# Adapter routes actual Chromium requests to this local mTLS service only.
# Scope/decision/ledger come from PostgreSQL, not route fixtures.
timeout -k 5 60 bash -c 'cd apps/web && pnpm exec node tests/station-opening-live.mjs "$1"' bash "$scratch"
stop_child "$api"
api=
echo 'Opening browser isolated PostgreSQL + mTLS fixture passed'
