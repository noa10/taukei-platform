#!/usr/bin/env bash
set -euo pipefail
dir=$(mktemp -d /tmp/enroll.XXXXXXXX)
trap 'pg_ctl -D "$dir/db" -m immediate stop >/dev/null && rm -rf "$dir"' EXIT
initdb -D "$dir/db" -A trust --no-locale -E UTF8 >/dev/null
export PGHOST=$dir PGDATABASE=postgres
pg_ctl -D "$dir/db" -l "$dir/log" -o "-k $dir -h ''" start
enroll() {
  psql -Xq -v site="$1" -v host="$2" -v merchant="Chef's" -v outlet=Central \
    -v operator_name="Operator One" -f db/bootstrap/outlet.sql
}
for bad in 'a pos.example.org' 'central localhost' 'central pos.example.org/path' 'central 127.0.0.1'; do
  if enroll $bad 2>"$dir/error"; then exit 1; fi
  grep -q 'violates check constraint' "$dir/error"
done
enroll central pos.example.org
if enroll another other.example.org 2>"$dir/error"; then exit 1; fi
grep -q 'Expected a new dedicated cluster' "$dir/error"
result=$(psql -XAt -v ON_ERROR_STOP=1 <<'SQL'
SELECT installations.active,installation_id,allowed_host,merchant_id,outlet_id,staff_id,m.role
FROM installations JOIN outlet_memberships m USING(outlet_id);
SELECT (SELECT count(*) FROM merchants),(SELECT count(*) FROM outlets),
 (SELECT count(*) FROM staff),(SELECT count(*) FROM shifts),(SELECT count(*) FROM menu_items);
SELECT rolcanlogin FROM pg_roles WHERE rolname='taukei_app';
SELECT has_function_privilege('taukei_app','admin_bind_installation(text,text,text,text)','EXECUTE');
SQL
)
echo "$result"
test "$result" = 'f|central|pos.example.org|merchant-central|outlet-central|owner-central|owner
1|1|1|0|0
f
f'
psql -X -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
UPDATE installations SET active=true;
INSERT INTO outlets VALUES ('other','merchant-central','Other',true);
INSERT INTO dining_tables VALUES ('other','Private'),('outlet-central','T1');
INSERT INTO menu_items VALUES ('rice','Rice',500,true),('soup','Soup',700,true),('old','Old',100,false);
INSERT INTO outlet_products VALUES ('other','soup'),('outlet-central','rice'),('outlet-central','old');
INSERT INTO modifiers VALUES ('egg','Egg',150,true);
INSERT INTO product_modifiers VALUES ('rice','egg');
DO $$
DECLARE v integer; data jsonb; bad text;
BEGIN
  SELECT session_version INTO STRICT v FROM staff;
  data := staff_catalog('central','pos.example.org','owner-central',v);
  IF data IS DISTINCT FROM '{"installationId":"central","outletId":"outlet-central","tables":["T1"],"products":[{"id":"rice","name":"Rice","priceSen":500,"modifiers":[{"id":"egg","name":"Egg","priceSen":150}]}]}'::jsonb THEN
    RAISE EXCEPTION 'Unexpected catalog %',data;
  END IF;
  FOREACH bad IN ARRAY ARRAY['anonymous','site','host','revoked'] LOOP
    IF bad='revoked' THEN UPDATE outlet_memberships SET active=false; END IF;
    BEGIN
      PERFORM staff_catalog(CASE WHEN bad='site' THEN 'other' ELSE 'central' END,
        CASE WHEN bad='host' THEN 'other.example.org' ELSE 'pos.example.org' END,
        CASE WHEN bad='anonymous' THEN NULL ELSE 'owner-central' END,v);
      RAISE EXCEPTION 'unexpected access %',bad USING ERRCODE='XX000';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
      IF SQLERRM NOT IN ('INSTALLATION_UNAVAILABLE','HOST_NOT_ALLOWED','SESSION_REVOKED','STAFF_FORBIDDEN') THEN RAISE; END IF;
    END;
  END LOOP;
END $$;
ROLLBACK;
SQL

# Optional integration check against this script's disposable cluster only.
[[ ${CATALOG_TLS_TEST:-} == yes ]] || exit 0
export API_HOST=127.0.0.1
psql -X -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE taukei_app LOGIN;
UPDATE installations SET active=true;
INSERT INTO dining_tables VALUES ('outlet-central','T1');
SQL
ver=$(psql -XAtc 'select session_version from staff')
repo=$PWD
tmp=$dir
cd "$tmp"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=Test -keyout ca.key -out ca.crt
for id in server till other; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN="$id" -keyout "$id.key" -out "$id.csr"
  echo "extendedKeyUsage=clientAuth" >ext
  if [ "$id" = server ]; then printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n' >ext; fi
  openssl x509 -req -in "$id.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out "$id.crt"
done
cd "$repo"
export NODE_ENV=production TAUKEI_STAFF_CATALOG=enabled INSTALLATION_ID=central API_ALLOWED_HOSTS=pos.example.org BRAND_NAME=Central PORT=14351
export AUTH_JWT_SECRET=$(openssl rand -hex 32) AUTH_AUDIENCE=taukei-api AUTH_ISSUER=central-auth
export DATABASE_URL="postgresql://taukei_app@localhost/postgres?host=$dir"
export TAUKEI_MTLS_PINS=$(openssl x509 -in "$dir/till.crt" -noout -fingerprint -sha256|cut -d= -f2) TAUKEI_MTLS_KEY=$dir/server.key TAUKEI_MTLS_CA=$dir/ca.crt TAUKEI_MTLS_CERT=$dir/server.crt
sed 's/taukei-local-auth/central-auth/' scripts/token.mjs >"$dir/token.mjs"
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','owner-central',$ver))" >"$dir/h"
node apps/api/dist/main.js >"$dir/api.log" 2>&1 &
pid=$!
trap 'kill "$pid" || true; wait "$pid" 2>/dev/null || true; pg_ctl -D "$dir/db" -m immediate stop >/dev/null && rm -rf "$dir"' EXIT
for i in {1..50};do grep -q api_started "$dir/api.log" && break; sleep .1;done
grep -q api_started "$dir/api.log"
req(){
 curl -q -sS --noproxy '*' --max-time 4 --cacert "$dir/ca.crt" --cert "$dir/$1.crt" --key "$dir/$1.key" -H "Host: $2" -H "@$dir/h" "https://127.0.0.1:$PORT/api/v1/catalog" -o "$dir/resp" -w '%{http_code}'
}
expect_status(){
  actual=$(req "$2" "$3")
  echo "catalog $2 $3 expected $1 got $actual"
  [[ $actual == "$1" ]]
}
expect_status 503 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -c "GRANT EXECUTE ON FUNCTION staff_catalog(text,text,text,integer) TO taukei_app"
expect_status 200 till pos.example.org
node -e 'require("node:assert/strict").deepEqual(JSON.parse(require("node:fs").readFileSync(process.argv[1])),{tables:["T1"],outletId:"outlet-central",products:[],installationId:"central"})' "$dir/resp"
expect_status 403 other pos.example.org
expect_status 421 till wrong.example.org
psql -X -v ON_ERROR_STOP=1 -c 'UPDATE outlet_memberships SET active=false'
expect_status 401 till pos.example.org
