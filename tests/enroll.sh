#!/usr/bin/env bash
set -euo pipefail
# libpq can prefer an inherited address or service over the local socket.
unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGOPTIONS PGTARGETSESSIONATTRS
export PGPORT=5432 PGUSER="$(id -un)"
umask 077
dir=$(mktemp -d /tmp/enroll.XXXXXXXX)
scratch=$dir
alert_id=
source tests/drill-cleanup.sh
trap 'echo "Enrollment fixture failed at line $LINENO (status $?)" >&2' ERR
initdb -D "$dir/db" -A trust --no-locale -E UTF8 >/dev/null
export PGHOST=$dir PGDATABASE=postgres
start_cluster db "$dir"
sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SHOW data_directory") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
[[ $sql_result -ef "$dir/db" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
enroll() {
  psql -Xq -v ON_ERROR_STOP=1 -v site="$1" -v host="$2" -v merchant="Chef's" -v outlet=Central \
    -v operator_name="Operator One" -f db/bootstrap/outlet.sql
}
for bad in 'a pos.example.org' 'central synthetic.example.org' 'central localhost' 'central pos.example.org/path' 'central 127.0.0.1'; do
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
) || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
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
  IF data IS DISTINCT FROM '{"installationId":"central","outletId":"outlet-central","tables":["T1"],"products":[{"id":"rice","name":"Rice","category":"General","priceSen":500,"modifiers":[{"id":"egg","name":"Egg","priceSen":150}]}]}'::jsonb THEN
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
if [[ ${KITCHEN_API_TEST:-} == yes && ${CASH_BROWSER_TEST:-} != yes ]]; then
  echo "CASH_BROWSER_TEST=yes is required when KITCHEN_API_TEST=yes" >&2
  exit 2
fi
if [[ ${CATALOG_TLS_TEST:-} != yes ]]; then
  for flag in PRICE_BROWSER_TEST CASH_BROWSER_TEST GUEST_BROWSER_TEST STATION_BROWSER_TEST STATION_FLUTTER_TEST KITCHEN_API_TEST; do
    if [[ ${!flag:-} == yes ]]; then
      echo "CATALOG_TLS_TEST=yes is required when $flag=yes" >&2
      exit 2
    fi
  done
  echo "SKIP catalog integration (set CATALOG_TLS_TEST=yes to enable)" >&2
  exit 0
fi
export API_HOST=127.0.0.1
psql -X -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE taukei_app LOGIN;
UPDATE installations SET active=true;
INSERT INTO dining_tables VALUES ('outlet-central','T1');
SQL
ver=$(psql -XAt -v ON_ERROR_STOP=1 -c 'select session_version from staff') || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
repo=$PWD
tmp=$dir
cd "$tmp"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=Test -keyout ca.key -out ca.crt
for id in server till other; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN="$id" -keyout "$id.key" -out "$id.csr"
  echo "extendedKeyUsage=clientAuth" >ext
  if [ "$id" = server ]; then printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1,DNS:pos.example.org\n' >ext; fi
  openssl x509 -req -in "$id.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out "$id.crt"
done
cd "$repo"
if [[ ${PRICE_BROWSER_TEST:-} == yes ]]; then export TAUKEI_OWNER_PRICES=enabled; fi
export NODE_ENV=production TAUKEI_STAFF_CATALOG=enabled INSTALLATION_ID=central API_ALLOWED_HOSTS=pos.example.org BRAND_NAME=Central PORT=14351
export AUTH_JWT_SECRET=$(openssl rand -hex 32) AUTH_AUDIENCE=taukei-api AUTH_ISSUER=central-auth
export DATABASE_URL="postgresql://taukei_app@localhost/postgres?host=$dir"
export TAUKEI_MTLS_PINS=$(openssl x509 -in "$dir/till.crt" -noout -fingerprint -sha256|cut -d= -f2) TAUKEI_MTLS_KEY=$dir/server.key TAUKEI_MTLS_CA=$dir/ca.crt TAUKEI_MTLS_CERT=$dir/server.crt
sed 's/taukei-local-auth/central-auth/' scripts/token.mjs >"$dir/token.mjs"
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','owner-central',$ver))" >"$dir/h"
start_child api node apps/api/dist/main.js >"$dir/api.log" 2>&1
for i in {1..50};do grep -q api_started "$dir/api.log" && break; sleep .1;done
grep -q api_started "$dir/api.log"
endpoint=""
body=()
req(){
  local output=${3:-"$dir/resp"}
 curl -q -sS --noproxy '*' --max-time 4 --cacert "$dir/ca.crt" --cert "$dir/$1.crt" --key "$dir/$1.key" -H "Host: $2" -H "@$dir/h" ${body[@]+"${body[@]}"} "https://127.0.0.1:$PORT/api/v1/catalog$endpoint" -o "$output" -w '%{http_code}'
}
expect_status(){
  actual=$(req "$2" "$3") || { echo "Catalog request failed" >&2; exit 1; }
  echo "catalog$endpoint $2 $3 expected $1 got $actual"
  [[ $actual == "$1" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
}
expect_status 503 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -c "GRANT EXECUTE ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) TO taukei_app"
expect_status 403 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -c "ALTER FUNCTION staff_catalog(text,text,text,integer) STABLE"
expect_status 503 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -c "ALTER FUNCTION staff_catalog(text,text,text,integer) VOLATILE"
expect_status 403 till pos.example.org
challenge=$(openssl rand -hex 32)
digest=$(printf %s "$challenge" | openssl dgst -sha256 -binary | od -An -tx1 | tr -d '[:space:]')
psql -X -v ON_ERROR_STOP=1 -v pin="$TAUKEI_MTLS_PINS" -v digest="$digest" <<'SQL'
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at)
VALUES ('central','outlet-central',:'pin',decode(:'digest','hex'),'owner-central',now()+interval '1 minute');
SQL
endpoint=/enroll
body=(-H 'Content-Type: application/json' --data-binary "@$dir/body")
printf '{"challenge":"%064d"}' 0 >"$dir/body"
expect_status 403 till pos.example.org
printf '{"challenge":"%s"}' "$challenge" >"$dir/body"
req till pos.example.org "$dir/race-one.json" >"$dir/one" & first=$!
req till pos.example.org "$dir/race-two.json" >"$dir/two" & second=$!
wait "$first"; wait "$second"
[[ -s "$dir/race-one.json" && -s "$dir/race-two.json" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
pair=$(cat "$dir/one" "$dir/two")
[[ $pair == 200403 || $pair == 403200 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
echo "one-use enrollment race $pair"
expect_status 403 till pos.example.org
endpoint=""
body=()
expect_status 200 till pos.example.org
node -e 'require("node:assert/strict").deepEqual(JSON.parse(require("node:fs").readFileSync(process.argv[1])),{tables:["T1"],outletId:"outlet-central",products:[],installationId:"central"})' "$dir/resp"
expect_status 403 other pos.example.org
expect_status 421 till wrong.example.org
psql -X -v ON_ERROR_STOP=1 -c 'UPDATE outlet_memberships SET active=false'
expect_status 401 till pos.example.org
psql -X -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO staff(id,display_name,role) VALUES('clerk','Clerk','cashier');
INSERT INTO outlet_memberships VALUES('clerk','outlet-central','cashier',true);
INSERT INTO menu_items VALUES ('rice','Rice',500,true);
INSERT INTO outlet_products VALUES ('outlet-central','rice');
INSERT INTO modifiers VALUES ('egg','Egg',150,true);
INSERT INTO product_modifiers VALUES ('rice','egg');
SQL
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','clerk',1))" >"$dir/h"
body=(-H 'Content-Type: application/json' --data-binary "@$dir/body")
opening='{"shiftId":"morning","openingSen":20000}'
endpoint=/open
printf %s "$opening" >"$dir/body"
expect_status 404 till pos.example.org
if [[ ${CASH_BROWSER_TEST:-} == yes ]]; then
  stop_child "$api"
  api=
  psql -X -v ON_ERROR_STOP=1 -f tests/practice-cash.sql
  start_child api env NODE_ENV=test TAUKEI_CASH_LAB=synthetic node apps/api/dist/main.js >"$dir/open.log" 2>&1
  for i in {1..50};do grep -q api_started "$dir/open.log" && break; sleep .1;done
  grep -q api_started "$dir/open.log"
  # Legacy /open is qualified independently of the typed UI. Compare all
  # business rows and sequence state across first refusals and later conflict.
  opening_snapshot(){
    psql -XAt -v ON_ERROR_STOP=1 <<'SQL'
SELECT jsonb_build_object('shifts',(SELECT jsonb_agg(to_jsonb(s) ORDER BY s.id) FROM shifts s),
 'quotes',(SELECT jsonb_agg(to_jsonb(s) ORDER BY to_jsonb(s)) FROM station_quotes s),
 'orders',(SELECT jsonb_agg(to_jsonb(s) ORDER BY to_jsonb(s)) FROM orders s),
 'payments',(SELECT jsonb_agg(to_jsonb(s) ORDER BY to_jsonb(s)) FROM payments s),
 'receipts',(SELECT jsonb_agg(to_jsonb(s) ORDER BY to_jsonb(s)) FROM receipts s),
 'allocations',(SELECT jsonb_agg(to_jsonb(s) ORDER BY to_jsonb(s)) FROM payment_allocations s),
 'outbox',(SELECT jsonb_agg(to_jsonb(s) ORDER BY to_jsonb(s)) FROM outbox_events s),
 'orderSeq',(SELECT jsonb_build_object('last_value',last_value,'is_called',is_called) FROM order_number_seq),
 'receiptSeq',(SELECT jsonb_build_object('last_value',last_value,'is_called',is_called) FROM receipt_number_seq),
 'typedIntentsAbsent',to_regclass('public.practice_opening_intents') IS NULL);
SQL
  }
  before_refusal=$(opening_snapshot)
  printf %s "${opening/20000/0.5}" >"$dir/body"
  expect_status 400 till pos.example.org
  printf %s "$opening" >"$dir/body"
  expect_status 403 other pos.example.org
  [[ $(opening_snapshot) == "$before_refusal" ]]
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT count(*) FROM shifts') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == 0 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  # Different shift IDs must serialize so a cashier cannot have two open shifts.
  printf '%s' '{"shiftId":"race-one","openingSen":20000}' >"$dir/open-one"
  printf '%s' '{"shiftId":"race-two","openingSen":20000}' >"$dir/open-two"
  (body=(-H 'Content-Type: application/json' --data-binary "@$dir/open-one"); req till pos.example.org "$dir/race-open-one") >"$dir/race-status-one" & first=$!
  (body=(-H 'Content-Type: application/json' --data-binary "@$dir/open-two"); req till pos.example.org "$dir/race-open-two") >"$dir/race-status-two" & second=$!
  wait "$first"; wait "$second"
  pair=$(cat "$dir/race-status-one" "$dir/race-status-two")
  [[ $pair == 200409 || $pair == 409200 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  if [[ $pair == 200409 ]]; then winner=race-one; loser=race-two; else winner=race-two; loser=race-one; fi
  jq -e --arg winner "$winner" '.=={installationId:"central",outletId:"outlet-central",shiftId:$winner,openingSen:20000,practice:true,status:"open"}' "$dir/race-open-${winner#race-}" >/dev/null
  race_state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts), (SELECT count(*) FROM shifts WHERE id='$winner' AND staff_id='clerk' AND outlet_id='outlet-central' AND opening_float_sen=20000 AND closed_at IS NULL), (SELECT count(*) FROM shifts WHERE id='$loser'), (SELECT count(*) FROM station_quotes WHERE shift_key IN ('race-one','race-two')), to_regclass('public.drawer_events') IS NULL") || exit 1
  [[ $race_state == '1|1|0|0|t' ]] || { echo "Unexpected opening race state: $race_state" >&2; exit 1; }
  psql -X -v ON_ERROR_STOP=1 -c "DELETE FROM shifts WHERE id IN ('race-one','race-two')"
  req till pos.example.org "$dir/op1" >"$dir/status1" & first=$!
  req till pos.example.org "$dir/op2" >"$dir/status2" & second=$!
  wait "$first"; wait "$second"
  [[ $(cat "$dir/status1" "$dir/status2") == 200200 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  cmp "$dir/op1" "$dir/op2"
  jq -e '.=={installationId:"central",outletId:"outlet-central",shiftId:"morning",openingSen:20000,practice:true,status:"open"}' "$dir/op1" >/dev/null
  after_open=$(opening_snapshot)
  # Intentionally ignore the first committed response at the caller boundary;
  # the same payload recovers the exact original response without new rows.
  expect_status 200 till pos.example.org
  cmp "$dir/op1" "$dir/resp"
  [[ $(opening_snapshot) == "$after_open" ]]
  printf %s "${opening/20000/20001}" >"$dir/body"
  expect_status 409 till pos.example.org
  printf %s "${opening/morning/another}" >"$dir/body"
  expect_status 409 till pos.example.org
  [[ $(opening_snapshot) == "$after_open" ]]
  echo 'Legacy /open initial 400/403 and later 409: unchanged business rows/sequences; exact original replay, no typed intent table'
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT id,opening_float_sen FROM shifts') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == 'morning|20000' ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  stop_child "$api"
  api=
  psql -X -v ON_ERROR_STOP=1 -c "REVOKE EXECUTE ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) FROM taukei_app"
  start_child api env NODE_ENV=test TAUKEI_CASH_LAB=synthetic node apps/api/dist/main.js >"$dir/revoked.log" 2>&1
  for i in {1..50};do grep -q api_started "$dir/revoked.log" && break; sleep .1;done
  grep -q api_started "$dir/revoked.log"
  expect_status 503 till pos.example.org
  stop_child "$api"
  api=
  start_child api node apps/api/dist/main.js >"$dir/api.log" 2>&1
  for i in {1..50};do grep -q api_started "$dir/api.log" && break; sleep .1;done
  grep -q api_started "$dir/api.log"
else
  psql -X -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id)
 VALUES('morning','clerk',now(),20000,'outlet-central');
SQL
fi
endpoint=/quote
cart='{"requestId":"00000000-0000-4000-8000-000000000001","shiftId":"morning","items":[{"productId":"rice","quantity":2,"modifiers":["egg"]}]}'
printf %s "$cart" >"$dir/body"
expect_status 200 till pos.example.org
grep -q '"totalSen":1300' "$dir/resp"
cp "$dir/resp" "$dir/original"
# Pin the provisional quote used by the replay/recovery checks. The separate
# negative expiry check below deliberately ages this copy.
pinned=$(psql -XqAt -v ON_ERROR_STOP=1 -c "UPDATE station_quotes SET snapshot=jsonb_set(snapshot,'{expiresAt}',to_jsonb(now()+interval '1 day')) WHERE request_id='00000000-0000-4000-8000-000000000001' RETURNING snapshot->>'expiresAt'") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
node -e 'const fs=require("node:fs");const p=process.argv[1];const original=fs.readFileSync(p,"utf8");const v=JSON.parse(original);v.expiresAt=process.argv[2];fs.writeFileSync(p,JSON.stringify(v)+(original.endsWith("\n")?"\n":""))' "$dir/original" "$pinned"
quotes=2
if [[ ${STATION_BROWSER_TEST:-} == yes ]]; then
  timeout -k 5 30 node apps/web/tests/station.mjs "$dir"
  quotes=3
fi
stop_child "$api"
api=
start_child api node apps/api/dist/main.js >"$dir/restart.log" 2>&1
for i in {1..50};do grep -q api_started "$dir/restart.log" && break; sleep .1;done
grep -q api_started "$dir/restart.log"
psql -X -v ON_ERROR_STOP=1 -f tests/menu-price.sql
if [[ ${PRICE_BROWSER_TEST:-} == yes ]]; then
  endpoint=/prices
  body=()
  expect_status 403 till pos.example.org
  cp "$dir/h" "$dir/cashier"
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE outlet_memberships SET active=true WHERE staff_id='owner-central'"
  ver=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='owner-central'") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','owner-central',$ver))" >"$dir/h"
  expect_status 403 till pos.example.org
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET price_editor=true"
  node apps/web/tests/prices.mjs "$dir"
  mv "$dir/cashier" "$dir/h"
  expect_status 403 till pos.example.org
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET price_editor=false"
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT count(*) FROM menu_price_history') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == 7 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  endpoint=/quote
  body=(-H 'Content-Type: application/json' --data-binary "@$dir/body")
fi
expect_status 200 till pos.example.org
if ! cmp "$dir/original" "$dir/resp"; then
  echo "pinned quote replay differs" >&2
  echo "original: $(cat "$dir/original")" >&2
  echo "replay:   $(cat "$dir/resp")" >&2
  exit 1
fi
endpoint=/recover
recover='{"requestId":"00000000-0000-4000-8000-000000000001","shiftId":"morning"}'
printf %s "$recover" >"$dir/body"
expect_status 200 till pos.example.org
cmp "$dir/original" "$dir/resp"
expect_status 403 other pos.example.org
printf %s "${recover/000001/000009}" >"$dir/body"
expect_status 403 till pos.example.org
printf %s "${recover/morning/night}" >"$dir/body"
expect_status 403 till pos.example.org
printf %s "$cart" >"$dir/body"
expect_status 400 till pos.example.org
endpoint=/quote
if [[ ${STATION_FLUTTER_TEST:-} == yes ]]; then (cd apps/mobile && STATION_FIXTURE="$dir" flutter test --no-pub -r expanded test/station_test.dart); fi
printf %s "${cart/quantity\":2/quantity\":3}" >"$dir/body"
expect_status 409 till pos.example.org
printf %s "${cart/000001/000002}" >"$dir/body"
expect_status 200 till pos.example.org
# The request above still carries the original quantity 2. The price-editor
# rehearsal leaves rice at RM6.00 and egg at RM1.50, for 2 * RM7.50.
grep -q '"totalSen":1500' "$dir/resp"
printf %s "${cart/000001/000003}" | sed 's/"egg"/"egg","egg"/' >"$dir/body"
expect_status 400 till pos.example.org
printf %s "${cart/000001/000003}" | sed 's/"egg"/"missing"/' >"$dir/body"
expect_status 400 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -f tests/quote-settlement.sql
psql -X -v ON_ERROR_STOP=1 -c 'UPDATE shifts SET closed_at=now()'
printf %s "${cart/000001/000003}" >"$dir/body"
expect_status 403 till pos.example.org
sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT (SELECT count(*) FROM station_quotes),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts)') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
[[ $sql_result == "$quotes|0|0" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
printf %s "$cart" >"$dir/body"
expect_status 403 till pos.example.org
endpoint=/recover
printf %s "$recover" >"$dir/body"
expect_status 403 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -c 'UPDATE shifts SET closed_at=NULL'
expect_status 200 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true"
expect_status 403 till pos.example.org
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false"
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_quotes SET snapshot=jsonb_set(snapshot,'{expiresAt}',to_jsonb(now()-interval '1 minute'))"
expect_status 403 till pos.example.org
endpoint=/quote
printf %s "$cart" >"$dir/body"
expect_status 403 till pos.example.org
printf %s "${cart/000001/000004}" >"$dir/body"
psql -X -v ON_ERROR_STOP=1 -c 'UPDATE station_devices SET revoked=true'
expect_status 403 till pos.example.org

# Dedicated guest role, guest origin and disposable table capability.
export GUEST_LINK_GENERATION=$(openssl rand -hex 32)
guestkey=$(openssl rand -hex 32)
digest=$(printf %s "$GUEST_LINK_GENERATION$guestkey" | openssl dgst -sha256 -binary | od -An -tx1 | tr -d '[:space:]')
psql -X -v ON_ERROR_STOP=1 -v digest="$digest" <<'SQL'
ALTER ROLE taukei_guest LOGIN;
INSERT INTO guest_tables(outlet_id,label,site_id,guest_host,token_hash,expires_at,revoked) VALUES('outlet-central','T1','central','guest.example.org',
 decode(:'digest','hex'),now()+interval '1 minute',false);
DO $$ BEGIN
  IF has_table_privilege('taukei_guest','staff','SELECT') OR
     has_function_privilege('taukei_guest','station_command(text,text,text,integer,text,text,jsonb)','EXECUTE') OR
     guest_menu('other','guest.example.org',(SELECT token_hash FROM guest_tables)) IS NOT NULL THEN
    RAISE EXCEPTION 'guest boundary failed';
  END IF;
END $$;
SQL
printf 'X-Table-Session: %s\n' "$guestkey" >"$dir/guest"
start_guest(){
start_child listener env GUEST_DATABASE_URL="postgresql://taukei_guest@localhost/postgres?host=$dir" GUEST_HOST=guest.example.org GUEST_PORT=14352 node apps/api/dist/guest.js >"$dir/guest.log" 2>&1
for i in {1..50}; do grep -q guest_started "$dir/guest.log" && break; sleep .1; done
grep -q guest_started "$dir/guest.log"
}
start_guest
guest(){
  expected=$1; shift
  actual=$(curl -q -sS --noproxy '*' --max-time 4 -d '' -H "@$dir/guest" -H "Host: $1" "http://127.0.0.1:14352$2" "${@:3}" -o "$dir/resp" -w '%{http_code}') || { echo "Guest request failed" >&2; exit 1; }
  echo "guest $1 $2 expected $expected got $actual"
  [[ $actual == "$expected" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
}
if [[ ${GUEST_BROWSER_TEST:-} == yes ]]; then node apps/web/tests/guest-menu.mjs "$dir/guest"; fi
guest 200 guest.example.org /menu
node -e 'require("node:assert/strict").deepEqual(JSON.parse(require("node:fs").readFileSync(process.argv[1])),{table:"T1",outlet:"Central",currency:"MYR",items:[{name:"Rice",priceSen:600}]})' "$dir/resp"
guest 404 pos.example.org /menu
guest 404 guest.example.org /api/v1/catalog
guest 404 guest.example.org /menu -H "Cookie: staff=test"
psql -X -v ON_ERROR_STOP=1 -c 'UPDATE guest_tables SET revoked=true'
guest 404 guest.example.org /menu
psql -X -v ON_ERROR_STOP=1 -c 'UPDATE guest_tables SET revoked=false, expires_at=now()'
guest 404 guest.example.org /menu

psql -X -v ON_ERROR_STOP=1 -c "UPDATE guest_tables SET expires_at=now()+interval '1 hour', issued_at=now()+interval '1 minute'"
guest 404 guest.example.org /menu
# Simulate an old restored row, still unexpired and carrying the original digest.
psql -X -v ON_ERROR_STOP=1 -c "UPDATE guest_tables SET issued_at=now()"
guest 200 guest.example.org /menu
stop_child "$listener"
listener=
export GUEST_LINK_GENERATION=$(openssl rand -hex 32)
start_guest
guest 404 guest.example.org /menu
guestkey=$(openssl rand -hex 32)
digest=$(printf %s "$GUEST_LINK_GENERATION$guestkey" | openssl dgst -sha256 -binary | od -An -tx1 | tr -d '[:space:]')
psql -X -v ON_ERROR_STOP=1 -v digest="$digest" <<'SQL'
UPDATE guest_tables SET token_hash=decode(:'digest','hex');
SQL
printf 'X-Table-Session: %s\n' "$guestkey" >"$dir/guest"
guest 200 guest.example.org /menu
psql -X -v ON_ERROR_STOP=1 -c "UPDATE guest_tables SET issued_at=now(),token_hash=sha256(gen_random_uuid()::text::bytea)"
guest 404 guest.example.org /menu
sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT (SELECT count(*) FROM orders),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts),(SELECT count(*) FROM outbox_events)') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
[[ $sql_result == '0|0|0|0' ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
echo "No orders, payments, receipts or outbox events"

if [[ ${CASH_BROWSER_TEST:-} == yes ]]; then
  endpoint=/receipt
  printf %s "$recover" >"$dir/body"
  expect_status 404 till pos.example.org
  endpoint=/reconcile
  expect_status 404 till pos.example.org
  stop_child "$api"
  api=
  psql -X -v ON_ERROR_STOP=1 -c 'UPDATE station_devices SET revoked=false; UPDATE menu_items SET price_sen=500'
  psql -X -v ON_ERROR_STOP=1 -c "GRANT EXECUTE ON FUNCTION practice_cash(text,text,text,integer,text,text,jsonb) TO taukei_app"
  witness=$(openssl x509 -in "$dir/other.crt" -noout -fingerprint -sha256|cut -d= -f2)
  start_child api env TAUKEI_MTLS_PINS="$TAUKEI_MTLS_PINS,$witness" NODE_ENV=test TAUKEI_CASH_LAB=synthetic node apps/api/dist/main.js >"$dir/cash.log" 2>&1
  for i in {1..50};do grep -q api_started "$dir/cash.log" && break; sleep .1;done
  grep -q api_started "$dir/cash.log"
  endpoint=/quote
  printf %s "${cart/000001/000005}" >"$dir/body"
  expect_status 200 till pos.example.org
  endpoint=/practice
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000005","shiftId":"morning","tenderedSen":2000}' >"$dir/body"
  psql -X -v ON_ERROR_STOP=1 -c "DELETE FROM outlet_products WHERE product_id='rice'"
  expect_status 403 till pos.example.org
  psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO outlet_products VALUES ('outlet-central','rice')"
  # A late write failure must roll back even the already constructed sale.
  psql -X -v ON_ERROR_STOP=1 -c 'ALTER TABLE station_print_pairs ADD CONSTRAINT fail_pair CHECK(false)'
  expect_status 503 till pos.example.org
  psql -X -v ON_ERROR_STOP=1 <<'SQL'
ALTER TABLE station_print_pairs DROP CONSTRAINT fail_pair;
DO $$ BEGIN
  IF EXISTS(SELECT FROM orders) OR EXISTS(SELECT FROM payments) OR EXISTS(SELECT FROM receipts)
    OR EXISTS(SELECT FROM practice_receipts) OR EXISTS(SELECT FROM kitchen_tickets)
    OR EXISTS(SELECT FROM outbox_events) OR EXISTS(SELECT FROM station_print_pairs) THEN
    RAISE EXCEPTION 'partial sale after queue failure';
  END IF;
END $$;
SQL
  echo "Pair failure rolled back sale and publications"
  STATION_OPENING_PROFILE=legacy-preopened PRACTICE_SALE=yes timeout -k 5 40 node apps/web/tests/station.mjs "$dir"
  STATION_OPENING_PROFILE=legacy-preopened STATION_HARNESS_FAULT=while-gated PRACTICE_SALE=yes timeout -k 5 40 node apps/web/tests/station.mjs "$dir"
  rid=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT request_id FROM practice_receipts') || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  abandoned=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT request_id FROM practice_abandonments') || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  [[ -n $abandoned && $abandoned != "$rid" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  endpoint=/reconcile
  printf '{"requestId":"%s","shiftId":"morning"}' "$abandoned" >"$dir/body"
  expect_status 403 other pos.example.org
  expect_status 200 till pos.example.org
  jq -e --arg rid "$abandoned" '.status=="abandoned" and .requestId==$rid' "$dir/resp" >/dev/null
  printf '{"requestId":"%s","shiftId":"morning"}' "$rid" >"$dir/body"
  expect_status 200 till pos.example.org
  jq -e --arg rid "$rid" '.status=="paid" and .requestId==$rid' "$dir/resp" >/dev/null
  endpoint=/practice
  printf '{"requestId":"%s","shiftId":"morning","tenderedSen":2000}' "$abandoned" >"$dir/body"
  expect_status 409 till pos.example.org
  if [[ ${STATION_FLUTTER_TEST:-} == yes ]]; then
    receipt=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT result->>'receiptId' FROM practice_receipts") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
    (cd apps/mobile && STATION_FIXTURE="$dir" PRACTICE_REQUEST="$rid" PRACTICE_RECEIPT="$receipt" flutter test --no-pub -r expanded test/station_test.dart)
  fi
  endpoint=/practice
  printf '{"requestId":"%s","shiftId":"morning","tenderedSen":3000}' "$rid" >"$dir/body"
  expect_status 409 till pos.example.org
  printf '{"requestId":"%s","shiftId":"morning","tenderedSen":2000}' "$rid" >"$dir/body"
  expect_status 200 till pos.example.org
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT (SELECT count(*) FROM orders),(SELECT count(*) FROM payments),(SELECT count(*) FROM receipts),(SELECT count(*) FROM outbox_events),(SELECT count(*) FROM kitchen_tickets)') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == '1|1|1|1|1' ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO kitchen_access VALUES ('central','merchant-central','outlet-central','clerk')"
  endpoint=/dispatch
  receipt=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT result->>'receiptId' FROM practice_receipts") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  dispatch_body(){
    printf '{"requestId":"%s","shiftId":"morning","receiptId":"%s"}' "$rid" "$1" >"$dir/body"
  }
  dispatch_body "$receipt"
  expect_status 403 till pos.example.org
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE outlet_memberships SET active=true WHERE staff_id='owner-central'"
  grant_print(){
    psql -X -v ON_ERROR_STOP=1 -v site=central -v owner="$1" -v pin="$TAUKEI_MTLS_PINS" -f scripts/enable-station-print.sql
  }
  if grant_print clerk >"$dir/denied" 2>&1; then exit 1; fi
  grep -q 'Station not eligible' "$dir/denied"
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE staff SET role='cashier' WHERE id='owner-central'"
  if grant_print owner-central >"$dir/denied" 2>&1; then exit 1; fi
  grep -q 'Station not eligible' "$dir/denied"
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE staff SET role='owner' WHERE id='owner-central'"
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE merchants SET active=false WHERE id='merchant-central'"
  if grant_print owner-central >"$dir/denied" 2>&1; then exit 1; fi
  grep -q 'Station not eligible' "$dir/denied"
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE merchants SET active=true WHERE id='merchant-central'"
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE outlets SET active=false WHERE id='outlet-central'"
  if grant_print owner-central >"$dir/denied" 2>&1; then exit 1; fi
  grep -q 'Station not eligible' "$dir/denied"
  psql -X -v ON_ERROR_STOP=1 -c "UPDATE outlets SET active=true WHERE id='outlet-central'"
  # Negative role checks rotate the owner session. Continue as the cashier
  # with a fresh bearer at the cashier's current session version.
  clerkver=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='clerk'") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','clerk',$clerkver))" >"$dir/h"
  grant_print owner-central
  expect_status 409 till pos.example.org
  paper_receipt=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT receipt_id FROM station_print_pairs') || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  paper_order=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT order_id FROM station_print_pairs') || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  paper_number=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT result->>'orderNumber' FROM practice_receipts") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  receipt_attempt=$rid
  kitchen_attempt=$rid
  inspection(){
    local attempt=$receipt_attempt
    if [[ $1 == kitchen ]]; then attempt=$kitchen_attempt; fi
    printf '{"requestId":"%s","shiftId":"morning","kind":"%s","target":"%s","observed":"%s","attempt":"%s","orderNumber":"%s"}' \
      "$rid" "$1" "$2" "$3" "${5:-$attempt}" "${6:-$paper_number}" >"$dir/body"
    endpoint=/inspection
    expect_status "$4" "${inspector:-other}" pos.example.org
  }
  cp "$dir/h" "$dir/cashier"
  reviewer_token(){
    ver=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='owner-central'") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
    node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','owner-central',$ver))" >"$dir/reviewer"
  }
  reviewer_token
  cp "$dir/reviewer" "$dir/h"
  psql -X -v ON_ERROR_STOP=1 -v pin="$witness" <<'SQL'
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at,enrolled_at,enrolled_by)
VALUES ('central','outlet-central',:'pin',sha256(gen_random_uuid()::text::bytea),'owner-central',now()+interval '1 minute',now(),'owner-central');
SQL
  inspection receipt "$paper_receipt" complete 403
  psql -X -v ON_ERROR_STOP=1 -v pin="$witness" <<'SQL'
INSERT INTO practice_witnesses VALUES ('central',:'pin');
SQL
  inspection receipt "$paper_receipt" complete 409
  cp "$dir/cashier" "$dir/h"
  # Even a valid clerk session and its own quote cannot turn a witness into a till.
  endpoint=/quote
  printf %s "${cart/000001/000068}" >"$dir/body"
  expect_status 200 other pos.example.org
  endpoint=/practice
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000068","shiftId":"morning","tenderedSen":2000}' >"$dir/body"
  expect_status 403 other pos.example.org
  for stage in queued preparing ready; do
    sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT worker_complete_event(id,'test') FROM worker_claim_events('central','test',1)") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
    [[ $sql_result == t ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
    psql -XAt -v ON_ERROR_STOP=1 -c "SELECT api_kitchen_tickets('central','pos.example.org','clerk',$clerkver,NULL,now())" >"$dir/ticket"
    if [[ $stage == queued ]]; then
      psql -XAt -v ON_ERROR_STOP=1 -f tests/practice-snapshot.sql >"$dir/before-print"
      endpoint=/receipt
      printf '{"requestId":"%s","shiftId":"morning"}' "$rid" >"$dir/body"
      expect_status 200 till pos.example.org
      psql -XAt -v ON_ERROR_STOP=1 -v rid="$rid" -v pin="$TAUKEI_MTLS_PINS" -f tests/practice-authority.sql >"$dir/authority"
      cp "$dir/resp" "$dir/first-sale"
      cp "$dir/ticket" "$dir/first-ticket"
      endpoint=/dispatch
      expect_status 400 till pos.example.org
      dispatch_body 00000000-0000-4000-8000-000000000099
      expect_status 409 till pos.example.org
      sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT count(claimed_at),(SELECT count(*) FROM practice_attempts) FROM station_print_pairs') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
      [[ $sql_result == '0|0' ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
      echo "Wrong receipt refused before claim"
      dispatch_body "$receipt"
      psql -X -v ON_ERROR_STOP=1 -c 'UPDATE station_devices SET revoked=true'
      expect_status 403 till pos.example.org
      psql -X -v ON_ERROR_STOP=1 -c 'UPDATE station_devices SET revoked=false'
      if [[ ${STATION_FLUTTER_TEST:-} == yes ]]; then
        (cd apps/mobile && STATION_FIXTURE="$dir" PRACTICE_REQUEST="$rid" PRACTICE_RECEIPT="$receipt" CLAIM_PAIR=yes flutter test --no-pub -r expanded test/station_test.dart)
      else
        expect_status 200 till pos.example.org
        cp "$dir/resp" "$dir/claimed"
      fi
      expect_status 409 till pos.example.org
      sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT count(*) FROM station_print_pairs WHERE claimed_at IS NOT NULL') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
      [[ $sql_result == 1 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
      cp "$dir/first-sale" "$dir/resp"
      node tests/practice-dispatch.mjs "$dir" "$rid"
      receipt_attempt=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT attempt FROM practice_attempts WHERE kind='receipt'") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
      kitchen_attempt=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT attempt FROM practice_attempts WHERE kind='kitchen'") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
      inspection receipt "$paper_receipt" complete 403
      cp "$dir/reviewer" "$dir/h"
      inspector=till inspection receipt "$paper_receipt" complete 403
      for change in revoked print_enabled price_editor; do
        psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET $change=true WHERE fingerprint IN (SELECT fingerprint FROM practice_witnesses)"
        inspection receipt "$paper_receipt" complete 403
        psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET $change=false WHERE fingerprint IN (SELECT fingerprint FROM practice_witnesses)"
      done
      inspection receipt "$paper_receipt" complete 409 "$kitchen_attempt"
      inspection kitchen "$paper_order" complete 409 "$kitchen_attempt" "9$paper_number"
      inspection receipt "$paper_order" complete 409
      inspection kitchen "$paper_receipt" complete 409
      inspection receipt "$paper_receipt" approved 400
      psql -X -v ON_ERROR_STOP=1 -c 'UPDATE station_devices SET revoked=true'
      inspection receipt "$paper_receipt" complete 403
      psql -X -v ON_ERROR_STOP=1 -c 'UPDATE station_devices SET revoked=false'
      if [[ ${PRICE_BROWSER_TEST:-} == yes ]]; then
        node apps/web/tests/prices.mjs "$dir" inspect
      fi
      inspection receipt "$paper_receipt" complete 200
      cp "$dir/resp" "$dir/inspection"
      psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $$
BEGIN
  DELETE FROM practice_inspections WHERE kind='kitchen';
  UPDATE practice_inspections i SET attempt=a.attempt FROM practice_attempts a
    WHERE i.kind='receipt' AND a.kind='kitchen' AND i.request_id=a.request_id;
  RAISE EXCEPTION 'Wrong inspection attempt accepted';
EXCEPTION WHEN foreign_key_violation THEN NULL;
END $$;
SQL
      inspection receipt "$paper_receipt" complete 200
      cmp "$dir/inspection" "$dir/resp"
      inspection kitchen "$paper_order" partial 200
      inspection kitchen "$paper_order" complete 409
      sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT string_agg(kind||'-'||observed,',' ORDER BY kind) FROM practice_inspections WHERE reviewer='owner-central'") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
      [[ $sql_result == 'kitchen-partial,receipt-complete' ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
      cp "$dir/cashier" "$dir/h"
      echo "Owner inspections retained independently, including a disputed kitchen slip"
      psql -XAt -v ON_ERROR_STOP=1 -f tests/practice-snapshot.sql >"$dir/after-print"
      cmp "$dir/before-print" "$dir/after-print"
      echo "Financial, kitchen, outbox and sequence snapshots unchanged"
    fi
    node --input-type=module - "$dir/ticket" "$stage" <<'JS'
import {kitchenProof} from './scripts/receipt-connector.mjs'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
const ticket=JSON.parse(readFileSync(process.argv[2]))
assert.equal(ticket.stage,process.argv[3])
assert.deepEqual(ticket.items,[{quantity:2,name:'Rice',modifiers:['Egg']}])
if(ticket.stage==='queued')assert.ok(kitchenProof(ticket).includes('2 x Rice\n  + Egg'))
else assert.throws(()=>kitchenProof(ticket))
console.log('Kitchen verified',ticket.stage)
JS
    if [[ $stage != ready ]]; then
      psql -X -v ON_ERROR_STOP=1 -c "SELECT api_advance_kitchen('central','pos.example.org','clerk',$clerkver,NULL,now(),order_id,revision) FROM kitchen_tickets"
    fi
  done
  # Requote after republication instead of reusing the withdrawn cart.
  endpoint=/quote
  printf %s "${cart/000001/000058}" >"$dir/body"
  expect_status 200 till pos.example.org
  endpoint=/practice
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000058","shiftId":"morning","tenderedSen":2000}' >"$dir/body"
  expect_status 200 till pos.example.org
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT worker_complete_event(id,'test') FROM worker_claim_events('central','test',1)") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == t ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  psql -XAt -v ON_ERROR_STOP=1 -c "SELECT t FROM api_kitchen_tickets('central','pos.example.org','clerk',$clerkver,NULL,now()) t WHERE t->>'stage'='queued'" >"$dir/ticket"
  psql -XAt -v ON_ERROR_STOP=1 -v rid=00000000-0000-4000-8000-000000000058 -v pin="$TAUKEI_MTLS_PINS" -f tests/practice-authority.sql >"$dir/second"
  node tests/practice-mixed.mjs "$dir" "$rid"
  # Capture the existing second sale's original queued snapshot; do not make a
  # fourth sale or another open shift for late dispatch.
  late_rid=00000000-0000-4000-8000-000000000058
  late_receipt=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT result->>'receiptId' FROM practice_receipts WHERE request_id='$late_rid'")
  late_order=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (result->>'orderId')::uuid FROM practice_receipts WHERE request_id='$late_rid'")
  late_number=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT order_number FROM orders WHERE id='$late_order'")
  mkdir -p "$dir/late"
  cp "$dir/ticket" "$dir/late/ticket"
  # One plain rice and one with egg. Replay the same tender after losing the response.
  endpoint=/quote
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000059","shiftId":"morning","items":[{"productId":"rice","quantity":1,"modifiers":[]},{"productId":"rice","quantity":1,"modifiers":["egg"]}]}' >"$dir/body"
  expect_status 200 till pos.example.org
  endpoint=/practice
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000059","shiftId":"morning","tenderedSen":2000}' >"$dir/body"
  expect_status 200 till pos.example.org
  cp "$dir/resp" "$dir/mixed-sale"
  expect_status 200 till pos.example.org
  node --input-type=module - "$dir" <<'JS'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
const read=name=>JSON.parse(readFileSync(`${process.argv[2]}/${name}`))
const sale=read('mixed-sale')
assert.deepEqual(read('resp'),sale)
assert.equal(sale.totalSen,1150)
assert.deepEqual(sale.lines.map(line=>line.lineTotalSen),[500,650])
JS
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT worker_complete_event(id,'test') FROM worker_claim_events('central','test',1)") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == t ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  for stage in queued preparing; do
    sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM kitchen_tickets WHERE stage='$stage'") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
    [[ $sql_result == 2 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
    psql -X -v ON_ERROR_STOP=1 -c "SELECT api_advance_kitchen('central','pos.example.org','clerk',$clerkver,NULL,now(),order_id,revision) FROM kitchen_tickets WHERE stage='$stage'"
    # Advance publishes an event per order; project both before reading the next stage.
    for ticket_index in 1 2; do
      sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT worker_complete_event(id,'test') FROM worker_claim_events('central','test',1)") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
      [[ $sql_result == t ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
    done
    if [[ $stage == queued ]]; then
      # The second ticket is now preparing; dispatch must retain its original
      # queued publication and claim exactly once, never the advanced ticket.
      [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT stage||'|'||revision FROM kitchen_tickets WHERE order_id='$late_order'") == preparing\|2 ]]
      psql -XAt -v ON_ERROR_STOP=1 -v rid="$late_rid" -v pin="$TAUKEI_MTLS_PINS" -f tests/practice-authority.sql >"$dir/late/authority"
      endpoint=/dispatch
      printf '{"requestId":"%s","shiftId":"morning","receiptId":"%s"}' "$late_rid" "$late_receipt" >"$dir/body"
      expect_status 200 till pos.example.org
      cp "$dir/resp" "$dir/late/claimed"
      psql -XAt -v ON_ERROR_STOP=1 -c "SELECT jsonb_object_agg(kind,attempt) FROM practice_attempts WHERE request_id='$late_rid'" >"$dir/late/persisted-attempts"
      node tests/practice-late.mjs "$dir/late" morning
      jq -e --arg receipt "$late_receipt" --arg number "$late_number" '.ticket.stage=="queued" and .ticket.revision==1 and .ticket.orderNumber==$number and .ticket.items[0].name=="Rice" and .sale.receiptId==$receipt and (.attempts|length)==2' "$dir/resp" >/dev/null
      [[ $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(claimed_at)||'|'||(SELECT count(*) FROM practice_attempts WHERE request_id='$late_rid') FROM station_print_pairs WHERE request_id='$late_rid'") == 1\|2 ]]
      psql -XAt -v ON_ERROR_STOP=1 -f tests/practice-state.sql >"$dir/late/before-replay"
      expect_status 409 till pos.example.org
      psql -XAt -v ON_ERROR_STOP=1 -f tests/practice-state.sql >"$dir/late/after-replay"
      cmp "$dir/late/before-replay" "$dir/late/after-replay"
      echo "Queued print pair claimed after kitchen advanced to preparing"
    fi
  done
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM kitchen_tickets WHERE stage='ready'") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == 3 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  for count in 23749 23750 23751; do
    verdict=$(psql -XAtq -v ON_ERROR_STOP=1 -v counted="$count" -f tests/practice-count.sql) || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
    echo "Practice drawer $count sen $verdict"
    if [[ $count == 23750 ]]; then
      [[ $verdict == MATCH ]] || { echo "Unexpected drawer verdict: $verdict" >&2; exit 1; }
    else
      [[ $verdict == HOLD ]] || { echo "Unexpected drawer verdict: $verdict" >&2; exit 1; }
    fi
  done
  psql -X -v ON_ERROR_STOP=1 -f tests/practice-close.sql
  endpoint=/practice
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000005","shiftId":"morning","tenderedSen":2000}' >"$dir/body"
  expect_status 403 till pos.example.org
  endpoint=/quote
  printf %s "${cart/000001/000061}" >"$dir/body"
  expect_status 403 till pos.example.org
  endpoint=/receipt
  printf %s "${recover/000001/000058}" >"$dir/body"
  expect_status 200 till pos.example.org
  endpoint=/dispatch
  dispatch_body "$receipt"
  expect_status 403 till pos.example.org
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c 'SELECT count(*),count(claimed_at) FROM station_print_pairs') || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == '3|2' ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  # The inactive-owner close test rotates the session. Exercise both guards.
  cp "$dir/reviewer" "$dir/h"
  inspection receipt "$paper_receipt" complete 401
  reviewer_token
  cp "$dir/reviewer" "$dir/h"
  inspection receipt "$paper_receipt" complete 403
  cp "$dir/cashier" "$dir/h"
  echo "Practice shift closed once, new quotes refused, receipt retained"

  # Keep a fresh shift open for two independent database sessions. The real
  # transaction lock must serialize a sale against explicit closure.
  endpoint=/open
  printf %s "$opening" >"$dir/body"
  expect_status 409 till pos.example.org
  printf %s '{"shiftId":"concurrency","openingSen":0}' >"$dir/body"
  expect_status 200 till pos.example.org
  endpoint=/quote
  for number in 006 007 008 009 010; do
    quoted=${cart/000001/000$number}
    printf %s "${quoted/morning/concurrency}" >"$dir/body"
    expect_status 200 till pos.example.org
  done
  endpoint=/reconcile
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000010","shiftId":"concurrency"}' >"$dir/body"
  expect_status 403 other pos.example.org
  jq -e '.code=="STAFF_FORBIDDEN"' "$dir/resp"
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM practice_abandonments WHERE request_id='00000000-0000-4000-8000-000000000010')||'|'||(SELECT count(*) FROM practice_receipts WHERE request_id='00000000-0000-4000-8000-000000000010')") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == '0|0' ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  timeout -k 5 30 node tests/practice-concurrency.mjs "$dir" central pos.example.org clerk "$clerkver" "$TAUKEI_MTLS_PINS"
  PRACTICE_HARNESS_FAULT=while-blocked timeout -k 5 30 node tests/practice-concurrency.mjs "$dir" central pos.example.org clerk "$clerkver" "$TAUKEI_MTLS_PINS"
  PRACTICE_HARNESS_FAULT=while-blocked-termination timeout -k 5 30 node tests/practice-concurrency.mjs "$dir" central pos.example.org clerk "$clerkver" "$TAUKEI_MTLS_PINS"
  late_abandoned=00000000-0000-4000-8000-000000000007
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM practice_abandonments WHERE request_id='$late_abandoned'") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == 1 ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  paid_request=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT request_id FROM practice_receipts WHERE request_id IN ('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000008','00000000-0000-4000-8000-000000000009') ORDER BY request_id LIMIT 1") || { echo "SQL query failed at line $LINENO" >&2; exit 1; }
  [[ -n $paid_request ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  psql -XAt -v ON_ERROR_STOP=1 -c "SELECT to_jsonb(a) FROM practice_abandonments a WHERE request_id='$late_abandoned'" >"$dir/abandoned-record"
  psql -XAt -v ON_ERROR_STOP=1 -c "SELECT result FROM practice_receipts WHERE request_id='$paid_request'" >"$dir/paid-record"
  psql -XAt -v ON_ERROR_STOP=1 -f tests/practice-state.sql >"$dir/before-late"
  endpoint=/practice
  printf '%s' '{"requestId":"00000000-0000-4000-8000-000000000007","shiftId":"concurrency","tenderedSen":10000}' >"$dir/body"
  expect_status 409 till pos.example.org
  jq -e '.code=="REQUEST_INCOMPLETE"' "$dir/resp"
  psql -XAt -v ON_ERROR_STOP=1 -f tests/practice-state.sql >"$dir/after-late"
  cmp "$dir/before-late" "$dir/after-late"
  # Readback of the settled siblings must return their persisted records and
  # leave every practice, financial and sequence row byte-for-byte unchanged.
  endpoint=/receipt
  printf '{"requestId":"%s","shiftId":"concurrency"}' "$late_abandoned" >"$dir/body"
  expect_status 200 till pos.example.org
  jq -e --arg rid "$late_abandoned" '.installationId=="central" and .outletId=="outlet-central" and .requestId==$rid and .shiftId=="concurrency" and .practice==true and .status=="abandoned"' "$dir/resp" >/dev/null
  printf '{"requestId":"%s","shiftId":"concurrency"}' "$paid_request" >"$dir/body"
  expect_status 200 till pos.example.org
  jq -e --slurpfile expected "$dir/paid-record" '.==$expected[0]' "$dir/resp" >/dev/null
  psql -XAt -v ON_ERROR_STOP=1 -f tests/practice-state.sql >"$dir/after-readback"
  cmp "$dir/before-late" "$dir/after-readback"
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT to_jsonb(a) FROM practice_abandonments a WHERE request_id='$late_abandoned'") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == "$(cat "$dir/abandoned-record")" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  sql_result=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT result FROM practice_receipts WHERE request_id='$paid_request'") || { echo "SQL assertion query failed at line $LINENO" >&2; exit 1; }
  [[ $sql_result == "$(cat "$dir/paid-record")" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
  echo "Practice concurrency, cleanup failure, late denial and settled receipt readback verified without control changes"

  if [[ ${KITCHEN_API_TEST:-} == yes ]]; then
    kitchen_order=$(psql -XAtc "SELECT (pr.result->>'orderId')::uuid FROM practice_receipts pr JOIN outbox_events e ON e.order_id=(pr.result->>'orderId')::uuid AND e.revision=1 AND e.status='pending' JOIN kitchen_tickets k ON k.order_id=e.order_id AND k.revision=0 AND k.stage IS NULL WHERE pr.request_id='$paid_request'")
    [[ -n $kitchen_order ]]
    psql -XAt -v ON_ERROR_STOP=1 -c "SELECT jsonb_build_object('stage',stage,'revision',revision,'eventId',event_id) FROM kitchen_tickets WHERE order_id='$kitchen_order'" | jq -e '.stage==null and .revision==0 and .eventId==null' >/dev/null
    stop_child "$api"
    api=
    start_child api env NODE_ENV=test TAUKEI_CASH_LAB=synthetic TAUKEI_PRACTICE_KITCHEN=enabled AUTH_COOKIE_SECURE=true node apps/api/dist/main.js >"$dir/kitchen.log" 2>&1
    for i in {1..50}; do grep -q api_started "$dir/kitchen.log" && break; sleep .1; done
    grep -q api_started "$dir/kitchen.log"
    DATABASE_URL='postgresql://wrong@localhost/wrong?host=/nonexistent' PGPORT=6543 INSTALLATION_ID=wrong TAUKEI_STAFF_CATALOG=disabled timeout -k 5 30 node tests/practice-kitchen.mjs "$dir" "$PORT" "$kitchen_order"
    echo "Synthetic TLS kitchen profile and event stream verified"
  fi
fi
