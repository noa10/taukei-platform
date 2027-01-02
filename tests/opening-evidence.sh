#!/usr/bin/env bash
set -euo pipefail
# Disposable synthetic-only DB/HTTP check for authenticated opening intent evidence.
unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGOPTIONS PGTARGETSESSIONATTRS TAUKEI_OPENING_EVIDENCE TAUKEI_SYNTHETIC_INTEGRATED TAUKEI_SYNTHETIC_SHIFT_CLOSE
node --test tests/production.test.mjs
export PGPORT=5432 PGUSER="$(id -un)"
umask 077
dir=$(mktemp -d /tmp/opening-evidence.XXXXXXXX)
scratch=$dir
source tests/drill-cleanup.sh
trap 'failed_stop=1; echo "Opening evidence fixture failed at line $LINENO (status $?)" >&2' ERR

initdb -D "$dir/db" -A trust --no-locale -E UTF8 >/dev/null
export PGHOST=$dir PGDATABASE=postgres
start_cluster db "$dir"
psql -Xq -v ON_ERROR_STOP=1 -v site=central -v host=pos.example.org -v merchant="Chef's" \
  -v outlet=Central -v operator_name="Operator One" -f db/bootstrap/outlet.sql
export API_HOST=127.0.0.1
psql -X -v ON_ERROR_STOP=1 <<'SQL'
ALTER ROLE taukei_app LOGIN;
UPDATE installations SET active=true;
INSERT INTO staff(id,display_name,role) VALUES
  ('clerk','Clerk','cashier'),('other-clerk','Other Clerk','cashier');
INSERT INTO outlet_memberships VALUES ('clerk','outlet-central','cashier',true);
INSERT INTO outlets VALUES ('other','merchant-central','Other',true);
SQL
psql -Xq -v ON_ERROR_STOP=1 -f tests/practice-cash.sql
psql -X -v ON_ERROR_STOP=1 -c "GRANT EXECUTE ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) TO taukei_app"

ver=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='clerk'")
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
till_pin=$(openssl x509 -in "$dir/till.crt" -noout -fingerprint -sha256 | cut -d= -f2)
other_pin=$(openssl x509 -in "$dir/other.crt" -noout -fingerprint -sha256 | cut -d= -f2)
psql -X -v ON_ERROR_STOP=1 -v till="$till_pin" -v other="$other_pin" <<'SQL'
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at,enrolled_at,enrolled_by,revoked)
VALUES
  ('central','outlet-central',:'till',decode('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa','hex'),'owner-central',now()+interval '1 day',now(),'owner-central',false),
  ('central','outlet-central',:'other',decode('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb','hex'),'owner-central',now()+interval '1 day',now(),'owner-central',false);
SQL

export NODE_ENV=test TAUKEI_STAFF_CATALOG=enabled TAUKEI_CASH_LAB=synthetic INSTALLATION_ID=central
# Use a fresh loopback-only API port for this private fixture.
export API_ALLOWED_HOSTS=pos.example.org BRAND_NAME=Central
PORT=$(node -e 'const s=require("node:net").createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
export PORT
export AUTH_JWT_SECRET=$(openssl rand -hex 32) AUTH_AUDIENCE=taukei-api AUTH_ISSUER=central-auth
export DATABASE_URL="postgresql://taukei_app@localhost/postgres?host=$dir"
export TAUKEI_MTLS_PINS="$till_pin,$other_pin" TAUKEI_MTLS_KEY="$dir/server.key" \
  TAUKEI_MTLS_CA="$dir/ca.crt" TAUKEI_MTLS_CERT="$dir/server.crt"
sed 's/taukei-local-auth/central-auth/' scripts/token.mjs >"$dir/token.mjs"
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','clerk',$ver))" >"$dir/h"
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','clerk',0))" >"$dir/h-stale"
hfile="$dir/h"

endpoint=""
bodyfile=""
req(){
  local output=${3:-"$dir/resp"}
  OPENING_CERT="$1" OPENING_HOST="$2" OPENING_OUTPUT="$output" OPENING_BODY="$bodyfile" \
  OPENING_ENDPOINT="$endpoint" OPENING_HFILE="$hfile" OPENING_DIR="$dir" \
  node --input-type=module <<'JS'
import {readFileSync, writeFileSync} from "node:fs";
import https from "node:https";
const headers={Host:process.env.OPENING_HOST};
for (const line of readFileSync(process.env.OPENING_HFILE,"utf8").trim().split(/\r?\n/)) {
  const i=line.indexOf(":");
  if (i>0) headers[line.slice(0,i).trim()]=line.slice(i+1).trim();
}
let payload=null;
if (process.env.OPENING_BODY) {
  payload=readFileSync(process.env.OPENING_BODY);
  headers["Content-Type"]="application/json";
  headers["Content-Length"]=String(payload.length);
}
const dir=process.env.OPENING_DIR, cert=process.env.OPENING_CERT;
const request=https.request({
  host:"127.0.0.1", port:Number(process.env.PORT),
  path:"/api/v1/catalog"+process.env.OPENING_ENDPOINT,
  method:payload?"POST":"GET", headers, rejectUnauthorized:true,
  ca:readFileSync(dir+"/ca.crt"), cert:readFileSync(dir+"/"+cert+".crt"), key:readFileSync(dir+"/"+cert+".key"),
}, response => {
  const chunks=[];
  response.on("data", chunk => chunks.push(chunk));
  response.on("end", () => {
    writeFileSync(process.env.OPENING_OUTPUT, Buffer.concat(chunks));
    if (process.env.OPENING_HEADERS_OUT) writeFileSync(process.env.OPENING_HEADERS_OUT, JSON.stringify(response.headers));
    process.stdout.write(String(response.statusCode));
  });
});
request.on("error", error => { console.error(error.message); process.exit(1); });
if (payload) request.write(payload);
request.end();
JS
}
expect_status(){
  local actual
  actual=$(req "$2" "$3" "${4:-}") || { echo "Catalog request failed" >&2; exit 1; }
  echo "catalog$endpoint $2 $3 expected $1 got $actual"
  [[ $actual == "$1" ]] || { echo "Assertion failed at line $LINENO" >&2; exit 1; }
}
wait_for_path(){
  local i
  for i in {1..200}; do [[ -e $1 ]] && return 0; sleep .05; done
  echo "Timed out waiting for $1" >&2; return 1
}
wait_for_lock(){
  local pattern=$1 i n
  for i in {1..200}; do
    n=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM pg_stat_activity waiter WHERE waiter.datname='postgres' AND waiter.wait_event_type='Lock' AND waiter.query LIKE '%$pattern%' AND EXISTS (SELECT FROM pg_stat_activity blocker WHERE blocker.application_name='opening-evidence-blocker' AND blocker.pid=ANY(pg_blocking_pids(waiter.pid)))")
    if [[ ${n:-0} == 1 ]]; then echo "Verified exact blocker/waiter: $pattern"; return 0; fi
    sleep .05
  done
  echo "Timed out waiting for blocked $pattern" >&2; return 1
}
post_json(){
  printf '%s' "$1" >"$2"
  bodyfile=$2
}
# The default-off fixture has no scope route; use the independent enrolled
# identity for the shape check and replace it with the real scope once enabled.
scope_a=$(jq -nc --arg pin "$till_pin" --argjson version "$ver" '{installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin}')
opening_payload(){
  jq -c --argjson scope "${2:-$scope_a}" '. + {expectedScope:$scope}' <<<"$1"
}
post_opening(){
  post_json "$(opening_payload "$1" "${3:-$scope_a}")" "$2"
}
snapshot(){
  psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts), (SELECT count(*) FROM orders), (SELECT count(*) FROM payments), (SELECT count(*) FROM receipts), (SELECT count(*) FROM checkouts)"
}
state_fingerprint(){
  psql -XAt -v ON_ERROR_STOP=1 -v exclude_opening="${1:-false}" -v exclude_staff="${2:-false}" <<'SQL'
SELECT md5(coalesce((SELECT string_agg(t, '|' ORDER BY name) FROM (
  SELECT c.relname AS name,
    (xpath('/row/md5/text()', query_to_xml(format('SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY to_jsonb(x)::text), ''[]'')::text) AS md5 FROM public.%I x', c.relname), false, true, '')))[1]::text AS t
  FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='r'
    AND (NOT :'exclude_opening'::boolean OR c.relname NOT IN ('shifts','practice_opening_intents'))
    AND (NOT :'exclude_staff'::boolean OR c.relname <> 'staff') ORDER BY c.relname
) s), 'empty')) || '#' || coalesce((SELECT string_agg(c.relname||'='||coalesce((xpath('/row/last_value/text()', query_to_xml(format('SELECT last_value, is_called FROM public.%I', c.relname), false, true, '')))[1]::text,'null')||'/'||coalesce((xpath('/row/is_called/text()', query_to_xml(format('SELECT last_value, is_called FROM public.%I', c.relname), false, true, '')))[1]::text,'null'), ',' ORDER BY c.relname) FROM pg_class c WHERE c.relnamespace='public'::regnamespace AND c.relkind='S'), '');
SQL
}
assert_committed(){
  local file=$1 intent=$2 shift=$3 amount=$4 status=$5 version=${6:-$ver} openedAt
  openedAt=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT to_json(opened_at)#>>'{}' FROM practice_opening_intents WHERE site_id='central' AND intent_id='$intent' AND decision='COMMITTED' AND committed_shift_id='$shift' AND shift_id='$shift' AND outlet_id='outlet-central' AND staff_id='clerk' AND session_version=$version AND device_fingerprint='$till_pin' AND opening_sen=$amount")
  [[ -n $openedAt ]] || { echo "Missing committed evidence for $intent" >&2; exit 1; }
  jq -e --arg openedAt "$openedAt" --argjson version "$version" --arg pin "$till_pin" --arg id "$intent" --arg shift "$shift" --arg status "$status" --argjson amount "$amount" '.=={installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin,intentId:$id,shiftId:$shift,openingSen:$amount,openedAt:$openedAt,practice:true,decision:"COMMITTED",status:$status}' "$file" >/dev/null
}
assert_fenced(){
  local file=$1 intent=$2 shift=$3 amount=$4 openedAt
  openedAt=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT to_json(opened_at)#>>'{}' FROM practice_opening_intents WHERE site_id='central' AND intent_id='$intent' AND decision='FENCED_NO_OPENING' AND committed_shift_id IS NULL AND shift_id='$shift' AND outlet_id='outlet-central' AND staff_id='clerk' AND session_version=$ver AND device_fingerprint='$till_pin' AND opening_sen=$amount")
  [[ -n $openedAt ]] || { echo "Missing fence evidence for $intent" >&2; exit 1; }
  jq -e --arg openedAt "$openedAt" --argjson version "$ver" --arg pin "$till_pin" --arg id "$intent" --arg shift "$shift" --argjson amount "$amount" '.=={installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin,intentId:$id,shiftId:$shift,openingSen:$amount,openedAt:$openedAt,practice:true,decision:"FENCED_NO_OPENING",status:"FENCED_NO_OPENING"}' "$file" >/dev/null
}
start_api(){
  local log=$1; shift
  start_child api env "$@" node apps/api/dist/main.js >"$log" 2>&1
  local i
  for i in {1..100}; do grep -q api_started "$log" && break; sleep .1; done
  if ! grep -q api_started "$log"; then echo "API failed to start" >&2; cat "$log" >&2; exit 1; fi
}
stop_api(){
  stop_child "$api"
  api=
}
ready_status(){
  READY_HOST="${1:-pos.example.org}" READY_DIR="$dir" node --input-type=module <<'JS'
import {readFileSync} from "node:fs";
import https from "node:https";
const dir=process.env.READY_DIR;
const request=https.request({
  host:"127.0.0.1", port:Number(process.env.PORT), path:"/api/v1/health/ready",
  method:"GET", headers:{Host:process.env.READY_HOST}, rejectUnauthorized:true,
  ca:readFileSync(dir+"/ca.crt"), cert:readFileSync(dir+"/till.crt"), key:readFileSync(dir+"/till.key"),
}, response => {
  response.resume();
  response.on("end", () => process.stdout.write(String(response.statusCode)));
});
request.on("error", error => { console.error(error.message); process.exit(1); });
request.end();
JS
}
expect_ready(){
  local actual
  actual=$(ready_status "${2:-pos.example.org}") || { echo "Readiness request failed" >&2; exit 1; }
  echo "health/ready expected $1 got $actual"
  [[ $actual == "$1" ]] || { failed_stop=1; echo "Readiness assertion failed at line $LINENO" >&2; exit 1; }
}

