#!/usr/bin/env bash
# Run from repository root with a built API and an independently built prior worker.
set -euo pipefail
umask 077
: "${PRIOR_WORKER:?set PRIOR_WORKER to the previous absolute dist/worker.js}"
[[ "$PRIOR_WORKER" = /* && -f "$PRIOR_WORKER" && -f apps/api/dist/main.js ]]
[[ ${SITE:-a} = a || ${SITE:-a} = b ]]
unset PGSERVICE PGHOSTADDR PGOPTIONS PGPORT
export PGPORT=5432
[[ ${DRILL_PORT:-13757} = 13757 || ${DRILL_PORT:-13757} = 13758 ]]
scratch=$(mktemp -d)
export PGHOST=$scratch PGUSER=postgres PGDATABASE=taukei SITE=${SITE:-a} API_PORT=${DRILL_PORT:-13757} APP_PASSWORD=$(openssl rand -hex 24)
trap 'pg_ctl -D "$scratch/data" -m immediate stop; rm -rf "$scratch"' EXIT
initdb -D "$scratch/data" -U postgres -A trust >/dev/null
pg_ctl -D "$scratch/data" -l "$scratch/log" -o "-k $scratch -h ''" start
createdb taukei
history_sql(){ psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
sed 's@/fixtures/@db/@g' infrastructure/docker/init.sql | history_sql
for f in db/migrations/0007* db/migrations/0010* tests/membership.sql db/migrations/0012*;do history_sql -f "$f"; done
sql(){ history_sql "$@"; }
sql -f db/migrations/0015_lab_print.sql
sql -f db/migrations/0016_drawer_witness.sql
sql -f db/migrations/0017_count_basis.sql
sql <tests/witness.sql
export KEY_DIR="$scratch/keys" JWT_KEY=$(openssl rand -hex 40)
mkdir -p "$KEY_DIR/runtime"
  (
    cd "$KEY_DIR"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=Test -keyout ca.key -out ca.crt
for id in server till other probe; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN="$id" -keyout "$id.key" -out "$id.csr"
  echo "extendedKeyUsage=clientAuth" >ext
  if [ "$id" = server ]; then printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n' >ext; fi
  openssl x509 -req -in "$id.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out "$id.crt"
done
    cp ca.crt server.key server.crt probe.key probe.crt runtime/
  )
  sql -c "UPDATE staff SET active=false,session_version=session_version+1 WHERE id='staff-cashier-a'"
  sql -c "UPDATE staff SET active=true WHERE id='staff-cashier-a'"
  sql -c "UPDATE outlet_memberships SET active=false WHERE staff_id='staff-cashier-a'"
  sql -c "UPDATE outlet_memberships SET active=true WHERE staff_id='staff-cashier-a'"
export PORT=$API_PORT INSTALLATION_ID=$SITE API_ALLOWED_HOSTS=127.0.0.1:$API_PORT AUTH_JWT_SECRET=$JWT_KEY
export DATABASE_URL="postgres://taukei_app:$APP_PASSWORD@localhost/taukei?host=$scratch" TAUKEI_TABLE_LAB=synthetic TAUKEI_DRAWER=synthetic TAUKEI_STRICT=required TAUKEI_REQUIRE_TLS=required AUTH_COOKIE_SECURE=true
export TAUKEI_MTLS_CA=$KEY_DIR/ca.crt TAUKEI_MTLS_CERT=$KEY_DIR/server.crt TAUKEI_MTLS_KEY=$KEY_DIR/server.key TAUKEI_MTLS_PINS=$(openssl x509 -in "$KEY_DIR/other.crt" -noout -sha256 -fingerprint |cut -d= -f2)
node apps/api/dist/main.js >"$scratch/source.log" 2>&1 &
pid=$!
trap 'kill "$pid" || :; pg_ctl -D "$scratch/data" -m immediate stop; rm -rf "$scratch"' EXIT
sleep 2
kill -0 "$pid"
if [ "${CONTROL_SITE:-no}" = yes ]; then
  [[ "$SITE" = b && "$API_PORT" = 13758 ]]
  # Keep B on its own cluster while A moves, sampling the same receipt throughout.
  node tests/rotation.mjs other 6 201 save "$scratch/control"
  (
    while [ ! -f "$scratch/done" ]; do
      node tests/rotation.mjs other 6 200 lookup "$scratch/control" || exit 1
      sleep .25
    done
  ) >"$scratch/probes" &
  monitor=$!
  trap 'touch "$scratch/done"; wait "$monitor" || :; kill "$pid" || :; wait "$pid" || :; pg_ctl -D "$scratch/data" -m fast stop; rm -rf "$scratch"' EXIT
  (trap - EXIT; export SITE=a ACTIVE_SHIFT=yes CONTROL_SITE=no DRILL_PORT=13757; source tests/offline-return.sh)
  touch "$scratch/done"
  wait "$monitor"
  node tests/rotation.mjs other 6 200 lookup "$scratch/control"
  test "$(sql -c 'select count(*) from payments')" = 1
  test "$(wc -l <"$scratch/probes")" -ge 3
  echo "B successful lookup samples: $(wc -l <"$scratch/probes")"
  exit 0
fi
sql -c 'ALTER TABLE drawer_events DISABLE TRIGGER capture_count'
node tests/rotation.mjs other 6 503
sql -c 'ALTER TABLE drawer_events ENABLE TRIGGER capture_count'
active=${ACTIVE_SHIFT:-no}
if [ "$active" = yes ]; then
  node tests/rotation.mjs other 6 201 save "$scratch/first"
else
  node tests/rotation.mjs other 6 201
  sql <tests/prepared-hold.sql
  node tests/table-lab.mjs
  node tests/drawer.mjs
  sql <tests/shift-check.sql
  RESOLVE=yes node tests/drawer.mjs
  sql <tests/check-resolved.sql
  sql -c 'select current_register_quote(),(select count(*) from table_lab.proposals),(select count(*) from table_lab.resolutions)'
  if [ "$SITE" = b ]; then sql <tests/witness-hold.sql;fi
fi
kill "$pid"; wait "$pid" || :
trap 'pg_ctl -D "$scratch/data" -m fast stop; rm -rf "$scratch"' EXIT
sql -c 'ALTER ROLE taukei_app NOLOGIN'
prior=$APP_PASSWORD
cleanup60(){
 set +e
 for p in "${api:-}" "${worker:-}"; do if [ -n "$p" ];then kill "$p";wait "$p";fi;done
 for dir in data cut back;do if [ -f "$scratch/$dir/postmaster.pid" ];then pg_ctl -D "$scratch/$dir" -m fast stop;fi;done
 rm -rf "$scratch"
}
trap cleanup60 EXIT
# The source stays fenced. Each hop restores from the most recent database.
for hop in cut back;do
 test "$(sql -c "select rolcanlogin from pg_roles where rolname='taukei_app'")" = f
 test "$(sql -c "select count(*) from pg_stat_activity where usename='taukei_app'")" = 0
 pg_dump -Fc taukei >"$scratch/dump"
 mkdir "$scratch/s$hop"
 initdb -D "$scratch/$hop" -U postgres -A trust >/dev/null
 printf 'local all postgres trust\nlocal all all scram-sha-256\n' >"$scratch/$hop/pg_hba.conf"
 dest="$scratch/s$hop"
 pg_ctl -D "$scratch/$hop" -l "$scratch/$hop.log" -o "-k $dest -h ''" start
 PGHOST="$dest" createdb taukei
 target(){ PGHOST="$dest" sql "$@"; }
 test "$(sql -c 'select system_identifier from pg_control_system()')" != "$(target -c 'select system_identifier from pg_control_system()')"
 target -f db/bootstrap/00-runtime-role.sql
 target -c 'ALTER ROLE taukei_app NOLOGIN; REVOKE TEMP ON DATABASE taukei FROM PUBLIC'
 PGHOST="$dest" pg_restore --exit-on-error -d taukei "$scratch/dump"
  test "$(target -c "select has_database_privilege('taukei_app',current_database(),'TEMP,CREATE')")" = f
  for table in installations outlet_memberships checkouts payment_allocations no_cash_releases retired_idempotency_keys table_lab.count_basis table_lab.retired_proposals table_lab.proposals table_lab.resolutions table_lab.ledger table_lab.print_jobs table_lab.service table_lab.payments table_lab.allocations staff shifts intent_authority cash_intents drawer_events orders order_items payments receipts checkout_requests outbox_events order_number_seq receipt_number_seq; do
    q="select to_jsonb(t) from (select * from $table) t order by 1"
    case "$table" in *_seq) q="select last_value,is_called from $table";; esac
    original=$(sql -c "$q")
    restored=$(target -c "$q")
    test "$original" = "$restored"
    echo "$SITE verified $table"
  done
if [ "$active" != yes ]; then
target <tests/check-resolved.sql
if test "$SITE" = b;then target <tests/witness-hold.sql;fi
fi
 export PGHOST=$dest
 next=$(openssl rand -hex 24)
 echo "ALTER ROLE taukei_app LOGIN PASSWORD '$next'" | sql
 if PGPASSWORD=$prior psql -U taukei_app -c 'select 1' >"$scratch/reject" 2>&1;then exit 1;fi
 grep -q 'password authentication failed' "$scratch/reject"
 prior=$next
 export DATABASE_URL="postgres://taukei_app:$next@localhost/taukei?host=$dest"
 node apps/api/dist/main.js >"$scratch/api" 2>&1 &
 api=$!
 sleep 2
 kill -0 "$api"
 node tests/rotation.mjs other 6 200 identity
 if [ "$active" = yes ]; then
   node tests/rotation.mjs other 6 200 lookup "$scratch/first"
   if [ "$hop" = cut ]; then
     node tests/rotation.mjs other 6 201 save "$scratch/second"
   fi
   node tests/rotation.mjs other 6 200 lookup "$scratch/second"
   test "$(sql -c 'select count(*) from receipts')" = 2
   test "$(sql -c 'select count(*) from payments')" = 2
   test "$(sql -c 'select count(*) from shifts where closed_at is null')" = 1
   echo "$SITE $hop two original sale responses matched"
 fi
 export WORKER_ID=worker-$SITE
 for version in old new;do
   file=apps/api/dist/worker.js
   if [ "$version" = old ];then file="$PRIOR_WORKER";fi
   export WORKER_HEARTBEAT=$scratch/$hop-$version.poll
   log=$scratch/$hop-$version.log
   node "$file" >"$log" 2>&1 &
   worker=$!
   for i in {1..40};do if test -f "$WORKER_HEARTBEAT" && test "$(sql -c "select count(*) from outbox_events where status!='published'")" = 0;then break;fi;sleep .25;done
   if ! test -f "$WORKER_HEARTBEAT";then tail -5 "$log"|cut -c1-120;exit 1;fi
   test "$(sql -c "select count(*) from outbox_events where status!='published'")" = 0
   kill "$worker";wait "$worker";worker=
   count=$(grep -c '"event":"order.updated"' "$log" || :)
   echo "$SITE $hop $version publications=$count"
   if [ "$hop-$version" = cut-old ]; then
     test "$count" -gt 0
     test "$count" = "$(sql -c 'select count(*) from outbox_events')"
   else
     test "$count" = 0
   fi
 done
 kill "$api";wait "$api" || :;api=
 sql -c 'ALTER ROLE taukei_app NOLOGIN'
 if [ "$active" != yes ]; then sql <tests/check-resolved.sql; fi
 echo "$SITE $hop passed"
done
