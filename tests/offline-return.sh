#!/usr/bin/env bash
# Run from repository root with a built API and an independently built prior worker.
set -euo pipefail
on_drill_error() {
  local rc=$?
  echo "ALERT offline-return failed at line $1 status $rc: $2" >&2
}
trap 'on_drill_error "$LINENO" "$BASH_COMMAND"' ERR
umask 077
: "${PRIOR_WORKER:?set PRIOR_WORKER to the previous absolute dist/worker.js}"
[[ "$PRIOR_WORKER" = /* && -f "$PRIOR_WORKER" && -f apps/api/dist/main.js ]]
[[ ${SITE:-a} = a || ${SITE:-a} = b ]]
unset PGSERVICE PGHOSTADDR PGOPTIONS PGPORT
export PGPORT=5432
[[ ${DRILL_PORT:-13757} = 13757 || ${DRILL_PORT:-13757} = 13758 ]]
[[ ${DRILL_LIMIT_MS-30000} =~ ^[1-9][0-9]{0,8}$ ]] || { echo "ALERT invalid recovery budget" >&2; exit 2; }
if [[ -n ${DRILL_FAULT:-} ]]; then
  [[ $DRILL_FAULT =~ ^(backup|service)$ && ${CONTROL_SITE:-no} = no && -n ${DRILL_ALERT_DB:-} ]] ||
    { echo "Invalid isolated fault rehearsal" >&2; exit 2; }
fi
if [[ -n ${PRIOR_API:-} ]]; then
  [[ ${ACTIVE_SHIFT:-no} = yes && $PRIOR_API = /* && -f $PRIOR_API &&
     $PRIOR_API = "${PRIOR_WORKER%/*}/main.js" && $PRIOR_WORKER = */worker.js &&
     ! $PRIOR_API -ef apps/api/dist/main.js && ! $PRIOR_WORKER -ef apps/api/dist/worker.js ]]
  openssl dgst -sha256 "$PRIOR_API" apps/api/dist/{main,worker}.js
fi
export API_HOST=127.0.0.1
echo "Caller-supplied prior worker: $PRIOR_WORKER"
openssl dgst -sha256 "$PRIOR_WORKER"
scratch=$(mktemp -d)
source tests/drill-cleanup.sh
alert_id=
alert_phase=setup
if [[ -n ${DRILL_ALERT_DB:-} ]]; then
  alert_id=$(node tests/drill-alert.mjs start "${SITE:-a}")
  echo "Drill record $alert_id"
