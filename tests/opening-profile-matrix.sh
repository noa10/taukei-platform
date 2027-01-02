#!/usr/bin/env bash
set -euo pipefail
# Disposable readiness matrix for the four practice profiles and no-practice
# integrated profile. Never targets A/B or persistent installations.
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$script_dir/synthetic-preflight.sh"
require_synthetic_pg_tools
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  exec env -i PATH="$PATH" HOME="$HOME" LC_ALL=C bash -c 'source "$1"' bash "$0"
fi
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"
scratch=$(mktemp -d /tmp/opening-matrix.XXXXXXXX)
source tests/drill-cleanup.sh
trap 'failed_stop=1; printf "Opening profile matrix failed at line %s\n" "$LINENO" >&2' ERR
[[ -f apps/api/dist/main.js ]]
export PGPORT=5432 PGUSER="$(id -un)" PGDATABASE=postgres

# One disposable CA and server/client pair, used only inside this scratch dir.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
  -subj /CN=MatrixCA -keyout "$scratch/ca.key" -out "$scratch/ca.crt" >/dev/null 2>&1
for id in server client; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
    -subj "/CN=$id" -keyout "$scratch/$id.key" -out "$scratch/$id.csr" >/dev/null 2>&1
  printf '%s\n' 'extendedKeyUsage=clientAuth' >"$scratch/ext"
  if [[ $id == server ]]; then
    printf '%s\n' 'extendedKeyUsage=serverAuth' \
      'subjectAltName=IP:127.0.0.1,DNS:pos.example.org,DNS:pos.bakaris-synthetic.test' >"$scratch/ext"
  fi
  openssl x509 -req -in "$scratch/$id.csr" -CA "$scratch/ca.crt" -CAkey "$scratch/ca.key" \
    -CAcreateserial -days 1 -extfile "$scratch/ext" -out "$scratch/$id.crt" >/dev/null 2>&1
done
pin=$(openssl x509 -in "$scratch/client.crt" -noout -fingerprint -sha256 | cut -d= -f2)

free_port() {
  node -e 'const s=require("node:net").createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})'
}

ready_status() {
  local host=$1 port=$2
  MATRIX_HOST="$host" MATRIX_PORT="$port" MATRIX_DIR="$scratch" node --input-type=module <<'JS'
import {readFileSync} from "node:fs";
import https from "node:https";
const dir=process.env.MATRIX_DIR;
const request=https.request({
  host:"127.0.0.1", port:Number(process.env.MATRIX_PORT), path:"/api/v1/health/ready",
  method:"GET", headers:{Host:process.env.MATRIX_HOST}, rejectUnauthorized:true,
  ca:readFileSync(dir+"/ca.crt"), cert:readFileSync(dir+"/client.crt"), key:readFileSync(dir+"/client.key"),
}, response => {
  response.resume();
  response.on("end", () => process.stdout.write(String(response.statusCode)));
});
request.on("error", error => { console.error(error.message); process.exit(1); });
request.end();
JS
}

