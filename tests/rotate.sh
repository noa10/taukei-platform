#!/usr/bin/env bash
# Disposable Linux Compose projects only. Run from repository root.
set -euo pipefail
umask 077
scratch=$(mktemp -d)
export TLS_UID=$(id -u) TLS_GID=$(id -g)
test "$TLS_UID" != 0
dc(){ docker compose -p "$project" -f infrastructure/docker/compose.yaml -f infrastructure/docker/mtls.yaml -f "$scratch/image.yaml" "$@"; }
sql(){ dc exec -T db psql -XqAt -U postgres -d taukei -v ON_ERROR_STOP=1 "$@"; }
pin(){ openssl x509 -in "$KEY_DIR/$1.crt" -noout -sha256 -fingerprint |cut -d= -f2; }
probe(){ node tests/rotation.mjs "$@"; }
up(){ dc up -d --no-build --wait --wait-timeout 100; }
active=no
cleanup(){ if [ "${bridge_owned:-}" = yes ]; then rm -f "$SHIFT_BRIDGE"/{ca.crt,till.key,till.crt,cashier.token}; fi; if declare -F control_dc >/dev/null; then control_dc down -v; fi; if [ "$active" = yes ];then dc down -v;fi; rm -rf "$scratch"; }
trap cleanup EXIT
image="taukei-drill-$(openssl rand -hex 6)"
printf 'services:\n  api:\n    image: %s\n  worker:\n    image: %s\n' "$image" "$image" >"$scratch/image.yaml"
docker build -t "$image" -f infrastructure/docker/Dockerfile .
docker image inspect "$image" --format '{{.Id}}'
for SITE in a b; do
  project="$image-$SITE"
  export SITE API_PORT=${LAB_PORT:-13491}
  export KEY_DIR="$scratch/$SITE" TLS_DIR="$scratch/$SITE/runtime"
  mkdir -p "$TLS_DIR"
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
  export PROBE_PIN=$(pin probe) DEVICE_PINS=$(pin till)
  export OWNER_PASSWORD=$(openssl rand -hex 32) APP_PASSWORD=$(openssl rand -hex 32) JWT_KEY=$(openssl rand -hex 40)
  export TAUKEI_DRAWER=synthetic TAUKEI_TABLE_LAB=synthetic
  active=yes
  dc up -d --wait db
  sql -f /fixtures/migrations/0007_strict_cash.sql
  sql -f /fixtures/migrations/0010_drawer.sql

  sql <tests/membership.sql
  sql -f /fixtures/migrations/0012_table_lab.sql
  sql -c 'CREATE DATABASE lab_history TEMPLATE taukei'
  history_sql(){ dc exec -T db psql -XqAt -U postgres -d lab_history -v ON_ERROR_STOP=1 "$@"; }
  history_sql <tests/lab-history.sql
  history_snapshot(){
    history_sql <<'SQL'
SELECT to_jsonb(t) FROM table_lab.allocations t ORDER BY 1;
SELECT to_jsonb(t)-'shift_id' FROM table_lab.payments t ORDER BY 1;
SELECT to_jsonb(t) FROM receipts t ORDER BY 1;
SELECT to_jsonb(t) FROM orders t ORDER BY 1;
SELECT to_jsonb(t) FROM payments t ORDER BY 1;
SELECT to_jsonb(t) FROM payment_allocations t ORDER BY 1;
SELECT last_value,is_called FROM receipt_number_seq;
SELECT last_value,is_called FROM order_number_seq;
SQL
  }
  original_history=$(history_snapshot)
  migration=/fixtures/migrations/0015_lab_print.sql
  if history_sql -f "$migration" 2>"$scratch/refused"; then exit 1; fi
  grep -q 'Fresh drawer fixture required' "$scratch/refused"
  history_sql -c 'UPDATE payment_allocations SET amount_sen=1499'
  corrupted_history=$(history_snapshot)
  if history_sql -c "SET taukei.lab_import='synthetic'" -f "$migration" 2>"$scratch/refused"; then exit 1; fi
  grep -q 'Incomplete counter history' "$scratch/refused"
  test "$(history_sql -c "SELECT to_regclass('table_lab.print_jobs') IS NULL")" = t
  test "$corrupted_history" = "$(history_snapshot)"
  history_sql -c 'UPDATE payment_allocations SET amount_sen=1500'
  history_sql -c 'UPDATE table_lab.allocations SET amount=999 WHERE ticket=3'
  if history_sql -v VERBOSITY=verbose -c "SET taukei.lab_import='synthetic'" -f "$migration" 2>"$scratch/refused"; then exit 1; fi
  grep -q '23502:' "$scratch/refused"
  test "$(history_sql -c "SELECT to_regclass('table_lab.print_jobs') IS NULL")" = t
  history_sql -c 'UPDATE table_lab.allocations SET amount=1000 WHERE ticket=3'
  history_sql -c "INSERT INTO shifts(id,staff_id,opened_at,closed_at,opening_float_sen,outlet_id)
    VALUES('ambiguous','staff-cashier-a',now()-interval '1 day',now(),0,'outlet-synthetic')"
  if history_sql -v VERBOSITY=verbose -c "SET taukei.lab_import='synthetic'" -f "$migration" 2>"$scratch/refused"; then exit 1; fi
  grep -q '21000:' "$scratch/refused"
  history_sql -c "DELETE FROM shifts WHERE id='ambiguous'"
  test "$original_history" = "$(history_snapshot)"
  history_sql -c "SET taukei.lab_import='synthetic'" -f "$migration"
  if history_sql -v VERBOSITY=verbose -c "SET taukei.lab_import='synthetic'" -f "$migration" 2>"$scratch/refused"; then exit 1; fi
  grep -q '42701:' "$scratch/refused"
  test "$original_history" = "$(history_snapshot)"
  test "$(history_sql -c 'SELECT count(*),sum(amount_sen),(SELECT count(*) FROM table_lab.print_jobs) FROM table_lab.ledger')" = '2|10000|0'
  history_sql <tests/witness-history.sql
  legacy=$(history_sql -c 'SELECT to_jsonb(r) FROM table_lab.resolutions r')
  history_sql -f /fixtures/migrations/0016_drawer_witness.sql
  history_sql -f /fixtures/migrations/0017_count_basis.sql
  history_sql <tests/legacy-retirement.sql
  history_sql -f /fixtures/migrations/0018_immutable_count_basis.sql
  history_sql -f /fixtures/migrations/0019_serialize_retirement.sql
  history_sql -f /fixtures/migrations/0020_archive_conflict.sql
  history_sql <tests/legacy-retirement-check.sql
  test -n "$legacy"
  test "$legacy" = "$(history_sql -c 'SELECT to_jsonb(r) FROM table_lab.resolutions r')"
  test "$(history_sql -c 'SELECT count(*) FROM table_lab.proposals')" = 0
  test "$original_history" = "$(history_snapshot)"
  sql -c 'DROP DATABASE lab_history'
  echo "$SITE historical import rollback and reapply passed, no print jobs"
  sql -f /fixtures/migrations/0015_lab_print.sql
  sql -f /fixtures/migrations/0016_drawer_witness.sql
  sql -f /fixtures/migrations/0017_count_basis.sql
  sql -f /fixtures/migrations/0018_immutable_count_basis.sql
  sql -f /fixtures/migrations/0019_serialize_retirement.sql
  sql -f /fixtures/migrations/0020_archive_conflict.sql
  sql <tests/witness.sql
  if [ "$SITE" = a ]; then
    control_dc(){ (export SITE=b API_PORT=3102; project="$image-control"; dc "$@"); }
    control_dc up -d --wait db
    control(){ control_dc exec -T db pg_dump -U postgres --data-only taukei | sed '/^\\/d' | sha256sum; }
    baseline=$(control)
  fi
  up
  probe till 1 401
  sql -c 'CREATE OR REPLACE TRIGGER no_shift_on_hold BEFORE INSERT OR UPDATE OF opening_float_sen ON shifts FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold()'
  probe till 2 503
  sql -c 'CREATE OR REPLACE TRIGGER no_shift_on_hold BEFORE INSERT OR UPDATE OF closed_at ON shifts FOR EACH ROW EXECUTE FUNCTION table_lab.guard_hold()'
  sql -c 'ALTER TABLE receipts DISABLE TRIGGER post_counter'
  probe till 2 503
  sql -c 'ALTER TABLE receipts ENABLE TRIGGER post_counter'
  sql -c 'ALTER TABLE outlet_memberships DISABLE TRIGGER membership_rotation'
  probe till 2 503
  sql -c 'ALTER TABLE outlet_memberships ENABLE TRIGGER membership_rotation'
  sql -c 'GRANT USAGE ON SCHEMA table_lab TO taukei_app'
  probe till 2 503
  sql -c 'REVOKE USAGE ON SCHEMA table_lab FROM taukei_app'
  sql -c 'GRANT UPDATE(price_sen) ON menu_items TO taukei_app'
  probe till 2 503
  sql -c 'REVOKE UPDATE(price_sen) ON menu_items FROM taukei_app'
  for routine in admin_bind_installation api_retire_idempotency_key; do
    sql -c "GRANT EXECUTE ON FUNCTION $routine TO taukei_app"
    probe till 2 503
    sql -c "REVOKE EXECUTE ON FUNCTION $routine FROM taukei_app"
  done
  sql -c 'ALTER TABLE cash_intents DISABLE TRIGGER register_quote'
  probe till 2 503
  sql -c 'ALTER TABLE cash_intents ENABLE TRIGGER register_quote'
  sql -c 'REVOKE EXECUTE ON FUNCTION api_confirm_cash FROM taukei_app'
  probe till 2 503
  sql -c 'GRANT EXECUTE ON FUNCTION api_confirm_cash TO taukei_app'
  if [ "${TABLE_BROWSER:-no}" = yes ]; then
    node --input-type=module <<'JS'