fi
[[ $scratch != *"'"* ]] || exit 2
APP_PASSWORD=$(openssl rand -hex 24)
JWT_KEY=$(openssl rand -hex 40)
export APP_PASSWORD JWT_KEY
export PGHOST=$scratch PGUSER=postgres PGDATABASE=taukei SITE=${SITE:-a} API_PORT=${DRILL_PORT:-13757}
initdb -D "$scratch/data" -U postgres -A trust >/dev/null
start_cluster data "$scratch"
createdb taukei
history_sql(){ psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
sed 's@/fixtures/@db/@g' infrastructure/docker/init.sql | history_sql
for f in db/migrations/0007* db/migrations/0010* tests/membership.sql db/migrations/0012*;do history_sql -f "$f"; done
sql(){ history_sql "$@"; }
sql -f db/migrations/0015_lab_print.sql
sql -f db/migrations/0016_drawer_witness.sql
sql -f db/migrations/0017_count_basis.sql
sql -f db/migrations/0018_immutable_count_basis.sql
sql -f db/migrations/0019_serialize_retirement.sql
sql -f db/migrations/0020_archive_conflict.sql
# The disposable cluster is initialized with -U postgres above.
sql -v expected_db=taukei -v expected_merchant=merchant-synthetic -v expected_outlet=outlet-synthetic -v expected_site="$SITE" -v expected_owner=postgres -f scripts/check-drawer-owner.sql
sql <tests/witness.sql
export KEY_DIR="$scratch/keys"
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
socket_uri(){ node -e 'process.stdout.write(encodeURIComponent(process.argv[1]))' "$1"; }
export DATABASE_URL="postgres://taukei_app:$APP_PASSWORD@localhost/taukei?host=$(socket_uri "$scratch")" TAUKEI_TABLE_LAB=synthetic TAUKEI_DRAWER=synthetic TAUKEI_STRICT=required TAUKEI_REQUIRE_TLS=required AUTH_COOKIE_SECURE=true
export TAUKEI_MTLS_CA=$KEY_DIR/ca.crt TAUKEI_MTLS_CERT=$KEY_DIR/server.crt TAUKEI_MTLS_KEY=$KEY_DIR/server.key
TAUKEI_MTLS_PINS=$(openssl x509 -in "$KEY_DIR/other.crt" -noout -sha256 -fingerprint |cut -d= -f2)
[[ $TAUKEI_MTLS_PINS =~ ^([a-fA-F0-9]{2}:){31}[a-fA-F0-9]{2}$ ]]
export TAUKEI_MTLS_PINS
wait_api(){
  local attempt
  for attempt in {1..100}; do
    if node tests/rotation.mjs other 6 200 identity >/dev/null 2>&1; then return 0; fi
    kill -0 "$api" 2>/dev/null || break
    sleep .1
  done
  tail -5 "$1" | cut -c1-140 >&2 || true
  echo "ALERT API did not answer identity" >&2
  return 1
}
track(){
  [ -z "${DRILL_CHECKOUT_IDS:-}" ] || node --input-type=module -e "import fs from 'node:fs';fs.appendFileSync(process.argv[1],JSON.parse(fs.readFileSync(process.argv[2],'utf8')).checkoutId+'\n')" "$DRILL_CHECKOUT_IDS" "$1"
}
alert_phase=source
start_child api node apps/api/dist/main.js >"$scratch/source.log" 2>&1
wait_api "$scratch/source.log"
if [ "${CONTROL_SITE:-no}" = yes ]; then
  [[ "$SITE" = b && "$API_PORT" = 13758 ]]
  # Keep B on its own cluster while A moves, reading the first sale and taking new payments.
  node tests/rotation.mjs other 6 201 save "$scratch/control"
  : >"$scratch/from-a"
  start_child monitor bash -c '
    scratch=$1
    n=0
    while [ ! -f "$scratch/done" ]; do
      node tests/rotation.mjs other 6 200 lookup "$scratch/control" >>"$scratch/probes" || exit 1
      n=$((n+1))
      node tests/rotation.mjs other 6 201 save "$scratch/sale$n" || exit 1
      sleep .5
    done
  ' bash "$scratch" >"$scratch/monitor.log" 2>&1
  alert_phase=control
  start_child drill env SITE=a ACTIVE_SHIFT=yes CONTROL_SITE=no DRILL_PORT=13757     PRIOR_WORKER="$PRIOR_WORKER" DRILL_CHECKOUT_IDS="$scratch/from-a"     DRILL_LIMIT_MS="${DRILL_LIMIT_MS:-30000}" bash tests/offline-return.sh
  finish_child "$drill" || drill_status=$?
  touch "$scratch/done"
  finish_child "$monitor" || monitor_status=$?
  if [ "${drill_status:-0}" != 0 ] || [ "${monitor_status:-0}" != 0 ]; then
    tail -5 "$scratch/monitor.log" | cut -c1-140 >&2 || true
    echo "ALERT B control run failed drill=${drill_status:-0} monitor=${monitor_status:-0}" >&2
    exit 1
  fi
  node tests/rotation.mjs other 6 200 lookup "$scratch/control"
  b_sales=0
  for file in "$scratch"/sale[0-9]*; do [ -e "$file" ] || continue; b_sales=$((b_sales+1)); done
  test "$b_sales" -ge 1
  test "$(sql -c 'select count(*) from payments')" = "$((b_sales+1))"
  test "$(sql -c 'select count(*) from receipts')" = "$((b_sales+1))"
  test "$(sql -c 'select count(distinct checkout_id) from payments')" = "$((b_sales+1))"
  test "$(wc -l <"$scratch/probes" | tr -d ' ')" -ge 3
  test -s "$scratch/from-a"
  test "$(wc -l <"$scratch/from-a" | tr -d ' ')" -ge 4
  while IFS= read -r id; do
    test "$(sql -c "select count(*) from payments where checkout_id='$id'")" = 0
  done <"$scratch/from-a"
  echo "B new sales: $b_sales; lookup samples: $(wc -l <"$scratch/probes" | tr -d ' '); A checkout IDs disjoint"
  exit 0
fi
sql -c 'ALTER TABLE drawer_events DISABLE TRIGGER capture_count'
node tests/rotation.mjs other 6 503
sql -c 'ALTER TABLE drawer_events ENABLE TRIGGER capture_count'
active=${ACTIVE_SHIFT:-no}
if [ "$active" = yes ]; then
  node tests/rotation.mjs other 6 201 save "$scratch/first"; track "$scratch/first"
  node tests/rotation.mjs other 6 201 prepare "$scratch/intent"; track "$scratch/intent"
  node tests/rotation.mjs other 6 201 prepare "$scratch/handover"; track "$scratch/handover"
  node tests/rotation.mjs other 6 201 drop "$scratch/dropped"; track "$scratch/dropped"
  kitchen(){ DRILL_STARTED="${started:-}" node tests/kitchen-return.mjs "$scratch/tickets" "$1" "$(sql -c "select session_version from staff where id='staff-kitchen-a'")" "$2"; }
else
  mkdir "$scratch/fallback"
  book="$scratch/fallback"
  node tests/rotation.mjs other 6 201 drop "$book/pending"
  node tests/manual-fallback.mjs record "$book"
  node tests/rotation.mjs other 6 200 recover-only "$book/pending" "$book/recovered"
  sql <tests/prepared-hold.sql
  node tests/table-lab.mjs "$book/002"
  node tests/drawer.mjs "$book/report"
  sql <tests/shift-check.sql
  sql -f tests/fallback-ledger.sql >"$book/ledger"
  node tests/manual-fallback.mjs verify "$book"
  RESOLVE=yes node tests/drawer.mjs
  sql <tests/check-resolved.sql
  sql -c 'select current_register_quote(),(select count(*) from table_lab.proposals),(select count(*) from table_lab.resolutions)'
  if [ "$SITE" = b ]; then sql <tests/witness-hold.sql;fi
fi
stop_child "$api"; api=
sql -c 'ALTER ROLE taukei_app NOLOGIN'
if [ "$active" = yes ]; then sql -v phase=abandon -v site="$SITE" -f tests/stale-claim.sql; fi
prior=$APP_PASSWORD
# The source stays fenced. Each hop restores from the most recent database.
for hop in cut back;do
 alert_phase=$hop
 started=$(node -p 'process.hrtime.bigint().toString()')
 test "$(sql -c "select rolcanlogin from pg_roles where rolname='taukei_app'")" = f
 test "$(sql -c "select count(*) from pg_stat_activity where usename='taukei_app'")" = 0
 sql -v expected_db=taukei -v expected_merchant=merchant-synthetic -v expected_outlet=outlet-synthetic -v expected_site="$SITE" -v expected_owner=postgres -f scripts/check-drawer-owner.sql
 alert_phase="$hop-backup"
 pg_dump -Fc taukei >"$scratch/dump"
 if [[ $hop = cut && ${DRILL_FAULT:-} = backup ]]; then
   printf 'corrupt synthetic archive' >"$scratch/dump"
 fi
 mkdir "$scratch/s$hop"
 initdb -D "$scratch/$hop" -U postgres -A trust >/dev/null
 printf 'local all postgres trust\nlocal all all scram-sha-256\n' >"$scratch/$hop/pg_hba.conf"
 dest="$scratch/s$hop"
 start_cluster "$hop" "$dest"
 PGHOST="$dest" createdb taukei
 target(){ PGHOST="$dest" sql "$@"; }
 test "$(sql -c 'select system_identifier from pg_control_system()')" != "$(target -c 'select system_identifier from pg_control_system()')"
 target -f db/bootstrap/00-runtime-role.sql
 target -c 'ALTER ROLE taukei_app NOLOGIN; REVOKE TEMP ON DATABASE taukei FROM PUBLIC'
 PGHOST="$dest" pg_restore --exit-on-error -d taukei "$scratch/dump"
 alert_phase=$hop
 target -v expected_db=taukei -v expected_merchant=merchant-synthetic -v expected_outlet=outlet-synthetic -v expected_site="$SITE" -v expected_owner=postgres -f scripts/check-drawer-owner.sql
  test "$(target -c "select has_database_privilege('taukei_app',current_database(),'TEMP,CREATE')")" = f
  for table in kitchen_tickets installations outlet_memberships checkouts payment_allocations no_cash_releases retired_idempotency_keys table_lab.count_basis table_lab.retired_proposals table_lab.proposals table_lab.resolutions table_lab.ledger table_lab.print_jobs table_lab.service table_lab.payments table_lab.allocations staff shifts intent_authority cash_intents drawer_events orders order_items payments receipts checkout_requests outbox_events order_number_seq receipt_number_seq; do
    q="select to_jsonb(t) from (select * from $table) t order by 1"
    case "$table" in *_seq) q="select last_value,is_called from $table";; esac
    original=$(sql -c "$q")
    restored=$(target -c "$q")
    test "$original" = "$restored"
    echo "$SITE verified $table"
  done