# Default-off: opening evidence endpoints are absent while the old open flow works.
start_api "$dir/api-off.log"
expect_ready 200
endpoint=/opening
post_opening '{"intentId":"00000000-0000-4000-8000-000000000001","shiftId":"off-shift","openingSen":100}' "$dir/off.json"
expect_status 404 till pos.example.org "$dir/off-resp"
endpoint=/opening/lookup
expect_status 404 till pos.example.org "$dir/off-lookup-resp"
endpoint=/opening/reconcile
expect_status 404 till pos.example.org "$dir/off-reconcile-resp"
endpoint=/opening/scope
bodyfile=""
expect_status 404 till pos.example.org "$dir/off-scope-resp"
endpoint=/open
post_json '{"shiftId":"off-legacy","openingSen":100}' "$dir/legacy.json"
expect_status 200 till pos.example.org "$dir/legacy-resp"
jq -e '.=={installationId:"central",outletId:"outlet-central",shiftId:"off-legacy",openingSen:100,practice:true,status:"open"}' "$dir/legacy-resp" >/dev/null
stop_api
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='off-legacy'"
# Replace the baseline practice authority with the opening-evidence authority.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP FUNCTION practice_cash(text,text,text,integer,text,text,jsonb);
DROP TABLE practice_inspections, practice_witnesses, practice_attempts, practice_abandonments, practice_receipts CASCADE;
SQL
psql -Xq -v ON_ERROR_STOP=1 -f tests/practice-cash-opening.sql

# Enabled: concurrent exact replays must serialize to one shift and one intent.
start_api "$dir/api.log" TAUKEI_OPENING_EVIDENCE=enabled
expect_ready 200

# Opening scope read: exact bound fields derived from the current auth context;
# read-only with no locks or writes.
state_before=$(state_fingerprint)
endpoint=/opening/scope
bodyfile=""
OPENING_HEADERS_OUT="$dir/scope-headers.json" expect_status 200 till pos.example.org "$dir/scope.json"
jq -e --argjson version "$ver" --arg pin "$till_pin" '.=={schemaVersion:1,installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin,openingEvidenceEligible:true}' "$dir/scope.json" >/dev/null
jq -e '.["cache-control"]=="no-store"' "$dir/scope-headers.json" >/dev/null
jq -e 'keys|sort==["deviceFingerprint","installationId","openingEvidenceEligible","outletId","schemaVersion","sessionVersion","staffId"]' "$dir/scope.json" >/dev/null
for i in 1 2 3; do expect_status 200 till pos.example.org "$dir/scope-repeat-$i.json"; done
cmp "$dir/scope.json" "$dir/scope-repeat-1.json"
[[ $(state_fingerprint) == "$state_before" ]] || { echo "Opening scope read mutated business rows or sequences" >&2; exit 1; }
expect_status 200 other pos.example.org "$dir/scope-other.json"
jq -e --argjson version "$ver" --arg pin "$other_pin" '.=={schemaVersion:1,installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin,openingEvidenceEligible:true}' "$dir/scope-other.json" >/dev/null
scope_a=$(jq -c 'del(.schemaVersion,.openingEvidenceEligible)' "$dir/scope.json")
scope_other=$(jq -c 'del(.schemaVersion,.openingEvidenceEligible)' "$dir/scope-other.json")
# Wrong role (active owner) and staff without outlet membership are denied.
ownerver=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='owner-central'")
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','owner-central',$ownerver))" >"$dir/h-owner"
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','other-clerk',$ver))" >"$dir/h-otherclerk"
hfile="$dir/h-owner"
expect_status 403 till pos.example.org "$dir/scope-owner.json"
hfile="$dir/h-otherclerk"
expect_status 403 till pos.example.org "$dir/scope-otherclerk.json"
# Stale session version and expired bearer are denied.
hfile="$dir/h-stale"
expect_status 401 till pos.example.org "$dir/scope-stale.json"
node --input-type=module -e "import {createHmac} from 'node:crypto';const b=v=>Buffer.from(JSON.stringify(v)).toString('base64url');const now=Math.floor(Date.now()/1000);const d=b({alg:'HS256',typ:'JWT'})+'.'+b({sub:'clerk',iss:'central-auth',aud:'taukei-api',sv:$ver,iat:now-7200,exp:now-3600,inst:'central'});console.log('Authorization: Bearer '+d+'.'+createHmac('sha256',process.env.AUTH_JWT_SECRET).update(d).digest('base64url'))" >"$dir/h-expired"
hfile="$dir/h-expired"
expect_status 401 till pos.example.org "$dir/scope-expired.json"
# Wrong host is rejected by the SQL authority's own host guard (HTTPS client pins the certificate hostname).
hfile="$dir/h"
if psql -XAt -v ON_ERROR_STOP=1 -c "SELECT practice_cash('central','wrong.example.org','clerk',$ver,'$till_pin','opening-scope','{}'::jsonb)" >"$dir/scope-host.out" 2>"$dir/scope-host.err"; then echo "Wrong host scope succeeded" >&2; exit 1; fi
grep -q STAFF_FORBIDDEN "$dir/scope-host.err" || { echo "Wrong host scope error unexpected: $(cat "$dir/scope-host.err")" >&2; exit 1; }
# Witness device is excluded.
psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO practice_witnesses(site_id,fingerprint) VALUES('central','$other_pin')"
expect_status 403 other pos.example.org "$dir/scope-witness.json"
psql -X -v ON_ERROR_STOP=1 -c "DELETE FROM practice_witnesses WHERE site_id='central' AND fingerprint='$other_pin'"
# Revoked device is denied; restored device works again.
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true WHERE site_id='central' AND fingerprint='$till_pin'"
expect_status 403 till pos.example.org "$dir/scope-revoked-device.json"
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE site_id='central' AND fingerprint='$till_pin'"
expect_status 200 till pos.example.org "$dir/scope-restored-device.json"
# Wrong site and non-empty arguments are denied directly by the SQL authority.
if psql -XAt -v ON_ERROR_STOP=1 -c "SELECT practice_cash('other','pos.example.org','clerk',$ver,'$till_pin','opening-scope','{}'::jsonb)" >"$dir/scope-site.out" 2>"$dir/scope-site.err"; then echo "Wrong site scope succeeded" >&2; exit 1; fi
if psql -XAt -v ON_ERROR_STOP=1 -c "SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening-scope','{\"shiftId\":\"x\"}'::jsonb)" >"$dir/scope-args.out" 2>"$dir/scope-args.err"; then echo "Non-empty scope args succeeded" >&2; exit 1; fi
[[ $(state_fingerprint) == "$state_before" ]] || { echo "Denied scope attempts mutated business rows or sequences" >&2; exit 1; }