scope_status() {
  local host=$1 port=$2 name=$3 secret=$(printf %s "$4") site=$5 actor=${6:-clerk}
  local operation=${7:-scope} payload=${8:-}
  MATRIX_HOST="$host" MATRIX_PORT="$port" MATRIX_DIR="$scratch" MATRIX_NAME="$name" MATRIX_SECRET="$secret" MATRIX_SITE="$site" MATRIX_ACTOR="$actor" MATRIX_OPERATION="$operation" MATRIX_PAYLOAD="$payload" node --input-type=module <<'JS'
import {readFileSync, writeFileSync} from "node:fs";
import https from "node:https";
import {createHmac} from "node:crypto";
const dir=process.env.MATRIX_DIR, name=process.env.MATRIX_NAME;
const b=v=>Buffer.from(JSON.stringify(v)).toString("base64url");
const now=Math.floor(Date.now()/1000);
const d=b({alg:"HS256",typ:"JWT"})+"."+b({sub:process.env.MATRIX_ACTOR,iss:"taukei-local-auth",aud:"taukei-api",sv:1,iat:now,exp:now+3600,inst:process.env.MATRIX_SITE});
const bearer=d+"."+createHmac("sha256",process.env.MATRIX_SECRET).update(d).digest("base64url");
const operation=process.env.MATRIX_OPERATION;
const payload=process.env.MATRIX_PAYLOAD;
const headers={Host:process.env.MATRIX_HOST, Authorization:"Bearer "+bearer};
if (payload) {
  headers["Content-Type"]="application/json";
  headers["Content-Length"]=String(Buffer.byteLength(payload));
}
const request=https.request({
  host:"127.0.0.1", port:Number(process.env.MATRIX_PORT),
  path:"/api/v1/catalog/opening"+(operation==="open"?"":"/"+operation),
  method:payload?"POST":"GET", headers, rejectUnauthorized:true,
  ca:readFileSync(dir+"/ca.crt"), cert:readFileSync(dir+"/client.crt"), key:readFileSync(dir+"/client.key"),
}, response => {
  const chunks=[];
  response.on("data", chunk => chunks.push(chunk));
  response.on("end", () => {
    writeFileSync(dir+"/"+name+"/"+operation+".json", Buffer.concat(chunks));
    writeFileSync(dir+"/"+name+"/"+operation+"-headers.json", JSON.stringify(response.headers));
    process.stdout.write(String(response.statusCode));
  });
});
request.on("error", error => { console.error(error.message); process.exit(1); });
if (payload) request.write(payload);
request.end();
JS
}

# run_case NAME SITE HOST FIXTURE(central-baseline|central-opening|integrated-baseline|integrated-opening|none)
#          OPENING(0|1) INTEGRATED(0|1) CASH_LAB(0|1) EXPECTED [SCOPE_EXPECTED]
run_case() {
  local name=$1 site=$2 host=$3 fixture=$4 opening=$5 integrated=$6 cash=$7 expected=$8 scope_expected=${9:-}
  local base="$scratch/$name" sock="$scratch/$name/sock" dir="$scratch/$name/db"
  local actor=clerk
  [[ $site == bakaris-synthetic ]] && actor=clerk-bakaris-synthetic
  mkdir -p "$base" "$sock"
  initdb -D "$dir" -A trust --no-locale -E UTF8 >/dev/null
  start_cluster "$name/db" "$sock" >/dev/null
  export PGHOST="$sock" PGDATABASE=postgres
  local bootstrap="db/bootstrap/outlet.sql"
  if [[ $site == bakaris-synthetic ]]; then
    cp -R db/bootstrap "$base/bootstrap"
    ln -s "$root/db/migrations" "$base/migrations"
    perl -pi -e "s/ AND site !~ 'synthetic'//; s/ AND host !~ 'synthetic'//" "$base/bootstrap/outlet.sql"
    bootstrap="$base/bootstrap/outlet.sql"
  fi
  psql -Xq -v ON_ERROR_STOP=1 -v site="$site" -v host="$host" \
    -v merchant='Synthetic Merchant' -v outlet='Synthetic Outlet' -v operator_name='Synthetic Owner' \
    -f "$bootstrap" >/dev/null
  psql -Xq -v ON_ERROR_STOP=1 -c 'ALTER ROLE taukei_app LOGIN' -c 'UPDATE installations SET active=true' >/dev/null
  case "$fixture" in
    central-baseline) psql -Xq -v ON_ERROR_STOP=1 -f tests/practice-cash.sql >/dev/null ;;
    central-opening) psql -Xq -v ON_ERROR_STOP=1 -f tests/practice-cash-opening.sql >/dev/null ;;
    integrated-baseline) node tests/bakaris-synthetic-fixture.mjs baseline | psql -Xq -v ON_ERROR_STOP=1 >/dev/null ;;
    integrated-opening) node tests/bakaris-synthetic-fixture.mjs opening | psql -Xq -v ON_ERROR_STOP=1 >/dev/null ;;
    none)
      # The fixture guard provisions synthetic_site_ready; remove all practice
      # objects to exercise integrated mode without CASH_LAB/practice grants.
      node tests/bakaris-synthetic-fixture.mjs baseline | psql -Xq -v ON_ERROR_STOP=1 >/dev/null
      psql -Xq -v ON_ERROR_STOP=1 <<'SQL'