if [ "$active" != yes ]; then
target -f tests/fallback-ledger.sql >"$scratch/restored-ledger"
cmp "$book/ledger" "$scratch/restored-ledger"
node tests/manual-fallback.mjs verify "$book"
echo "$SITE $hop restored ledger matches numbered fallback records"
target <tests/check-resolved.sql
if test "$SITE" = b;then target <tests/witness-hold.sql;fi
fi
 export PGHOST=$dest
 next=$(openssl rand -hex 24)
 echo "ALTER ROLE taukei_app LOGIN PASSWORD '$next'" | sql
 if PGPASSWORD=$prior psql -U taukei_app -c 'select 1' >"$scratch/reject" 2>&1;then exit 1;fi
 grep -q 'password authentication failed' "$scratch/reject"
 prior=$next
 export DATABASE_URL="postgres://taukei_app:$next@localhost/taukei?host=$(socket_uri "$dest")"
 entry=apps/api/dist/main.js
 versions=(old new)
 if [[ -n ${PRIOR_API:-} ]]; then
   if [[ $hop = cut ]]; then entry=$PRIOR_API; versions=(old); else versions=(new); fi
   echo "$SITE $hop paired runtime $entry"
 fi
 alert_phase="$hop-service"
 if [[ $hop = cut && ${DRILL_FAULT:-} = service ]]; then
   # Simulate a live process that never binds the API port.
   entry="$scratch/unavailable.cjs"
   echo 'setInterval(() => {}, 60000)' >"$entry"
 fi
 start_child api node "$entry" >"$scratch/api" 2>&1
 wait_api "$scratch/api"
 alert_phase=$hop
 node tests/rotation.mjs other 6 200 identity
 if [ "$active" = yes ]; then
   kitchen 0 compat
   node tests/rotation.mjs other 6 200 inspect "$scratch/intent"
   node tests/rotation.mjs other 6 200 lookup "$scratch/first"
   if [ "$hop" = cut ]; then
     node tests/rotation.mjs other 6 201 replay "$scratch/dropped" "$scratch/replayed"
     paid=2
     unpaid=2
   else
     node tests/rotation.mjs other 6 200 lookup "$scratch/handover-result"
     node tests/rotation.mjs other 6 201 replay "$scratch/handover" "$scratch/back-replay"
     cmp "$scratch/back-replay" "$scratch/handover-result"
     paid=3
     unpaid=1
   fi
   node tests/rotation.mjs other 6 200 lookup "$scratch/replayed"
   test "$(sql -c 'select count(*) from receipts')" = "$paid"
   test "$(sql -c 'select count(*) from payments')" = "$paid"
   test "$(sql -c 'select count(distinct checkout_id) from payments')" = "$paid"
   test "$(sql -c 'select count(*) from shifts where closed_at is null')" = 1
   unpaid_check="select count(*) from cash_intents i where not exists (select from payments p where p.checkout_id=i.checkout_id) and not exists (select from no_cash_releases n where n.checkout_id=i.checkout_id)"
   test "$(sql -c "$unpaid_check")" = "$unpaid"
   if [ "$hop" = back ]; then
     DRAWER_CHECK=blocked node tests/drawer.mjs
     node tests/rotation.mjs other 6 201 commit "$scratch/intent" "$scratch/late"
     node tests/rotation.mjs other 6 200 lookup "$scratch/late"
     test "$(sql -c "$unpaid_check")" = 0
     test "$(sql -c 'select count(*) from payments')" = 4
     test "$(sql -c 'select count(*) from receipts')" = 4
     test "$(sql -c 'select count(distinct checkout_id) from payments')" = 4
   fi
   echo "$SITE $hop prepared checkout and committed sales matched"
 fi
 node --input-type=module -e 'import {assertWithinBudget} from "./tests/recovery-budget.mjs"; assertWithinBudget(process.argv[1],process.argv[2]+" fenced dump to API checks")' "$started" "$hop"
 if [ "$active" = yes ]; then sql -v phase=check -v site="$SITE" -f tests/stale-claim.sql; fi
 if [[ $active = yes && $hop = cut ]]; then
   version=$(sql -c "select session_version from staff where id='staff-kitchen-a'")
   start_child listener env DRILL_STARTED="$started" node tests/kitchen-return.mjs "$scratch/tickets" 2 "$version" cut
   for i in {1..50}; do [[ -f $scratch/tickets.ready ]] && break; sleep .1; done
   test -f "$scratch/tickets.ready"
 fi
 export WORKER_ID=worker-$SITE
 for version in "${versions[@]}";do
   file=apps/api/dist/worker.js
   if [ "$version" = old ];then file="$PRIOR_WORKER";fi
   export WORKER_HEARTBEAT=$scratch/$hop-$version.poll
   log=$scratch/$hop-$version.log
   sql -c "SELECT jsonb_build_object('event',topic,'installationId','$SITE','jobId',job_id,
     'attempts',attempts+1,'payload',payload) FROM outbox_events WHERE status IN ('pending','publishing')" >"$scratch/expected"
   start_child worker node "$file" >"$log" 2>&1
   for i in {1..40};do if test -f "$WORKER_HEARTBEAT" && test "$(sql -c "select count(*) from outbox_events where status!='published'")" = 0;then break;fi;sleep .25;done
   if ! test -f "$WORKER_HEARTBEAT";then tail -5 "$log"|cut -c1-120;exit 1;fi
   test "$(sql -c "select count(*) from outbox_events where status!='published'")" = 0
   stop_child "$worker"; worker=
   count=$(node tests/check-publications.mjs "$scratch/expected" "$log")
   echo "$SITE $hop $version publications=$count"
   # The inactive control has no guaranteed pending shift event; the active
   # drill owns the positive prior-worker recovery claim.
   if [[ $active = yes && ( $version = old || -n ${PRIOR_API:-} ) ]]; then
     test "$count" -gt 0
   elif [[ $version = new ]]; then
     test "$count" = 0
   fi
 done
 if [[ $active = yes ]]; then
   if [[ $hop = cut ]]; then
     finish_child "$listener" || listener_status=$?
     if [ "${listener_status:-0}" != 0 ]; then
       echo "ALERT kitchen listener failed status=${listener_status:-0}" >&2
       exit 1
     fi
     listener=
     node tests/rotation.mjs other 6 201 commit "$scratch/handover" "$scratch/handover-result"
     node tests/rotation.mjs other 6 200 lookup "$scratch/handover-result"
     test "$(sql -c 'select count(*) from payments')" = 3
     test "$(sql -c 'select count(*) from receipts')" = 3
   else
     kitchen 4 "$hop"
     DRAWER_CHECK=count node tests/drawer.mjs
   fi
 fi
 if [ "$active" != yes ]; then sql <tests/check-resolved.sql; fi
 if [[ $SITE = b && $active != yes && $hop = back ]]; then
   sql -c "DELETE FROM table_lab.resolutions WHERE manager='staff-witness-a';
     UPDATE staff SET active=false WHERE id IN (SELECT proposer FROM table_lab.proposals)"
   drawer_fn='public.api_drawer(text,text,text,integer,text,timestamptz,text,text,uuid,integer,text,text)'
   drawer_owner=$(sql -c "SELECT quote_ident(pg_get_userbyid(proowner)) FROM pg_proc WHERE oid='$drawer_fn'::regprocedure")
   drawer_meta(){ sql -c "SELECT proowner,proacl,pg_get_functiondef(oid) FROM pg_proc WHERE oid='$drawer_fn'::regprocedure"; }
   table_owner=$(sql -c "SELECT quote_ident(pg_get_userbyid(relowner)) FROM pg_class WHERE oid='public.drawer_events'::regclass")
   site_owner=$(sql -c "SELECT quote_ident(pg_get_userbyid(relowner)) FROM pg_class WHERE oid='public.installations'::regclass")
   table_meta(){
     sql -c "SELECT oid,relowner,relacl FROM pg_class WHERE oid IN ('public.drawer_events'::regclass,'public.installations'::regclass) ORDER BY oid;
       SELECT oid,tgenabled FROM pg_trigger WHERE NOT tgisinternal ORDER BY oid"
   }
   original_tables=$(table_meta)
   original_meta=$(drawer_meta)
   test -n "$original_tables" && test -n "$original_meta" || exit 1
   test "$(sql -c 'SELECT count(*) FROM table_lab.proposals')" = 1
   proposal=$(sql -c 'SELECT id FROM table_lab.proposals')
   observed=$(DRAWER_CHECK=observe node tests/drawer.mjs)
   financial_state(){
     local rel query='' join=''
     for rel in drawer_events payments receipts payment_allocations shifts intent_authority cash_intents checkouts checkout_requests orders order_items outbox_events no_cash_releases retired_idempotency_keys order_number_seq receipt_number_seq table_lab.{print_jobs,service,ledger,payments,allocations,proposals,retired_proposals,resolutions,count_basis}; do
       query="$query$join SELECT '$rel',to_jsonb(t) FROM (SELECT * FROM ${rel/drawer_events/${1:-drawer_events}}) t"
       join=' UNION ALL'
     done
     sql -c "$query ORDER BY 1,2"
   }
   financial_state >"$scratch/before"
   assert_closed(){
     node tests/rotation.mjs other 6 503 identity
     OBSERVED="$observed" PROPOSAL_ID="$proposal" DRAWER_CHECK=unavailable node tests/drawer.mjs
     financial_state "$@" >"$scratch/after"
     cmp "$scratch/before" "$scratch/after"
   }
   # Keep the original snapshot label while reading the renamed table.
   sql -c 'ALTER TABLE public.drawer_events RENAME TO drill_missing_events'
   node tests/rotation.mjs other 6 503 ready
   assert_closed drill_missing_events
   sql -c 'ALTER TABLE public.drill_missing_events RENAME TO drawer_events'
   test "$(table_meta)" = "$original_tables"
   node tests/rotation.mjs other 6 200 ready
   # A strict installation must fail closed without its drawer entry point.
   sql -c "ALTER FUNCTION $drawer_fn RENAME TO drill_missing_drawer"
   assert_closed
   sql -c "ALTER FUNCTION ${drawer_fn/api_drawer/drill_missing_drawer} RENAME TO api_drawer"
   node tests/rotation.mjs other 6 200 identity
   sql -c "CREATE ROLE drill_owner NOLOGIN; ALTER TABLE public.drawer_events OWNER TO drill_owner;
     ALTER FUNCTION $drawer_fn OWNER TO drill_owner"
   assert_closed
   sql -c "ALTER TABLE public.installations OWNER TO drill_owner"
   assert_closed
   sql -c "ALTER TABLE public.installations OWNER TO $site_owner;
     ALTER TABLE public.drawer_events OWNER TO $table_owner;
     ALTER FUNCTION $drawer_fn OWNER TO $drawer_owner; DROP ROLE drill_owner"
   node tests/rotation.mjs other 6 200 identity
   sql -c 'GRANT pg_read_all_data TO taukei_app WITH INHERIT FALSE, SET TRUE'
   assert_closed
   sql -c 'REVOKE pg_read_all_data FROM taukei_app'
   node tests/rotation.mjs other 6 200 identity
   for table in count_basis retired_proposals; do
     sql -c "ALTER TABLE table_lab.$table DISABLE TRIGGER ${table}_immutable"
     assert_closed
     sql -c "ALTER TABLE table_lab.$table ENABLE TRIGGER ${table}_immutable"
     node tests/rotation.mjs other 6 200 identity
   done
   # Same signature and grants, but 0019 does not handle archive conflicts.
   sql -f db/migrations/0019_serialize_retirement.sql
   assert_closed
   sql -f db/migrations/0020_archive_conflict.sql
   node tests/rotation.mjs other 6 200 identity
   for change in 'SECURITY INVOKER' 'STABLE' 'SET search_path=pg_catalog' 'OWNER TO taukei_app'; do
     sql -c "ALTER FUNCTION $drawer_fn $change"
     assert_closed
     sql -c "ALTER FUNCTION $drawer_fn OWNER TO $drawer_owner"
     sql -f db/migrations/0020_archive_conflict.sql
     node tests/rotation.mjs other 6 200 identity
   done
   # Preserve trigger metadata while changing each routine on the disposable copy.
   for fn in capture_count immutable_audit_row; do
     definition=$(sql -c "SELECT pg_get_functiondef('table_lab.$fn()'::regprocedure)")
     sql -c "ALTER FUNCTION table_lab.$fn() SECURITY DEFINER"
     assert_closed
     sql -c "$definition"
     node tests/rotation.mjs other 6 200 identity
     sql -c "${definition/BEGIN/BEGIN NULL;}"
     assert_closed
     sql -c "$definition"
     node tests/rotation.mjs other 6 200 identity
   done
   restored_tables=$(table_meta)
   restored_meta=$(drawer_meta)
   test "$restored_tables" = "$original_tables"
   test "$restored_meta" = "$original_meta"
   test "$(DRAWER_CHECK=observe node tests/drawer.mjs)" = "$observed"
   # Delay archive insertion on the disposable final copy so both requests overlap.
   sql <<'SQL'