# A correct scope is a precondition for all three typed routes, not authority.
# B is independently observed eligible above; A's intent must never follow B.
binding='{"intentId":"0a000000-0000-4000-8000-000000000001","shiftId":"scope-binding","openingSen":4200}'
bound=$(opening_payload "$binding")
binding_before=$(state_fingerprint)
for endpoint in /opening /opening/lookup /opening/reconcile; do
  post_json "$bound" "$dir/scope-binding-request.json"
  expect_status 403 other pos.example.org "$dir/scope-binding-denied.json"
  jq -e '.code=="STAFF_FORBIDDEN"' "$dir/scope-binding-denied.json" >/dev/null
  for change in '.expectedScope.installationId="other"' '.expectedScope.outletId="other"' \
    '.expectedScope.staffId="other-clerk"' '.expectedScope.sessionVersion+=1' \
    '.expectedScope.deviceFingerprint=$pin'; do
    post_json "$(jq -c --arg pin "$other_pin" "$change" <<<"$bound")" "$dir/scope-binding-request.json"
    expect_status 403 till pos.example.org "$dir/scope-binding-denied.json"
    jq -e '.code=="STAFF_FORBIDDEN"' "$dir/scope-binding-denied.json" >/dev/null
  done
  for change in 'del(.expectedScope)' '.expectedScope=null' '.expectedScope=[]' \
    'del(.expectedScope.staffId)' '.expectedScope.openingEvidenceEligible=true' \
    '.expectedScope.installationId=""' '.expectedScope.outletId=42' \
    '.expectedScope.sessionVersion="1"' '.expectedScope.sessionVersion=0' \
    '.expectedScope.sessionVersion=1.5' '.expectedScope.sessionVersion=2147483648' \
    '.expectedScope.deviceFingerprint="bad-pin"'; do
    post_json "$(jq -c "$change" <<<"$bound")" "$dir/scope-binding-request.json"
    expect_status 400 till pos.example.org "$dir/scope-binding-malformed.json"
    jq -e '.code=="INVALID_REQUEST"' "$dir/scope-binding-malformed.json" >/dev/null
  done
  [[ $(state_fingerprint) == "$binding_before" ]] || { echo "Scope refusal changed rows or sequences: $endpoint" >&2; exit 1; }
done
# Direct runtime calls must fail even if an HTTP validator is bypassed.
for op in opening opening-lookup opening-reconcile; do
  for bad in "$binding" "$(jq -c --arg pin "$other_pin" '.expectedScope.deviceFingerprint=$pin' <<<"$bound")" \
    "$(jq -c '.expectedScope.extra=true' <<<"$bound")"; do
    if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','$op','$bad'::jsonb)" >"$dir/scope-binding-db.out" 2>"$dir/scope-binding-db.err"; then
      echo "Direct mismatched/malformed scope unexpectedly accepted: $op" >&2; exit 1
    fi
    grep -q STAFF_FORBIDDEN "$dir/scope-binding-db.err"
  done
done
[[ $(state_fingerprint) == "$binding_before" ]] || { echo "Direct scope refusal changed rows or sequences" >&2; exit 1; }

# Across ordinary opening/fence/recovery operations, only shifts and intent
# rows may change. Retain a digest of every other public table and all sequences.
control_before=$(state_fingerprint true)
intentA=11111111-1111-4111-8111-111111111111
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000}" "$dir/body-a"
endpoint=/opening
( req till pos.example.org "$dir/a1.json" ) >"$dir/a1.status" & p1=$!
( req till pos.example.org "$dir/a2.json" ) >"$dir/a2.status" & p2=$!
wait "$p1"; wait "$p2"
[[ $(cat "$dir/a1.status") == 200 && $(cat "$dir/a2.status") == 200 ]] || {
  echo "Expected both exact opening replays to succeed: $(cat "$dir/a1.status") $(cat "$dir/a2.status")" >&2; exit 1; }
cmp "$dir/a1.json" "$dir/a2.json"
assert_committed "$dir/a1.json" "$intentA" shift-a 20000 open
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='shift-a' AND staff_id='clerk' AND outlet_id='outlet-central' AND opening_float_sen=20000 AND closed_at IS NULL), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentA' AND site_id='central' AND decision='COMMITTED' AND canonical_shift IS NOT NULL AND shift_id='shift-a' AND committed_shift_id='shift-a' AND staff_id='clerk' AND outlet_id='outlet-central' AND session_version=$ver AND device_fingerprint='$till_pin' AND opening_sen=20000), (SELECT count(*) FROM practice_opening_intents i JOIN shifts s ON s.id=i.committed_shift_id WHERE i.intent_id='$intentA' AND s.opened_at=i.opened_at)")
[[ $state == '1|1|1' ]] || { echo "Unexpected committed opening state: $state" >&2; exit 1; }

endpoint=/opening/lookup
expect_status 200 till pos.example.org "$dir/lookup-a.json"
assert_committed "$dir/lookup-a.json" "$intentA" shift-a 20000 open
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-other\",\"openingSen\":20000}" "$dir/mismatch-shift.json"
expect_status 409 till pos.example.org "$dir/mismatch-shift-resp"
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20001}" "$dir/mismatch-amount.json"
expect_status 409 till pos.example.org "$dir/mismatch-amount-resp"
# With its own correct current scope, the other device cannot read or mutate
# the historical intent, as before. (With A's expected scope it gets 403.)
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000}" "$dir/other-intent.json" "$scope_other"
expect_status 409 other pos.example.org "$dir/lookup-other-resp"
endpoint=/opening
expect_status 409 other pos.example.org "$dir/open-other-resp"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='shift-a' AND staff_id='clerk' AND closed_at IS NULL), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentA')")
[[ $state == '1|1' ]] || { echo "Denied device identity changed state: $state" >&2; exit 1; }
# Stale staff session version is rejected before any lookup result.
hfile="$dir/h-stale"
endpoint=/opening/lookup
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000}" "$dir/body-a"
expect_status 401 till pos.example.org "$dir/lookup-stale-resp"
hfile="$dir/h"
# Malformed opening requests fail validation without touching state.
endpoint=/opening
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000.5}" "$dir/bad-float.json"
expect_status 400 till pos.example.org "$dir/bad-float-resp"
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000,\"extra\":1}" "$dir/bad-extra.json"
expect_status 400 till pos.example.org "$dir/bad-extra-resp"
post_json "{\"shiftId\":\"shift-a\",\"openingSen\":20000}" "$dir/bad-missing.json"
expect_status 400 till pos.example.org "$dir/bad-missing-resp"

# Closed lookup reports CLOSED; exact opening replay does not reopen.
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='shift-a'"
endpoint=/opening/lookup
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000}" "$dir/body-a"
expect_status 200 till pos.example.org "$dir/lookup-closed.json"
assert_committed "$dir/lookup-closed.json" "$intentA" shift-a 20000 closed
endpoint=/opening
expect_status 409 till pos.example.org "$dir/reopen-resp"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT closed_at IS NOT NULL FROM shifts WHERE id='shift-a'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentA')")
[[ $state == 't|1' ]] || { echo "Closed replay changed state: $state" >&2; exit 1; }

# An existing open shift for this cashier under another ID blocks a new opening.
intentF=66666666-6666-4666-8666-666666666666
intentG=88888888-8888-4888-8888-888888888888
endpoint=/opening
post_opening "{\"intentId\":\"$intentF\",\"shiftId\":\"shift-f\",\"openingSen\":31000}" "$dir/body-f"
expect_status 200 till pos.example.org "$dir/f.json"
post_opening "{\"intentId\":\"$intentG\",\"shiftId\":\"shift-g\",\"openingSen\":31000}" "$dir/body-g"
expect_status 409 till pos.example.org "$dir/g-conflict.json"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id IN ('shift-f','shift-g')), (SELECT count(*) FROM practice_opening_intents WHERE intent_id IN ('$intentF','$intentG')), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentG')")
[[ $state == '1|1|0' ]] || { echo "Unexpected open-shift conflict state: $state" >&2; exit 1; }
if psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id) VALUES('direct-dup','clerk',clock_timestamp(),100,'outlet-central')" >"$dir/direct-dup.out" 2>"$dir/direct-dup.err"; then
  echo "Direct duplicate live shift insert succeeded" >&2; exit 1
fi
grep -q 'practice_one_live_shift_per_cashier' "$dir/direct-dup.err"
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='shift-f'"