import {token} from './scripts/token.mjs'
import {writeFileSync} from 'node:fs'
for(const role of ['manager','cashier','kitchen']){
  writeFileSync(process.env.KEY_DIR+'/'+role+'.token',token(process.env.JWT_KEY,process.env.SITE,'staff-'+role+'-a',2),{mode:0o600,flag:'wx'})
}
JS
    TAUKEI_LAB_DIR="$KEY_DIR" node apps/web/rehearsal/browser.mjs
    test "$(sql -c 'SELECT count(*),sum(amount) FROM table_lab.payments')" = "1|6400"
    test "$(sql -c 'SELECT count(*) FROM payments')" = 0
    # Only this freshly created disposable project, before the independent three-ticket drill.
    sql -c 'TRUNCATE table_lab.ledger, table_lab.print_jobs, table_lab.allocations, table_lab.payments, table_lab.service'
  fi
  node tests/rotation.mjs till 2 200 identity
  probe other 2 403
  (cd "$KEY_DIR"
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=rotated -keyout new.key -out new.csr
    printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n' >ext
    openssl x509 -req -in new.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out new.crt
    dcpath="$TLS_DIR"
    cp new.crt "$dcpath/server.crt"
    cp new.key "$dcpath/server.key"
  )
  export DEVICE_PINS=$(pin other)
  up
  probe till 2 403
  sql -c "UPDATE staff SET active=false,session_version=session_version+1 WHERE id='staff-cashier-a'"
  probe other 2 401
  sql -c "UPDATE staff SET active=true WHERE id='staff-cashier-a'"
  probe other 2 401
  probe other 3 401
  sql -c "UPDATE outlet_memberships SET active=false WHERE staff_id='staff-cashier-a'"
  sql -c "UPDATE outlet_memberships SET active=true WHERE staff_id='staff-cashier-a'"
  probe other 4 401
  if [ "$SITE" = a ] && [ -n "${SHIFT_BRIDGE:-}" ]; then
    test "$API_PORT" = 3101
    mkdir -m700 "$SHIFT_BRIDGE"
    bridge_owned=yes
    cp "$KEY_DIR/ca.crt" "$SHIFT_BRIDGE/"
    cp "$KEY_DIR/other.key" "$SHIFT_BRIDGE/till.key"
    cp "$KEY_DIR/other.crt" "$SHIFT_BRIDGE/till.crt"
    node --input-type=module -e "import {token} from './scripts/token.mjs';process.stdout.write(token(process.env.JWT_KEY,'a',undefined,6))" >"$SHIFT_BRIDGE/cashier.token"
    touch "$SHIFT_BRIDGE/ready"
    for i in {1..150}; do [ ! -f "$SHIFT_BRIDGE/complete" ] || break; sleep 1; done
    test -f "$SHIFT_BRIDGE/complete"
    rm -f "$SHIFT_BRIDGE"/{ca.crt,till.key,till.crt,cashier.token}
  else
    probe other 6 201
  fi
  sql <tests/prepared-hold.sql
  node tests/table-lab.mjs
  test "$(sql -c "SELECT count(*),sum(amount),count(distinct receipt) FROM table_lab.allocations")" = "3|8500|3"
  test "$(sql -c "SELECT count(*),sum(amount) FROM table_lab.payments")" = "1|8500"
  report_day=$(sql -c "SELECT business_date FROM checkouts WHERE shift_id='shift-synthetic-001' AND status='paid' ORDER BY paid_at DESC LIMIT 1")
  test -n "$report_day"
  REPORT_DAY="$report_day" node tests/drawer.mjs
  sql <tests/shift-check.sql
  RESOLVE=yes node tests/drawer.mjs
  sql <tests/check-resolved.sql
  if [ "$SITE" = b ]; then sql <tests/witness-hold.sql; fi
  test "$(sql -c 'SELECT current_register_quote()')" = t
  test "$(sql -c 'SELECT count(*) FROM shifts WHERE closed_at IS NULL')" = 0
  if [ "$SITE" = a ]; then
    test "$baseline" = "$(control)"
    control_dc down -v
    unset -f control_dc
    echo 'B control database data dump unchanged'
  fi
  test "$(sql -c 'SELECT count(*) FROM payments')" = 1
  dc stop api worker
  sql -c 'ALTER ROLE taukei_app NOLOGIN'
  dc exec -T db createdb -U postgres recovery
  dc exec -T db pg_dump -U postgres -Fc taukei | dc exec -T db pg_restore -U postgres --exit-on-error -d recovery
  sql -d recovery -c 'REVOKE TEMP ON DATABASE recovery FROM PUBLIC'
  test "$(sql -d recovery -c "select has_database_privilege('taukei_app',current_database(),'TEMP,CREATE')")" = f
  for table in table_lab.count_basis table_lab.retired_proposals table_lab.proposals table_lab.resolutions table_lab.ledger table_lab.print_jobs table_lab.service table_lab.payments table_lab.allocations staff shifts intent_authority cash_intents drawer_events orders order_items payments receipts checkout_requests outbox_events order_number_seq receipt_number_seq; do
    q="select to_jsonb(t) from (select * from $table) t order by 1"
    case "$table" in *_seq) q="select last_value,is_called from $table";; esac
    original=$(sql -c "$q")
    restored=$(sql -d recovery -c "$q")
    test "$original" = "$restored"
    echo "$SITE verified $table"
  done
  test "$(sql -d recovery -c "select session_version from staff where id='staff-cashier-a'")" = 6
  before=$(sql -d recovery -c 'select to_jsonb(i) from order_items i order by 1')
  sql -d recovery -c "update menu_items set active=false,price_sen=1400 where id='nasi-lemak-ayam'"
  sql -d recovery <scripts/menu-preview.sql | node -e '
    const menu=JSON.parse(require("node:fs").readFileSync(0,"utf8"))
    const item=menu.items.find(i=>i.id==="nasi-lemak-ayam")
    if(menu.checkoutEnabled!==false||item.available||item.priceSen!==1400||!item.modifiers.length||item.modifiers.some(m=>m.available))process.exit(1)'
  after=$(sql -d recovery -c 'select to_jsonb(i) from order_items i order by 1')
  test -n "$before" && test "$before" = "$after" || exit 1
  echo "$SITE fenced same-cluster restore and menu preview passed"
  dc down -v
  active=no
done
docker image rm "$image"