CREATE FUNCTION table_lab.delay_archive() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF pg_trigger_depth()=1 THEN
    INSERT INTO table_lab.retired_proposals SELECT NEW.*;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER delay_archive BEFORE INSERT ON table_lab.retired_proposals
  FOR EACH ROW EXECUTE FUNCTION table_lab.delay_archive();
SQL
   # Force a competing key after lookup. Even a matching injected row must
   # not cause the losing insert to consume the proposal.
   PROPOSAL_ID=$(sql -c 'SELECT id FROM table_lab.proposals') FORCE_CONFLICT=yes DRAWER_CHECK=retire node tests/drawer.mjs
   test "$(sql -c 'SELECT count(*) FROM table_lab.proposals')" = 1
   test "$(sql -c 'SELECT count(*) FROM table_lab.retired_proposals')" = 1
   sql <<'SQL'
TRUNCATE table_lab.retired_proposals;
CREATE OR REPLACE FUNCTION table_lab.delay_archive() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_sleep(1); RETURN NEW; END $$;
SQL
   OBSERVED="$observed" PROPOSAL_ID="$proposal" DRAWER_CHECK=retire node tests/drawer.mjs
   test "$(sql -c 'SELECT count(*) FROM table_lab.retired_proposals')" = 1
 fi
 stop_child "$api"; api=
 sql -c 'ALTER ROLE taukei_app NOLOGIN'
 if [ "$active" = yes ] && [ "$hop" = cut ]; then sql -v phase=abandon -v site="$SITE" -f tests/stale-claim.sql; fi
 echo "$SITE $hop passed"
done