# A different-owned open shift with the requested ID is unresolved, not absent.
psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id) VALUES('other-owned','other-clerk',clock_timestamp(),100,'outlet-central')"
intentH=99999999-9999-4999-8999-999999999999
post_opening "{\"intentId\":\"$intentH\",\"shiftId\":\"other-owned\",\"openingSen\":100}" "$dir/body-h"
expect_status 409 till pos.example.org "$dir/h-conflict.json"
endpoint=/opening/lookup
expect_status 409 till pos.example.org "$dir/h-lookup.json"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentH'), (SELECT count(*) FROM shifts WHERE id='other-owned' AND staff_id='other-clerk' AND closed_at IS NULL)")
[[ $state == '0|1' ]] || { echo "Different-owned shift was changed: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='other-owned'"

# Barrier: blocker opening rolls back; exact waiter proceeds and commits once.
intentI=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
endpoint=/opening
post_opening "{\"intentId\":\"$intentI\",\"shiftId\":\"shift-i\",\"openingSen\":40000}" "$dir/body-i"
cat >"$dir/blocker-rollback.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening','{"intentId":"$intentI","shiftId":"shift-i","openingSen":40000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
ROLLBACK;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-rollback.sql" >"$dir/blocker-rollback.log" 2>&1
wait_for_path "$dir/blocker-held"
( req till pos.example.org "$dir/i.json" ) >"$dir/i.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/i.status") == 200 ]] || { echo "Rollback waiter status: $(cat "$dir/i.status")" >&2; exit 1; }
assert_committed "$dir/i.json" "$intentI" shift-i 40000 open
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='shift-i'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentI')")
[[ $state == '1|1' ]] || { echo "Unexpected rollback barrier state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='shift-i'"

# Barrier: blocker opening commits; exact waiter observes the committed intent.
intentJ=abababab-abab-4bab-8bab-abababababab
post_opening "{\"intentId\":\"$intentJ\",\"shiftId\":\"shift-j\",\"openingSen\":41000}" "$dir/body-j"
cat >"$dir/blocker-commit.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening','{"intentId":"$intentJ","shiftId":"shift-j","openingSen":41000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-commit.sql" >"$dir/blocker-commit.log" 2>&1
wait_for_path "$dir/blocker-held"
( req till pos.example.org "$dir/j.json" ) >"$dir/j.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/j.status") == 200 ]] || { echo "Commit waiter status: $(cat "$dir/j.status")" >&2; exit 1; }
assert_committed "$dir/j.json" "$intentJ" shift-j 41000 open
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='shift-j'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentJ')")
[[ $state == '1|1' ]] || { echo "Unexpected commit barrier state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='shift-j'"

# Barrier: revocation commits first; blocked opening fails closed with no shift.
intentK=acacacac-acac-4cac-8cac-acacacacacac
post_opening "{\"intentId\":\"$intentK\",\"shiftId\":\"shift-k\",\"openingSen\":42000}" "$dir/body-k"
cat >"$dir/blocker-revoke.sql" <<SQL
BEGIN;
UPDATE station_devices SET revoked=true WHERE site_id='central' AND fingerprint='$till_pin';
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-revoke.sql" >"$dir/blocker-revoke.log" 2>&1
wait_for_path "$dir/blocker-held"
( req till pos.example.org "$dir/k.json" ) >"$dir/k.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/k.status") == 403 ]] || { echo "Revocation waiter status: $(cat "$dir/k.status")" >&2; exit 1; }
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='shift-k'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentK')")
[[ $state == '0|0' ]] || { echo "Revocation barrier committed opening: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE site_id='central' AND fingerprint='$till_pin'"

# Barrier: opening commits first; concurrent revocation waits for the device lock.
intentL=adadadad-adad-4dad-8dad-adadadadadad
post_opening "{\"intentId\":\"$intentL\",\"shiftId\":\"shift-l\",\"openingSen\":43000}" "$dir/body-l"
cat >"$dir/blocker-open.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening','{"intentId":"$intentL","shiftId":"shift-l","openingSen":43000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-open.sql" >"$dir/blocker-open.log" 2>&1
wait_for_path "$dir/blocker-held"
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true WHERE site_id='central' AND fingerprint='$till_pin'" >"$dir/revoke-waiter.log" 2>&1 & rev=$!
wait_for_lock station_devices
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$rev"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='shift-l'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentL'), (SELECT revoked FROM station_devices WHERE site_id='central' AND fingerprint='$till_pin')")
[[ $state == '1|1|t' ]] || { echo "Unexpected opening-first revocation state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE site_id='central' AND fingerprint='$till_pin'"
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='shift-l'"

# Concurrent different intent IDs for one cashier: one wins, the other fails closed.
intentB=bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb
intentC=cccccccc-cccc-4ccc-8ccc-cccccccccccc
endpoint=/opening
post_opening "{\"intentId\":\"$intentB\",\"shiftId\":\"shift-b\",\"openingSen\":21000}" "$dir/body-b"
( req till pos.example.org "$dir/b.json" ) >"$dir/b.status" & p1=$!
post_opening "{\"intentId\":\"$intentC\",\"shiftId\":\"shift-c\",\"openingSen\":21000}" "$dir/body-c"
( req till pos.example.org "$dir/c.json" ) >"$dir/c.status" & p2=$!
wait "$p1"; wait "$p2"
pair=$(cat "$dir/b.status" "$dir/c.status")
[[ $pair == 200409 || $pair == 409200 ]] || { echo "Unexpected concurrent different-intent statuses: $pair" >&2; exit 1; }
if [[ $pair == 200409 ]]; then winner=shift-b; winintent=$intentB; winfile=$dir/b.json; else winner=shift-c; winintent=$intentC; winfile=$dir/c.json; fi
assert_committed "$winfile" "$winintent" "$winner" 21000 open
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id IN ('shift-b','shift-c')), (SELECT count(*) FROM practice_opening_intents WHERE intent_id IN ('$intentB','$intentC')), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$winintent' AND shift_id='$winner')")
[[ $state == '1|1|1' ]] || { echo "Unexpected different-intent race state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id IN ('shift-b','shift-c') AND closed_at IS NULL"

# Concurrent same intent ID with different payloads: one wins, other conflicts.
intentD=dddddddd-dddd-4ddd-8ddd-dddddddddddd
post_opening "{\"intentId\":\"$intentD\",\"shiftId\":\"shift-d\",\"openingSen\":30000}" "$dir/body-d"
( req till pos.example.org "$dir/d.json" ) >"$dir/d.status" & p1=$!
post_opening "{\"intentId\":\"$intentD\",\"shiftId\":\"shift-e\",\"openingSen\":30001}" "$dir/body-e"
( req till pos.example.org "$dir/e.json" ) >"$dir/e.status" & p2=$!
wait "$p1"; wait "$p2"
pair=$(cat "$dir/d.status" "$dir/e.status")
[[ $pair == 200409 || $pair == 409200 ]] || { echo "Unexpected concurrent payload-conflict statuses: $pair" >&2; exit 1; }
if [[ $pair == 200409 ]]; then winner=shift-d; amount=30000; winfile=$dir/d.json; else winner=shift-e; amount=30001; winfile=$dir/e.json; fi
assert_committed "$winfile" "$intentD" "$winner" "$amount" open
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id IN ('shift-d','shift-e')), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentD'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentD' AND shift_id='$winner' AND opening_sen=$amount)")
[[ $state == '1|1|1' ]] || { echo "Unexpected payload-conflict race state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id IN ('shift-d','shift-e') AND closed_at IS NULL"

# Legacy open still works while evidence is enabled, but cannot be adopted or looked up.
endpoint=/open
post_json '{"shiftId":"legacy-live","openingSen":100}' "$dir/legacy-live.json"
expect_status 200 till pos.example.org "$dir/legacy-live-resp"
jq -e '.=={installationId:"central",outletId:"outlet-central",shiftId:"legacy-live",openingSen:100,practice:true,status:"open"}' "$dir/legacy-live-resp" >/dev/null
intentE=eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee
endpoint=/opening
post_opening "{\"intentId\":\"$intentE\",\"shiftId\":\"legacy-live\",\"openingSen\":100}" "$dir/legacy-conflict.json"
expect_status 409 till pos.example.org "$dir/legacy-conflict-resp"
endpoint=/opening/lookup
expect_status 409 till pos.example.org "$dir/legacy-lookup-resp"
post_opening "{\"intentId\":\"ffffffff-ffff-4fff-8fff-ffffffffffff\",\"shiftId\":\"legacy-live\",\"openingSen\":100}" "$dir/missing.json"
expect_status 409 till pos.example.org "$dir/missing-resp"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM practice_opening_intents WHERE intent_id IN ('$intentE','ffffffff-ffff-4fff-8fff-ffffffffffff')), (SELECT count(*) FROM shifts WHERE id='legacy-live' AND staff_id='clerk' AND closed_at IS NULL)")
[[ $state == '0|1' ]] || { echo "Legacy conflict changed state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='legacy-live'"

# Ambiguous historical legacy shift: mixed-case stored ID must not be adopted,
# fenced, or shadowed by a case-variant opening through any path.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id,closed_at)
VALUES ('Legacy-Alias','clerk',clock_timestamp()-interval '1 second',110,'outlet-central',clock_timestamp());
SQL
aliasIntentA=11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa
aliasIntentB=22222222-aaaa-4aaa-8aaa-aaaaaaaaaaaa
endpoint=/opening
post_opening "{\"intentId\":\"$aliasIntentA\",\"shiftId\":\"legacy-alias\",\"openingSen\":110}" "$dir/alias-open.json"
expect_status 409 till pos.example.org "$dir/alias-open-resp"
endpoint=/opening/reconcile
post_opening "{\"intentId\":\"$aliasIntentB\",\"shiftId\":\"LEGACY-ALIAS\",\"openingSen\":110}" "$dir/alias-reconcile.json"
expect_status 409 till pos.example.org "$dir/alias-reconcile-resp"
endpoint=/opening/lookup
post_opening "{\"intentId\":\"$aliasIntentA\",\"shiftId\":\"legacy-alias\",\"openingSen\":110}" "$dir/alias-lookup.json"
expect_status 409 till pos.example.org "$dir/alias-lookup-resp"
endpoint=/open
post_json '{"shiftId":"legacy-alias","openingSen":110}' "$dir/alias-legacy.json"
expect_status 409 till pos.example.org "$dir/alias-legacy-resp"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM practice_opening_intents WHERE intent_id IN ('$aliasIntentA','$aliasIntentB')), (SELECT count(*) FROM shifts WHERE lower(id)='legacy-alias' AND id='Legacy-Alias' AND closed_at IS NOT NULL), (SELECT count(*) FROM shifts WHERE lower(id)='legacy-alias')")
[[ $state == '0|1|1' ]] || { failed_stop=1; echo "Legacy case alias changed state: $state" >&2; psql -X -v ON_ERROR_STOP=1 -c "SELECT intent_id, decision, shift_id, opening_sen FROM practice_opening_intents WHERE intent_id IN ('$aliasIntentA','$aliasIntentB')" >&2; exit 1; }

# Database identity checks: forged rows with mismatched staff, outlet, or session version.
psql -X -v ON_ERROR_STOP=1 -v till="$till_pin" <<'SQL'
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id,closed_at) VALUES
  ('forged-staff','other-clerk',clock_timestamp()-interval '1 second',100,'outlet-central',clock_timestamp()),
  ('forged-outlet','clerk',clock_timestamp()-interval '1 second',100,'other',clock_timestamp()),
  ('forged-session','clerk',clock_timestamp()-interval '1 second',100,'outlet-central',clock_timestamp());
INSERT INTO practice_opening_intents(site_id,intent_id,outlet_id,staff_id,session_version,device_fingerprint,decision,canonical_shift,shift_id,committed_shift_id,opening_sen,opened_at)
SELECT 'central', v.intent_id::uuid, v.outlet_id, v.staff_id, v.sv, :'till', 'COMMITTED',
  'central:canonical-shift:'||v.outlet_id||':'||v.staff_id||':'||lower(v.shift_id), v.shift_id, v.shift_id, 100, s.opened_at