DROP FUNCTION practice_cash(text,text,text,integer,text,text,jsonb);
DROP TABLE practice_inspections, practice_witnesses, practice_attempts, practice_abandonments, practice_receipts CASCADE;
SQL
      ;;
    *) echo "Unknown fixture $fixture" >&2; exit 1 ;;
  esac
  psql -Xq -v ON_ERROR_STOP=1 -c 'GRANT EXECUTE ON FUNCTION station_command(text,text,text,integer,text,text,jsonb) TO taukei_app' >/dev/null
  psql -Xq -v ON_ERROR_STOP=1 -v site="$site" -v pin="$pin" -v actor="$actor" <<'SQL' >/dev/null
INSERT INTO staff(id,display_name,role) VALUES (:'actor','Clerk','cashier');
INSERT INTO outlet_memberships SELECT :'actor','outlet-'||:'site','cashier',true;
INSERT INTO station_devices(site_id,outlet_id,fingerprint,challenge_hash,authorized_owner,expires_at,enrolled_at,enrolled_by,revoked)
VALUES (:'site','outlet-'||:'site',:'pin',decode('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa','hex'),'owner-'||:'site',now()+interval '1 day',now(),'owner-'||:'site',false);
SQL
  local port secret
  port=$(free_port)
  secret=$(openssl rand -hex 32)
  local env_args=(
    "NODE_ENV=test" "TAUKEI_STAFF_CATALOG=enabled" "INSTALLATION_ID=$site" "API_ALLOWED_HOSTS=$host"
    "API_HOST=127.0.0.1" "PORT=$port" "AUTH_JWT_SECRET=$secret"
    "DATABASE_URL=postgresql://taukei_app@localhost/postgres?host=$sock"
    "TAUKEI_MTLS_PINS=$pin" "TAUKEI_MTLS_KEY=$scratch/server.key" "TAUKEI_MTLS_CA=$scratch/ca.crt"
    "TAUKEI_MTLS_CERT=$scratch/server.crt"
  )
  [[ $cash == 1 ]] && env_args+=("TAUKEI_CASH_LAB=synthetic")
  [[ $opening == 1 ]] && env_args+=("TAUKEI_OPENING_EVIDENCE=enabled")
  [[ $integrated == 1 ]] && env_args+=("TAUKEI_SYNTHETIC_INTEGRATED=enabled")
  start_child api env "${env_args[@]}" node apps/api/dist/main.js >"$base/api.log" 2>&1
  local i started=0
  for i in {1..100}; do
    if grep -q api_started "$base/api.log"; then started=1; break; fi
    kill -0 "$api" 2>/dev/null || break
    sleep .1
  done
  if [[ $started != 1 ]]; then
    cat "$base/api.log" >&2
    echo "API failed to start for $name" >&2
    exit 1
  fi
  local actual
  actual=$(ready_status "$host" "$port") || { echo "Readiness request failed for $name" >&2; exit 1; }
  echo "$name fixture=$fixture opening=$opening integrated=$integrated cash=$cash ready=$actual"
  local scope_actual=""
  if [[ -n $scope_expected ]]; then
    scope_actual=$(scope_status "$host" "$port" "$name" "$secret" "$site" "$actor") || { echo "Scope request failed for $name" >&2; exit 1; }
    echo "$name scope=$scope_actual"
    if [[ $scope_expected == 200 ]]; then
      jq -e --arg site "$site" --arg outlet "outlet-$site" --arg pin "$pin" --arg actor "$actor" '.=={schemaVersion:1,installationId:$site,outletId:$outlet,staffId:$actor,sessionVersion:1,deviceFingerprint:$pin,openingEvidenceEligible:true}' "$base/scope.json" >/dev/null
      jq -e '.["cache-control"]=="no-store"' "$base/scope-headers.json" >/dev/null
      # Exercise the actual generated authority in both supported opening
      # profiles, not just readiness. A fixture ID from the other profile is
      # rejected before any opening/fence; exact scope commits once.
      local payload wrong result oracle
      payload=$(jq -c '{intentId:"00000000-0000-4000-8000-000000000011",shiftId:"matrix-opening",openingSen:1234,expectedScope:del(.schemaVersion,.openingEvidenceEligible)}' "$base/scope.json")
      wrong=$(jq -c '.expectedScope.installationId |= (if .=="central" then "bakaris-synthetic" else "central" end)' <<<"$payload")
      for operation in open lookup reconcile; do
        result=$(scope_status "$host" "$port" "$name" "$secret" "$site" "$actor" "$operation" "$wrong")
        [[ $result == 403 ]] || { echo "Mismatched scope accepted: $name/$operation $result" >&2; exit 1; }
        jq -e '.code=="STAFF_FORBIDDEN"' "$base/$operation.json" >/dev/null
      done
      oracle=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts), (SELECT count(*) FROM practice_opening_intents)")
      [[ $oracle == '0|0' ]] || { echo "Mismatched scope wrote state: $oracle" >&2; exit 1; }
      for operation in open lookup reconcile open; do
        result=$(scope_status "$host" "$port" "$name" "$secret" "$site" "$actor" "$operation" "$payload")
        [[ $result == 200 ]] || { echo "Exact scope rejected: $name/$operation $result" >&2; exit 1; }
        jq -e --argjson expected "$payload" '.decision=="COMMITTED" and .status=="open" and .intentId==$expected.intentId and .shiftId==$expected.shiftId and .openingSen==$expected.openingSen and .installationId==$expected.expectedScope.installationId and .outletId==$expected.expectedScope.outletId and .staffId==$expected.expectedScope.staffId and .sessionVersion==$expected.expectedScope.sessionVersion and .deviceFingerprint==$expected.expectedScope.deviceFingerprint' "$base/$operation.json" >/dev/null
        if [[ -e "$base/accepted.json" ]]; then cmp "$base/accepted.json" "$base/$operation.json"; else cp "$base/$operation.json" "$base/accepted.json"; fi
      done
      oracle=$(psql -XAt -v ON_ERROR_STOP=1 -c "SELECT (SELECT count(*) FROM shifts WHERE id='matrix-opening' AND opening_float_sen=1234 AND closed_at IS NULL), (SELECT count(*) FROM practice_opening_intents WHERE shift_id='matrix-opening' AND opening_sen=1234 AND decision='COMMITTED')")
      [[ $oracle == '1|1' ]] || { echo "Typed exact scope replay disagrees with database: $oracle" >&2; exit 1; }
      echo "$name typed scope mismatch rejected and exact replay retained one shift and intent"
    fi
    [[ $scope_actual == "$scope_expected" ]] || { echo "Expected scope $scope_expected for $name, got $scope_actual" >&2; exit 1; }
  fi
  stop_child "$api"
  api=
  [[ $actual == "$expected" ]] || { echo "Expected readiness $expected for $name, got $actual" >&2; exit 1; }
}

run_case central-baseline central pos.example.org central-baseline 0 0 1 200 404
run_case central-opening central pos.example.org central-opening 1 0 1 200 200
run_case integrated-baseline bakaris-synthetic pos.bakaris-synthetic.test integrated-baseline 0 1 1 200 404
run_case integrated-opening bakaris-synthetic pos.bakaris-synthetic.test integrated-opening 1 1 1 200 200
run_case central-baseline-mismatch central pos.example.org central-baseline 1 0 1 503
run_case central-opening-mismatch central pos.example.org central-opening 0 0 1 503
run_case integrated-baseline-mismatch bakaris-synthetic pos.bakaris-synthetic.test integrated-baseline 1 1 1 503
run_case integrated-opening-mismatch bakaris-synthetic pos.bakaris-synthetic.test integrated-opening 0 1 1 503
run_case integrated-no-practice bakaris-synthetic pos.bakaris-synthetic.test none 0 1 0 200
echo "opening profile matrix passed"
