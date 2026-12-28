#!/usr/bin/env bash
# Disposable local PostgreSQL only. Run from the repository root.
set -euo pipefail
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
sql -f tests/pickup-lab.sql
expect "reserve_place('seed','1','A')" 1
expect "reserve_place('x','2','C')" hidden
expect "reserve_place('x','2','D')" elapsed
expect "reserve_place('x','2','A',true)" manual

# Hold a row until both clients are observed waiting inside PostgreSQL.
race(){
  local lock=$1 left=$2 right=$3 finish=$4 holder a b blocked=0
  mkfifo "$scratch/control"
  sql <"$scratch/control" >"$scratch/holder" &
  holder=$!
  exec 3>"$scratch/control"
  echo "BEGIN; SELECT id FROM $lock FOR UPDATE;" >&3
  echo "\\! touch $scratch/locked" >&3
  for ((i=0;i<100;i++)); do [[ -f $scratch/locked ]] && break; sleep .03; done
  [[ -f $scratch/locked ]]
  PGAPPNAME=racer sql -c "SELECT $left" 3>&- >"$scratch/a" & a=$!
  PGAPPNAME=racer sql -c "SELECT $right" 3>&- >"$scratch/b" & b=$!
  for ((i=0;i<100;i++)); do
    blocked=$(sql -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='racer' AND wait_event_type='Lock'")
    [[ $blocked == 2 ]] && break
    sleep .03
  done
  echo "$finish;" >&3
  exec 3>&-
  wait "$holder"
  wait "$a"
  wait "$b"
  [[ $blocked == 2 ]]
  rm "$scratch/control" "$scratch/locked"
  results=$(sort "$scratch/a" "$scratch/b" | paste -sd, -)
  echo "$results"
}
race "slots WHERE id='A'" "reserve_place('x','2','A')" "reserve_place('y','2','A')" COMMIT
[[ $results == 2,full ]]
winner=$(sql -c 'SELECT guest FROM reservations WHERE id=2')
expect "reserve_place('$winner','2','A')" 2
expect "reserve_place('$winner','2','B')" conflict
expect "cancel_place('other',2,'a')" denied
race "reservations WHERE id=2" "cancel_place('$winner',2,'a')" "cancel_place('$winner',2,'b')" COMMIT
[[ $results == released,repeat ]]
race "slots WHERE id='A'" "reserve_place('z','3','A')" "reserve_place('z','3','A')" COMMIT
[[ $results == 3,3 ]]
expect "count(*) FROM reservations WHERE cancelled_by_request IS NULL" 2
race "slots WHERE id='B'" "reserve_place('x','4','B')" "reserve_place('y','4','B')" "UPDATE slots SET cutoff=clock_timestamp() WHERE id='B'; COMMIT"
[[ $results == elapsed,elapsed ]]
sql -c "UPDATE slots SET cutoff=clock_timestamp() WHERE id='A'"
expect "cancel_place('z',3,'late')" late
expect "cancel_place('$winner',2,(SELECT cancelled_by_request FROM reservations WHERE id=2))" recovered
expect "reserve_place('z','3','A')" 3
expect "count(*) FROM reservations" 3
expect "reserve_place('$winner','2','A')" 2
expect "count(*) FROM reservations WHERE cancelled_by_request IS NULL" 2
sql -c "UPDATE slots SET cutoff=now()+interval '1 hour' WHERE id='B';
  UPDATE slots SET published=true WHERE id='C';"
race "slots WHERE id IN ('B','C')" "reserve_place('r','same','B')" "reserve_place('r','same','C')" ROLLBACK
[[ $results == 4,conflict ]]
sql -c "BEGIN; SELECT cancel_place('r',4,'abort'); ROLLBACK;"
expect "count(*) FROM reservations WHERE id=4 AND cancelled_by_request IS NULL" 1
expect "cancel_place('r',4,'retry')" released
expect "count(*) FROM reservations WHERE slot IN ('B','C')" 1
echo 'Pickup PostgreSQL rehearsal passed'