FROM (VALUES
  ('22222222-2222-4222-8222-222222222222','outlet-central','other-clerk',1,'forged-staff'),
  ('33333333-3333-4333-8333-333333333333','other','clerk',1,'forged-outlet'),
  ('44444444-4444-4444-8444-444444444444','outlet-central','clerk',2,'forged-session')
) v(intent_id,outlet_id,staff_id,sv,shift_id)
JOIN shifts s ON s.id=v.shift_id;
SQL
endpoint=/opening/lookup
post_opening '{"intentId":"22222222-2222-4222-8222-222222222222","shiftId":"forged-staff","openingSen":100}' "$dir/forged-staff.json"
expect_status 409 till pos.example.org "$dir/forged-staff-resp"
post_opening '{"intentId":"33333333-3333-4333-8333-333333333333","shiftId":"forged-outlet","openingSen":100}' "$dir/forged-outlet.json"
expect_status 409 till pos.example.org "$dir/forged-outlet-resp"
post_opening '{"intentId":"44444444-4444-4444-8444-444444444444","shiftId":"forged-session","openingSen":100}' "$dir/forged-session.json"
expect_status 409 till pos.example.org "$dir/forged-session-resp"
# Existing denied identity and absent intent are indistinguishable (no existence oracle).
post_opening '{"intentId":"55555555-0000-4000-8000-000000000055","shiftId":"forged-staff","openingSen":100}' "$dir/missing-oracle.json"
expect_status 409 till pos.example.org "$dir/missing-oracle-resp"
cmp "$dir/forged-staff-resp" "$dir/missing-oracle-resp"
endpoint=/open
# Legacy unbound records cannot be adopted through any new disposition path.
post_json '{"shiftId":"forged-outlet","openingSen":100}' "$dir/legacy-forged.json"
expect_status 409 till pos.example.org "$dir/legacy-forged-resp"
# Direct database call with a different installation fails closed.
if psql -XAt -v ON_ERROR_STOP=1 -c "SELECT practice_cash('other','pos.example.org','clerk',1,'$till_pin','opening-lookup','{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000,\"expectedScope\":$scope_a}'::jsonb)" >"$dir/installation.out" 2>"$dir/installation.err"; then
  echo "Expected foreign installation lookup to fail" >&2; exit 1
fi
grep -q 'STAFF_FORBIDDEN' "$dir/installation.err"

# No direct table mutation grants, and committed evidence is immutable even for the owner.
priv=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT has_table_privilege('taukei_app','public.practice_opening_intents','INSERT'), has_table_privilege('taukei_app','public.practice_opening_intents','UPDATE'), has_table_privilege('taukei_app','public.practice_opening_intents','DELETE'), has_table_privilege('taukei_app','public.practice_opening_intents','TRUNCATE'), has_function_privilege('taukei_app','public.practice_cash(text,text,text,integer,text,text,jsonb)','EXECUTE'), has_function_privilege('taukei_app','public.practice_opening_intent_immutable()','EXECUTE')")
[[ $priv == 'f|f|f|f|t|f' ]] || { echo "Unexpected privileges: $priv" >&2; exit 1; }
if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 -c "INSERT INTO practice_opening_intents(site_id,intent_id,outlet_id,staff_id,session_version,device_fingerprint,decision,canonical_shift,shift_id,committed_shift_id,opening_sen,opened_at) VALUES('central','77777777-7777-4777-8777-777777777777','outlet-central','clerk',1,'$till_pin','FENCED_NO_OPENING','direct-forge','forged-staff',NULL,100,clock_timestamp())" >"$dir/direct.out" 2>"$dir/direct.err"; then
  echo "Runtime role inserted opening evidence directly" >&2; exit 1
fi
grep -q 'permission denied' "$dir/direct.err"
if psql -X -v ON_ERROR_STOP=1 -c "UPDATE practice_opening_intents SET opening_sen=20001 WHERE site_id='central' AND intent_id='$intentA'" >"$dir/immutable-update.out" 2>"$dir/immutable-update.err"; then
  echo "Opening evidence update succeeded" >&2; exit 1
fi
grep -q 'Opening intent evidence is immutable' "$dir/immutable-update.err"
if psql -X -v ON_ERROR_STOP=1 -c "DELETE FROM practice_opening_intents WHERE site_id='central' AND intent_id='$intentA'" >"$dir/immutable-delete.out" 2>"$dir/immutable-delete.err"; then
  echo "Opening evidence delete succeeded" >&2; exit 1
fi
grep -q 'Opening intent evidence is immutable' "$dir/immutable-delete.err"

# Fence-first: immutable FENCED_NO_OPENING reserves original intent and canonical shift.
intentP1=10000000-0000-4000-8000-000000000001
endpoint=/opening/reconcile
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1\",\"openingSen\":50000}" "$dir/body-p1"
before=$(snapshot)
expect_status 200 till pos.example.org "$dir/reconcile-p1.json"
assert_fenced "$dir/reconcile-p1.json" "$intentP1" fence-p1 50000
after=$(snapshot)
[[ $before == "$after" ]] || { echo "Fence changed financial/shift snapshot: $before -> $after" >&2; exit 1; }
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='fence-p1' OR (staff_id='clerk' AND outlet_id='outlet-central' AND closed_at IS NULL)), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP1' AND decision='FENCED_NO_OPENING' AND canonical_shift='central:canonical-shift:outlet-central:clerk:fence-p1' AND shift_id='fence-p1' AND committed_shift_id IS NULL AND staff_id='clerk' AND outlet_id='outlet-central' AND session_version=$ver AND device_fingerprint='$till_pin' AND opening_sen=50000 AND opened_at IS NOT NULL)")
[[ $state == '0|1' ]] || { echo "Unexpected fence state: $state" >&2; exit 1; }
# Exact replay returns the same fence; changed float and changed ID conflict.
expect_status 200 till pos.example.org "$dir/reconcile-p1-replay.json"
cmp "$dir/reconcile-p1.json" "$dir/reconcile-p1-replay.json"
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1\",\"openingSen\":50001}" "$dir/p1-float.json"
expect_status 409 till pos.example.org "$dir/p1-float-resp"
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1-alt\",\"openingSen\":50000}" "$dir/p1-shift.json"
expect_status 409 till pos.example.org "$dir/p1-shift-resp"
# Delayed opening cannot bypass the fence with the same intent or alternate IDs.
endpoint=/opening
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1\",\"openingSen\":50000}" "$dir/p1-open.json"
expect_status 409 till pos.example.org "$dir/p1-open-resp"
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1-alt\",\"openingSen\":50000}" "$dir/p1-open-alt.json"
expect_status 409 till pos.example.org "$dir/p1-open-alt-resp"
intentP1b=10000000-0000-4000-8000-000000000002
post_opening "{\"intentId\":\"$intentP1b\",\"shiftId\":\"fence-p1\",\"openingSen\":50000}" "$dir/p1b-open.json"
expect_status 409 till pos.example.org "$dir/p1b-open-resp"
post_opening "{\"intentId\":\"$intentP1b\",\"shiftId\":\"FENCE-P1\",\"openingSen\":50000}" "$dir/p1b-case.json"
expect_status 409 till pos.example.org "$dir/p1b-case-resp"
# Fenced lookup is read-only and returns the decision only for the exact binding.
endpoint=/opening/lookup
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1\",\"openingSen\":50000}" "$dir/p1-lookup.json"
expect_status 200 till pos.example.org "$dir/p1-lookup-body.json"
assert_fenced "$dir/p1-lookup-body.json" "$intentP1" fence-p1 50000
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1\",\"openingSen\":50001}" "$dir/p1-lookup-float.json"
expect_status 409 till pos.example.org "$dir/p1-lookup-float-resp"
post_opening "{\"intentId\":\"$intentP1\",\"shiftId\":\"fence-p1\",\"openingSen\":50000}" "$dir/p1-lookup-other.json" "$scope_other"
expect_status 409 other pos.example.org "$dir/p1-lookup-other-resp"
[[ $(snapshot) == "$before" ]] || { echo "Fence replay/lookup changed financial/shift snapshot" >&2; exit 1; }
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP1' OR intent_id='$intentP1b'")
[[ $state == 1 ]] || { echo "Fence conflict created extra decisions: $state" >&2; exit 1; }

