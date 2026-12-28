#!/usr/bin/env bash
# Disposable local PostgreSQL only. Run from the repository root.
set -euo pipefail
if (( $# > 1 )) || [[ $# == 1 && $1 != --mobile && $1 != --web ]]; then
  echo "Usage: $0 [--mobile|--web]" >&2
  exit 2
fi
umask 077
scratch=$(mktemp -d /tmp/taukei-pickup.XXXXXXXX)
cleanup() {
  local rc=$?
  if [[ -f $scratch/data/postmaster.pid ]]; then
    pg_ctl -D "$scratch/data" -m fast -w stop || { echo "Stop failed: $scratch" >&2; exit 1; }
  fi
  if [[ $rc -ne 0 ]]; then echo "Diagnostics retained: $scratch" >&2; return 1; fi
  rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
unset PGSERVICE PGHOSTADDR PGOPTIONS
export PGHOST=$scratch PGUSER=postgres PGDATABASE=taukei PGPORT=5432
initdb -D "$scratch/data" -U postgres -A trust >/dev/null
pg_ctl -D "$scratch/data" -o "-k $scratch -h ''" -l "$scratch/server.log" -w start
createdb taukei
sql(){ psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
expect(){
  local actual
  actual=$(sql -c "SELECT $1")
  [[ $actual == "$2" ]] || { echo "$1 returned $actual, expected $2" >&2; exit 1; }
}
check_race(){
  [[ $results == "$1" ]] || { echo "Race returned $results, expected $1" >&2; exit 1; }
}
sql -f tests/pickup-lab.sql
if [[ ${1:-} == --mobile ]]; then
  node tests/pickup/mobile.mjs
  exit 0
fi
if [[ ${1:-} == --web ]]; then
  node tests/pickup/browser.mjs
  exit 0
fi
expect "reserve_place('seed','1','A')" 1
expect "reserve_place('x','2','C')" hidden
expect "reserve_place('x','2','D')" elapsed
expect "reserve_place('x','2','A',true)" manual

expect "reserve_place('seed','1','A',true)" conflict
expect "reserve_place('','2','A')" invalid
expect "reserve_place('x','','A')" invalid
expect "cancel_place('seed',1,'')" invalid

# Hold a row until both clients are observed waiting inside PostgreSQL.
race(){
  set -e
  local lock=$1 left=$2 right=$3 finish=$4 holder a b blocked=0
  mkfifo "$scratch/control"
  sql <"$scratch/control" >"$scratch/holder" &
  holder=$!
  exec 3>"$scratch/control"
  echo "BEGIN; SELECT id FROM $lock FOR UPDATE;" >&3
  echo "\\! touch $scratch/locked" >&3
  for ((i=0;i<100;i++)); do [[ -f $scratch/locked ]] && break; sleep .03; done
  [[ -f $scratch/locked ]] || { echo "Holder failed to lock $lock" >&2; exit 1; }
  PGAPPNAME=racer sql -c "SELECT $left" 3>&- >"$scratch/a" & a=$!
  PGAPPNAME=racer sql -c "SELECT $right" 3>&- >"$scratch/b" & b=$!
  for ((i=0;i<100;i++)); do
    blocked=$(sql -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='racer' AND wait_event_type='Lock'")
    [[ $blocked == 2 ]] && break
    sleep .03
  done
  sql -c "SELECT pid,wait_event,pg_blocking_pids(pid) FROM pg_stat_activity WHERE application_name='racer'" >>"$scratch/locks"
  if [[ $blocked != 2 ]]; then
    echo "Expected two blocked clients, observed $blocked" >&2
    cat "$scratch/locks" >&2
    exit 1
  fi
  echo "$finish;" >&3
  exec 3>&-
  wait "$holder"
  wait "$a"
  wait "$b"
  rm "$scratch/control" "$scratch/locked"
  LC_ALL=C sort "$scratch/a" "$scratch/b" | paste -sd, -
}
results=$(race "slots WHERE id='A'" "reserve_place('x','2','A')" "reserve_place('y','2','A')" COMMIT)
check_race 2,full
winner=$(sql -c 'SELECT guest FROM reservations WHERE id=2')
expect "reserve_place('$winner','2','A')" 2
expect "reserve_place('$winner','2','B')" conflict
expect "cancel_place('other',2,'a')" denied
results=$(race "reservations WHERE id=2" "cancel_place('$winner',2,'a')" "cancel_place('$winner',2,'b')" COMMIT)
check_race released,repeat
results=$(race "slots WHERE id='A'" "reserve_place('z','3','A')" "reserve_place('z','3','A')" COMMIT)
check_race 3,3
expect "count(*) FROM reservations WHERE cancelled_by_request IS NULL" 2
results=$(race "slots WHERE id='B'" "reserve_place('x','4','B')" "reserve_place('y','4','B')" "UPDATE slots SET cutoff=clock_timestamp() WHERE id='B'; COMMIT")
check_race elapsed,elapsed
sql -c "UPDATE slots SET cutoff=clock_timestamp() WHERE id='A'"
expect "cancel_place('z',3,'late')" late
expect "cancel_place('$winner',2,(SELECT cancelled_by_request FROM reservations WHERE id=2))" recovered
expect "reserve_place('z','3','A')" 3
expect "count(*) FROM reservations" 3
expect "reserve_place('$winner','2','A')" 2
expect "count(*) FROM reservations WHERE cancelled_by_request IS NULL" 2
sql -c "UPDATE slots SET cutoff=now()+interval '1 hour' WHERE id='B';
  UPDATE slots SET published=true WHERE id='C';"
results=$(race "slots WHERE id IN ('B','C')" "reserve_place('r','same','B')" "reserve_place('r','same','C')" ROLLBACK)
check_race 4,conflict
before=$(sql -c "BEGIN; SELECT cancel_place('r',4,'abort');
  SELECT cancelled_by_request FROM reservations WHERE id=4; ROLLBACK;")
[[ $before == $'released\nabort' ]]
expect "count(*) FROM reservations WHERE id=4 AND cancelled_by_request IS NULL" 1
expect "cancel_place('r',4,'retry')" released
expect "count(*) FROM reservations WHERE slot IN ('B','C')" 1

sql -c "UPDATE slots SET cutoff=now()+interval '1 hour' WHERE id='A'"
results=$(race "slots WHERE id='A'" "cancel_place('seed',1,'a')" "cancel_place('z',3,'b')" "UPDATE slots SET cutoff=clock_timestamp() WHERE id='A'; COMMIT")
check_race late,late
sql -c "BEGIN; SELECT reserve_place('trial','undo','B'); ROLLBACK;"
expect "count(*) FROM reservations WHERE guest='trial'" 0
persisted=$(sql -c "SELECT reserve_place('persist','ok','B')")
[[ $persisted =~ ^[0-9]+$ ]]
pg_ctl -D "$scratch/data" -m fast -w restart -l "$scratch/server.log"
expect "reserve_place('persist','ok','B')" "$persisted"
expect "count(*) FROM reservations WHERE guest='persist'" 1
expect "count(*) FROM reservations WHERE slot='A' AND cancelled_by_request IS NULL" 2
echo 'Pickup PostgreSQL rehearsal passed'