# Two-session fence-first rollback: opening waiter proceeds and commits once.
intentP2=20000000-0000-4000-8000-000000000001
endpoint=/opening
post_opening "{\"intentId\":\"$intentP2\",\"shiftId\":\"fence-p2\",\"openingSen\":51000}" "$dir/body-p2"
cat >"$dir/blocker-fence-rollback.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening-reconcile','{"intentId":"$intentP2","shiftId":"fence-p2","openingSen":51000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
ROLLBACK;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-fence-rollback.sql" >"$dir/blocker-fence-rollback.log" 2>&1
wait_for_path "$dir/blocker-held"
( req till pos.example.org "$dir/p2-open.json" ) >"$dir/p2.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/p2.status") == 200 ]] || { echo "Fence rollback waiter status: $(cat "$dir/p2.status")" >&2; exit 1; }
assert_committed "$dir/p2-open.json" "$intentP2" fence-p2 51000 open
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='fence-p2' AND staff_id='clerk' AND closed_at IS NULL), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP2' AND decision='COMMITTED' AND shift_id='fence-p2' AND committed_shift_id='fence-p2' AND canonical_shift='central:canonical-shift:outlet-central:clerk:fence-p2')")
[[ $state == '1|1' ]] || { echo "Unexpected fence-rollback opening state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='fence-p2'"

# Response loss plus closed history: reconciliation returns COMMITTED closed, never fences.
intentP3=30000000-0000-4000-8000-000000000001
endpoint=/opening
post_opening "{\"intentId\":\"$intentP3\",\"shiftId\":\"resp-loss-p3\",\"openingSen\":52000}" "$dir/body-p3"
expect_status 200 till pos.example.org "$dir/p3-open.json"
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='resp-loss-p3'"
endpoint=/opening/reconcile
before=$(snapshot)
expect_status 200 till pos.example.org "$dir/p3-reconcile.json"
assert_committed "$dir/p3-reconcile.json" "$intentP3" resp-loss-p3 52000 closed
expect_status 200 till pos.example.org "$dir/p3-reconcile-replay.json"
cmp "$dir/p3-reconcile.json" "$dir/p3-reconcile-replay.json"
post_opening "{\"intentId\":\"$intentP3\",\"shiftId\":\"resp-loss-p3\",\"openingSen\":52001}" "$dir/p3-float.json"
expect_status 409 till pos.example.org "$dir/p3-float-resp"
post_opening "{\"intentId\":\"$intentP3\",\"shiftId\":\"resp-loss-alt\",\"openingSen\":52000}" "$dir/p3-shift.json"
expect_status 409 till pos.example.org "$dir/p3-shift-resp"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP3' AND decision='COMMITTED' AND committed_shift_id='resp-loss-p3'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP3' AND opened_at=(SELECT opened_at FROM shifts WHERE id='resp-loss-p3'))")
[[ $state == '1|1' ]] || { echo "Response-loss history changed: $state" >&2; exit 1; }
[[ $(snapshot) == "$before" ]] || { echo "Closed reconciliation changed snapshot" >&2; exit 1; }
endpoint=/opening
post_opening "{\"intentId\":\"$intentP3\",\"shiftId\":\"resp-loss-p3\",\"openingSen\":52000}" "$dir/p3-open-replay.json"
expect_status 409 till pos.example.org "$dir/p3-open-replay-resp"
endpoint=/opening/lookup
post_opening "{\"intentId\":\"$intentP3\",\"shiftId\":\"resp-loss-p3\",\"openingSen\":52000}" "$dir/p3-lookup.json"
expect_status 200 till pos.example.org "$dir/p3-lookup-body.json"
assert_committed "$dir/p3-lookup-body.json" "$intentP3" resp-loss-p3 52000 closed

# Two-session opening-first commit: blocked reconciliation sees committed history, not a fence.
intentP6=60000000-0000-4000-8000-000000000001
endpoint=/opening
post_opening "{\"intentId\":\"$intentP6\",\"shiftId\":\"open-two-p6\",\"openingSen\":53000}" "$dir/body-p6"
cat >"$dir/blocker-open-commit.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening','{"intentId":"$intentP6","shiftId":"open-two-p6","openingSen":53000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-open-commit.sql" >"$dir/blocker-open-commit.log" 2>&1
wait_for_path "$dir/blocker-held"
endpoint=/opening/reconcile
( req till pos.example.org "$dir/p6-reconcile.json" ) >"$dir/p6.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/p6.status") == 200 ]] || { echo "Opening-first waiter status: $(cat "$dir/p6.status")" >&2; exit 1; }
assert_committed "$dir/p6-reconcile.json" "$intentP6" open-two-p6 53000 open
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='open-two-p6' AND closed_at IS NULL), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP6' AND decision='COMMITTED' AND committed_shift_id='open-two-p6'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP6' AND decision='FENCED_NO_OPENING')")
[[ $state == '1|1|0' ]] || { echo "Unexpected opening-first commit state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='open-two-p6'"

# Two-session opening-first rollback: blocked reconciliation becomes the fence winner.
intentP4=40000000-0000-4000-8000-000000000001
endpoint=/opening
post_opening "{\"intentId\":\"$intentP4\",\"shiftId\":\"fence-p4\",\"openingSen\":54000}" "$dir/body-p4"
cat >"$dir/blocker-open-rollback.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening','{"intentId":"$intentP4","shiftId":"fence-p4","openingSen":54000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
ROLLBACK;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
before=$(snapshot)
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-open-rollback.sql" >"$dir/blocker-open-rollback.log" 2>&1
wait_for_path "$dir/blocker-held"
endpoint=/opening/reconcile
( req till pos.example.org "$dir/p4-reconcile.json" ) >"$dir/p4.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/p4.status") == 200 ]] || { echo "Opening rollback waiter status: $(cat "$dir/p4.status")" >&2; exit 1; }
assert_fenced "$dir/p4-reconcile.json" "$intentP4" fence-p4 54000
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='fence-p4'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP4' AND decision='FENCED_NO_OPENING' AND committed_shift_id IS NULL AND opening_sen=54000), (SELECT count(*) FROM shifts WHERE staff_id='clerk' AND outlet_id='outlet-central' AND closed_at IS NULL)")
[[ $state == '0|1|0' ]] || { echo "Unexpected opening-rollback fence state: $state" >&2; exit 1; }
[[ $(snapshot) == "$before" ]] || { echo "Opening-rollback fence changed snapshot" >&2; exit 1; }

# Two-session fence-first commit: blocked opening cannot create a shift or bypass the fence.
intentP5=50000000-0000-4000-8000-000000000001
endpoint=/opening
post_opening "{\"intentId\":\"$intentP5\",\"shiftId\":\"fence-p5\",\"openingSen\":55000}" "$dir/body-p5"
cat >"$dir/blocker-fence-commit.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening-reconcile','{"intentId":"$intentP5","shiftId":"fence-p5","openingSen":55000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
before=$(snapshot)
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-fence-commit.sql" >"$dir/blocker-fence-commit.log" 2>&1
wait_for_path "$dir/blocker-held"
( req till pos.example.org "$dir/p5-open.json" ) >"$dir/p5.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/p5.status") == 409 ]] || { echo "Fence-first commit waiter status: $(cat "$dir/p5.status")" >&2; exit 1; }
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='fence-p5'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP5' AND decision='FENCED_NO_OPENING' AND committed_shift_id IS NULL)")
[[ $state == '0|1' ]] || { echo "Unexpected fence-first commit state: $state" >&2; exit 1; }
[[ $(snapshot) == "$before" ]] || { echo "Fence-first commit opening changed snapshot" >&2; exit 1; }

# Revocation committed first while reconciliation waits fails closed with no decision or shift.
intentP8=80000000-0000-4000-8000-000000000001
endpoint=/opening/reconcile
post_opening "{\"intentId\":\"$intentP8\",\"shiftId\":\"fence-p8\",\"openingSen\":56000}" "$dir/body-p8"
cat >"$dir/blocker-revoke.log.sql" <<SQL
BEGIN;
UPDATE station_devices SET revoked=true WHERE site_id='central' AND fingerprint='$till_pin';
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-revoke.log.sql" >"$dir/blocker-revoke-reconcile.log" 2>&1
wait_for_path "$dir/blocker-held"
( req till pos.example.org "$dir/p8.json" ) >"$dir/p8.status" & p1=$!
wait_for_lock practice_cash
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/p8.status") == 403 ]] || { echo "Reconcile revocation waiter status: $(cat "$dir/p8.status")" >&2; exit 1; }
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='fence-p8'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP8')")
[[ $state == '0|0' ]] || { echo "Reconcile revocation barrier committed a decision: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE site_id='central' AND fingerprint='$till_pin'"

# Fence-first commits while concurrent revocation waits for the device lock.
intentP7=70000000-0000-4000-8000-000000000001
endpoint=/opening/reconcile
post_opening "{\"intentId\":\"$intentP7\",\"shiftId\":\"fence-p7\",\"openingSen\":57000}" "$dir/body-p7"
cat >"$dir/blocker-fence-revoke.sql" <<SQL
BEGIN;
SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','opening-reconcile','{"intentId":"$intentP7","shiftId":"fence-p7","openingSen":57000,"expectedScope":$scope_a}'::jsonb);
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-fence-revoke.sql" >"$dir/blocker-fence-revoke.log" 2>&1
wait_for_path "$dir/blocker-held"
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true WHERE site_id='central' AND fingerprint='$till_pin'" >"$dir/revoke-after-fence.log" 2>&1 & rev=$!
wait_for_lock station_devices
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$rev"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='fence-p7'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP7' AND decision='FENCED_NO_OPENING'), (SELECT revoked FROM station_devices WHERE site_id='central' AND fingerprint='$till_pin')")
[[ $state == '0|1|t' ]] || { echo "Unexpected fence-first revocation state: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE site_id='central' AND fingerprint='$till_pin'"

[[ $(state_fingerprint true) == "$control_before" ]] || { echo "Opening/reconciliation changed non-opening rows or sequences" >&2; exit 1; }
echo "Opening and fence races retained all financial/control rows and sequences"

# Malformed owner-inserted evidence and altered schema fail closed.
expect_ready 200
malformedIntent=deadbeef-0000-4000-8000-000000000001
psql -X -v ON_ERROR_STOP=1 <<SQL
ALTER TABLE practice_opening_intents DROP CONSTRAINT practice_opening_canonical_binding;
ALTER TABLE practice_opening_intents ADD CONSTRAINT practice_opening_canonical_binding CHECK(true);
INSERT INTO practice_opening_intents(site_id,intent_id,outlet_id,staff_id,session_version,device_fingerprint,decision,canonical_shift,shift_id,committed_shift_id,opening_sen,opened_at)
VALUES('central','$malformedIntent','outlet-central','clerk',$ver,'$till_pin','FENCED_NO_OPENING',
  'central:canonical-shift:outlet-central:clerk:FENCE-MALFORMED','FENCE-MALFORMED',NULL,59000,clock_timestamp());
SQL
# Same-named weaker CHECK is rejected by exact-definition readiness, so API fails closed.
expect_ready 503
before=$(snapshot)
endpoint=/opening
post_opening "{\"intentId\":\"$malformedIntent\",\"shiftId\":\"fence-malformed\",\"openingSen\":59000}" "$dir/malformed-api.json"
expect_status 503 till pos.example.org "$dir/malformed-api-resp"
# Direct runtime calls still re-derive bindings on read and reject malformed rows/case variants.
expect_db_error(){
  local message=$1 op=$2 args=$3
  if [[ "$op" != open ]]; then args=$(opening_payload "$args"); fi
  if psql "$DATABASE_URL" -XAt -v ON_ERROR_STOP=1 \
    -c "SELECT practice_cash('central','pos.example.org','clerk',$ver,'$till_pin','$op','$args'::jsonb)" >"$dir/db.out" 2>"$dir/db.err"; then
    echo "Expected $op to fail closed for malformed evidence" >&2; exit 1
  fi
  grep -q "$message" "$dir/db.err" || { echo "Unexpected $op error" >&2; cat "$dir/db.err" >&2; exit 1; }
}
expect_db_error REQUEST_INCOMPLETE opening "{\"intentId\":\"deadbeef-0000-4000-8000-000000000002\",\"shiftId\":\"fence-malformed\",\"openingSen\":59000}"
expect_db_error REQUEST_INCOMPLETE opening "{\"intentId\":\"$malformedIntent\",\"shiftId\":\"fence-malformed\",\"openingSen\":59000}"
expect_db_error REQUEST_INCOMPLETE opening-reconcile "{\"intentId\":\"deadbeef-0000-4000-8000-000000000003\",\"shiftId\":\"fence-malformed\",\"openingSen\":59000}"
expect_db_error REQUEST_INCOMPLETE opening-lookup "{\"intentId\":\"$malformedIntent\",\"shiftId\":\"FENCE-MALFORMED\",\"openingSen\":59000}"
expect_db_error REQUEST_INCOMPLETE open "{\"shiftId\":\"fence-malformed\",\"openingSen\":59000}"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE lower(id)='fence-malformed'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$malformedIntent')")
[[ $state == '0|1' ]] || { echo "Malformed evidence allowed opening: $state" >&2; exit 1; }
[[ $(snapshot) == "$before" ]] || { echo "Malformed evidence changed financial snapshot" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 <<SQL
ALTER TABLE practice_opening_intents DISABLE TRIGGER practice_opening_intent_immutable;
DELETE FROM practice_opening_intents WHERE site_id='central' AND intent_id='$malformedIntent';
ALTER TABLE practice_opening_intents ENABLE TRIGGER practice_opening_intent_immutable;
ALTER TABLE practice_opening_intents DROP CONSTRAINT practice_opening_canonical_binding;
ALTER TABLE practice_opening_intents ADD CONSTRAINT practice_opening_canonical_binding CHECK(
  canonical_shift = site_id||':canonical-shift:'||outlet_id||':'||staff_id||':'||lower(shift_id));
SQL
expect_ready 200

# Exact readiness pins constraint definitions, partial-index predicate, trigger definition, and trigger function digest.
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents DROP CONSTRAINT practice_opening_canonical_binding; ALTER TABLE practice_opening_intents ADD CONSTRAINT practice_opening_canonical_binding CHECK(true)"
expect_ready 503
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents DROP CONSTRAINT practice_opening_canonical_binding; ALTER TABLE practice_opening_intents ADD CONSTRAINT practice_opening_canonical_binding CHECK(canonical_shift = site_id||':canonical-shift:'||outlet_id||':'||staff_id||':'||lower(shift_id))"
expect_ready 200
psql -X -v ON_ERROR_STOP=1 -c "DROP INDEX practice_one_live_shift_per_cashier; CREATE UNIQUE INDEX practice_one_live_shift_per_cashier ON shifts(staff_id,outlet_id) WHERE (closed_at IS NULL AND opening_float_sen >= 0)"
expect_ready 503
psql -X -v ON_ERROR_STOP=1 -c "DROP INDEX practice_one_live_shift_per_cashier; CREATE UNIQUE INDEX practice_one_live_shift_per_cashier ON shifts(staff_id,outlet_id) WHERE closed_at IS NULL"
expect_ready 200
psql -X -v ON_ERROR_STOP=1 -c "DROP TRIGGER practice_opening_intent_immutable ON practice_opening_intents; CREATE TRIGGER practice_opening_intent_immutable BEFORE UPDATE OR DELETE ON practice_opening_intents FOR EACH ROW EXECUTE FUNCTION practice_opening_intent_immutable('tampered')"
expect_ready 503
psql -X -v ON_ERROR_STOP=1 -c "DROP TRIGGER practice_opening_intent_immutable ON practice_opening_intents; CREATE TRIGGER practice_opening_intent_immutable BEFORE UPDATE OR DELETE ON practice_opening_intents FOR EACH ROW EXECUTE FUNCTION practice_opening_intent_immutable()"
expect_ready 200
psql -X -v ON_ERROR_STOP=1 <<'SQL'
CREATE OR REPLACE FUNCTION practice_opening_intent_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'tampered' USING ERRCODE='55000';
END $$;
SQL
expect_ready 503
psql -X -v ON_ERROR_STOP=1 <<'SQL'
CREATE OR REPLACE FUNCTION practice_opening_intent_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  RAISE EXCEPTION 'Opening intent evidence is immutable' USING ERRCODE='55000';
END $$;
SQL
expect_ready 200

# Readiness attests required column nullability and all FK definitions.
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents ALTER COLUMN canonical_shift DROP NOT NULL"
expect_ready 503
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents ALTER COLUMN canonical_shift SET NOT NULL"
expect_ready 200
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents DROP CONSTRAINT practice_opening_intents_staff_id_fkey"
expect_ready 503
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents ADD CONSTRAINT practice_opening_intents_staff_id_fkey FOREIGN KEY (staff_id) REFERENCES staff(id)"
expect_ready 200

# Even when NOT NULL is weakened, all read sites reject a stored NULL decision.
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents ALTER COLUMN decision DROP NOT NULL"
expect_ready 503
nullIntent=eeee0000-0000-4000-8000-000000000001
before=$(snapshot)
psql -X -v ON_ERROR_STOP=1 <<SQL
INSERT INTO practice_opening_intents(site_id,intent_id,outlet_id,staff_id,session_version,device_fingerprint,decision,canonical_shift,shift_id,committed_shift_id,opening_sen,opened_at)
VALUES('central','$nullIntent','outlet-central','clerk',$ver,'$till_pin',NULL,
  'central:canonical-shift:outlet-central:clerk:fence-null','fence-null',NULL,59001,clock_timestamp());
SQL
endpoint=/opening
post_opening "{\"intentId\":\"$nullIntent\",\"shiftId\":\"fence-null\",\"openingSen\":59001}" "$dir/null-api.json"
expect_status 503 till pos.example.org "$dir/null-api-resp"
expect_db_error REQUEST_INCOMPLETE opening-lookup "{\"intentId\":\"$nullIntent\",\"shiftId\":\"fence-null\",\"openingSen\":59001}"
expect_db_error REQUEST_INCOMPLETE opening "{\"intentId\":\"$nullIntent\",\"shiftId\":\"fence-null\",\"openingSen\":59001}"
expect_db_error REQUEST_INCOMPLETE opening-reconcile "{\"intentId\":\"$nullIntent\",\"shiftId\":\"fence-null\",\"openingSen\":59001}"
expect_db_error REQUEST_INCOMPLETE opening "{\"intentId\":\"eeee0000-0000-4000-8000-000000000002\",\"shiftId\":\"fence-null\",\"openingSen\":59001}"
expect_db_error REQUEST_INCOMPLETE open "{\"shiftId\":\"fence-null\",\"openingSen\":59001}"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE lower(id)='fence-null'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$nullIntent')")
[[ $state == '0|1' ]] || { echo "NULL decision evidence allowed opening: $state" >&2; exit 1; }
[[ $(snapshot) == "$before" ]] || { echo "NULL decision evidence changed financial snapshot" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 <<SQL
ALTER TABLE practice_opening_intents DISABLE TRIGGER practice_opening_intent_immutable;
DELETE FROM practice_opening_intents WHERE site_id='central' AND intent_id='$nullIntent';
ALTER TABLE practice_opening_intents ENABLE TRIGGER practice_opening_intent_immutable;
ALTER TABLE practice_opening_intents ALTER COLUMN decision SET NOT NULL;
SQL
expect_ready 200

# Even when opened_at NOT NULL is weakened, FENCED rows with NULL opened_at fail closed.
psql -X -v ON_ERROR_STOP=1 -c "ALTER TABLE practice_opening_intents ALTER COLUMN opened_at DROP NOT NULL"
expect_ready 503
openedNullIntent=ffff0000-0000-4000-8000-000000000001
before=$(snapshot)
psql -X -v ON_ERROR_STOP=1 <<SQL
INSERT INTO practice_opening_intents(site_id,intent_id,outlet_id,staff_id,session_version,device_fingerprint,decision,canonical_shift,shift_id,committed_shift_id,opening_sen,opened_at)
VALUES('central','$openedNullIntent','outlet-central','clerk',$ver,'$till_pin','FENCED_NO_OPENING',
  'central:canonical-shift:outlet-central:clerk:fence-null-opened','fence-null-opened',NULL,59002,NULL);
SQL
endpoint=/opening
post_opening "{\"intentId\":\"$openedNullIntent\",\"shiftId\":\"fence-null-opened\",\"openingSen\":59002}" "$dir/null-opened-api.json"
expect_status 503 till pos.example.org "$dir/null-opened-api-resp"
expect_db_error REQUEST_INCOMPLETE opening-lookup "{\"intentId\":\"$openedNullIntent\",\"shiftId\":\"fence-null-opened\",\"openingSen\":59002}"
expect_db_error REQUEST_INCOMPLETE opening "{\"intentId\":\"$openedNullIntent\",\"shiftId\":\"fence-null-opened\",\"openingSen\":59002}"
expect_db_error REQUEST_INCOMPLETE opening-reconcile "{\"intentId\":\"$openedNullIntent\",\"shiftId\":\"fence-null-opened\",\"openingSen\":59002}"
expect_db_error REQUEST_INCOMPLETE opening "{\"intentId\":\"ffff0000-0000-4000-8000-000000000002\",\"shiftId\":\"fence-null-opened\",\"openingSen\":59002}"
expect_db_error REQUEST_INCOMPLETE open "{\"shiftId\":\"fence-null-opened\",\"openingSen\":59002}"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE lower(id)='fence-null-opened'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$openedNullIntent')")
[[ $state == '0|1' ]] || { echo "NULL opened_at evidence allowed opening: $state" >&2; exit 1; }
[[ $(snapshot) == "$before" ]] || { echo "NULL opened_at evidence changed financial snapshot" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 <<SQL
ALTER TABLE practice_opening_intents DISABLE TRIGGER practice_opening_intent_immutable;
DELETE FROM practice_opening_intents WHERE site_id='central' AND intent_id='$openedNullIntent';
ALTER TABLE practice_opening_intents ENABLE TRIGGER practice_opening_intent_immutable;
ALTER TABLE practice_opening_intents ALTER COLUMN opened_at SET NOT NULL;
SQL
expect_ready 200

# Session rotation: old token is rejected; new session cannot recover or fence an old intent.
endpoint=/opening/scope
bodyfile=""
expect_status 200 till pos.example.org "$dir/scope-pre-rotation.json"
jq -e --argjson version "$ver" --arg pin "$till_pin" '.=={schemaVersion:1,installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin,openingEvidenceEligible:true}' "$dir/scope-pre-rotation.json" >/dev/null
newver=$((ver+1))
psql -X -v ON_ERROR_STOP=1 -c "UPDATE staff SET session_version=$newver WHERE id='clerk'"
node --input-type=module -e "import {token} from '$dir/token.mjs';console.log('Authorization: Bearer '+token(process.env.AUTH_JWT_SECRET,'central','clerk',$newver))" >"$dir/h-new"
hfile="$dir/h"
endpoint=/opening/scope
expect_status 401 till pos.example.org "$dir/scope-rot-old.json"
hfile="$dir/h-new"
expect_status 200 till pos.example.org "$dir/scope-rot-new.json"
jq -e --argjson version "$newver" --arg pin "$till_pin" '.=={schemaVersion:1,installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin,openingEvidenceEligible:true}' "$dir/scope-rot-new.json" >/dev/null
scope_new=$(jq -c 'del(.schemaVersion,.openingEvidenceEligible)' "$dir/scope-rot-new.json")
hfile="$dir/h"
endpoint=/opening/lookup
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000}" "$dir/rot-old.json"
expect_status 401 till pos.example.org "$dir/rot-old-resp"
post_opening '{"intentId":"55555555-0000-4000-8000-000000000056","shiftId":"shift-a","openingSen":20000}' "$dir/rot-missing.json" "$scope_new"
hfile="$dir/h-new"
expect_status 409 till pos.example.org "$dir/rot-missing-resp"
post_opening "{\"intentId\":\"$intentA\",\"shiftId\":\"shift-a\",\"openingSen\":20000}" "$dir/rot-a.json" "$scope_new"
expect_status 409 till pos.example.org "$dir/rot-a-resp"
cmp "$dir/rot-a-resp" "$dir/rot-missing-resp"
endpoint=/opening
expect_status 409 till pos.example.org "$dir/rot-open.json"
endpoint=/opening/reconcile
expect_status 409 till pos.example.org "$dir/rot-reconcile.json"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentA' AND decision='COMMITTED' AND session_version=$ver), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentA')")
[[ $state == '1|1' ]] || { echo "Rotated session mutated old intent: $state" >&2; exit 1; }
# A fresh opening POST with the rotated-out bearer and same enrolled mTLS must be
# refused with SESSION_REVOKED and must not mutate business rows or sequences.
# Baseline fingerprint is taken after the intentional rotation above.
intentP8=90000000-0000-4000-8000-0000000000a0
hfile="$dir/h"
endpoint=/opening
state_rot=$(state_fingerprint)
post_opening "{\"intentId\":\"$intentP8\",\"shiftId\":\"rotated-old-bearer\",\"openingSen\":57000}" "$dir/rot-old-bearer.json"
expect_status 401 till pos.example.org "$dir/rot-old-bearer-resp"
jq -e '.code=="SESSION_REVOKED" and .statusCode==401' "$dir/rot-old-bearer-resp" >/dev/null || { echo "Old bearer after rotation not refused with SESSION_REVOKED" >&2; exit 1; }
[[ $(state_fingerprint) == "$state_rot" ]] || { echo "Refused old-bearer opening mutated business rows or sequences" >&2; exit 1; }
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP8'), (SELECT count(*) FROM shifts WHERE id='rotated-old-bearer')")
[[ $state == '0|0' ]] || { echo "Refused old-bearer opening left rows: $state" >&2; exit 1; }
# A new, authorized bearer cannot rebind an old captured scope to a new
# intent, even before any decision exists.
hfile="$dir/h-new"
post_opening '{"intentId":"0a000000-0000-4000-8000-000000000002","shiftId":"rotated-scope-binding","openingSen":4200}' "$dir/rotated-scope-binding.json"
for endpoint in /opening /opening/lookup /opening/reconcile; do
  expect_status 403 till pos.example.org "$dir/rotated-scope-denied.json"
  jq -e '.code=="STAFF_FORBIDDEN"' "$dir/rotated-scope-denied.json" >/dev/null
done
[[ $(state_fingerprint) == "$state_rot" ]] || { echo "Rotated scope refusal mutated rows or sequences" >&2; exit 1; }
# A fresh intent under the rotated session can still open normally.
hfile="$dir/h-new"
intentP9=90000000-0000-4000-8000-000000000001
endpoint=/opening
post_opening "{\"intentId\":\"$intentP9\",\"shiftId\":\"rotated-p9\",\"openingSen\":58000}" "$dir/p9.json" "$scope_new"
expect_status 200 till pos.example.org "$dir/p9-resp"
assert_committed "$dir/p9-resp" "$intentP9" rotated-p9 58000 open "$newver"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='rotated-p9' AND closed_at IS NULL), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP9' AND decision='COMMITTED' AND session_version=$newver AND committed_shift_id='rotated-p9')")
[[ $state == '1|1' ]] || { echo "Rotated session fresh opening failed: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE shifts SET closed_at=clock_timestamp() WHERE id='rotated-p9'"

# Device revocation after scope retrieval but before opening: the retrieved
# scope cannot be used to open; the opening and a fresh scope read both fail.
hfile="$dir/h-new"
endpoint=/opening/scope
bodyfile=""
expect_status 200 till pos.example.org "$dir/scope-pre-revocation.json"
jq -e --argjson version "$newver" --arg pin "$till_pin" '.=={schemaVersion:1,installationId:"central",outletId:"outlet-central",staffId:"clerk",sessionVersion:$version,deviceFingerprint:$pin,openingEvidenceEligible:true}' "$dir/scope-pre-revocation.json" >/dev/null
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=true WHERE site_id='central' AND fingerprint='$till_pin'"
endpoint=/opening
intentP10=90000000-0000-4000-8000-000000000002
post_opening "{\"intentId\":\"$intentP10\",\"shiftId\":\"revoked-p10\",\"openingSen\":59000}" "$dir/p10.json" "$scope_new"
expect_status 403 till pos.example.org "$dir/p10-resp"
endpoint=/opening/scope
bodyfile=""
expect_status 403 till pos.example.org "$dir/scope-revoked.json"
state=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='revoked-p10'), (SELECT count(*) FROM practice_opening_intents WHERE intent_id='$intentP10')")
[[ $state == '0|0' ]] || { echo "Revoked device scope/open wrote rows: $state" >&2; exit 1; }
psql -X -v ON_ERROR_STOP=1 -c "UPDATE station_devices SET revoked=false WHERE site_id='central' AND fingerprint='$till_pin'"
expect_status 200 till pos.example.org "$dir/scope-restored.json"

# Session rotation commits while the prior bearer request is an actual waiter.
# Exclude only the explicitly rotated clerk version from the immutable oracle;
# all other staff fields, every other public table and all sequences must match.
endpoint=/opening
post_opening '{"intentId":"0a000000-0000-4000-8000-000000000003","shiftId":"rotation-waiter","openingSen":4200}' "$dir/rotation-waiter.json" "$scope_new"
rotation_before=$(state_fingerprint false true)
staff_unchanged(){
  psql -XAt -v ON_ERROR_STOP=1 -c "SELECT jsonb_agg(CASE WHEN id='clerk' THEN to_jsonb(s)-'session_version' ELSE to_jsonb(s) END ORDER BY id) FROM staff s"
}
staff_before=$(staff_unchanged)
nextver=$((newver+1))
cat >"$dir/blocker-rotation.sql" <<SQL
BEGIN;
UPDATE staff SET session_version=$nextver WHERE id='clerk';
\! touch "$dir/blocker-held"
\! while [ ! -f "$dir/blocker-release" ]; do sleep 0.05; done
COMMIT;
SQL
rm -f "$dir/blocker-held" "$dir/blocker-release"
start_child drill env PGAPPNAME=opening-evidence-blocker psql -X -v ON_ERROR_STOP=1 -f "$dir/blocker-rotation.sql" >"$dir/blocker-rotation.log" 2>&1
wait_for_path "$dir/blocker-held"
( req till pos.example.org "$dir/rotation-waiter-response.json" ) >"$dir/rotation-waiter.status" & p1=$!
# Match any blocked API query; the exact holder PID proof is mandatory.
wait_for_lock ''
touch "$dir/blocker-release"
finish_child "$drill"; drill=
wait "$p1"
[[ $(cat "$dir/rotation-waiter.status") == 401 ]] || { echo "Rotation waiter did not refuse stale session" >&2; exit 1; }
jq -e '.code=="SESSION_REVOKED"' "$dir/rotation-waiter-response.json" >/dev/null
[[ $(state_fingerprint false true) == "$rotation_before" && $(staff_unchanged) == "$staff_before" &&
   $(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT session_version FROM staff WHERE id='clerk'") == "$nextver" ]] ||
  { echo "Rotation waiter changed anything except the intended clerk version" >&2; exit 1; }
echo "Rotation waiter denied; all rows and sequences except intended clerk version retained"

stop_api
echo "opening evidence checks passed"
