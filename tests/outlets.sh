#!/usr/bin/env bash
# Disposable local PostgreSQL only. Run from the repository root.
set -euo pipefail
umask 077
scratch=$(mktemp -d /tmp/taukei-outlet.XXXXXXXX)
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
sql -f tests/outlets/fixture.sql
expect(){
  local actual
  actual=$(sql -U "$1" -c "$2")
  [[ $actual == "$3" ]] || { echo "Expected $3, got $actual" >&2; exit 1; }
}
deny(){
  if sql -U "$1" -v VERBOSITY=verbose -c "$2" >"$scratch/out" 2>"$scratch/error"; then
    echo "Unexpected access: $1 $2" >&2; exit 1
  fi
  grep -q '42501' "$scratch/error" || { cat "$scratch/error" >&2; exit 1; }
}
expect operator_a 'SELECT merchant,outlet,ticket FROM sales ORDER BY ticket' $'M|A|7\nM|A|8'
expect outsider 'SELECT merchant,outlet,ticket FROM events' 'X|A|7'
expect regional 'SELECT count(*) FROM events' 4
expect reader_ab 'SELECT count(*) FROM sales' 4
deny operator_a "SELECT record_cash('M','B',10,500)"
deny operator_a "SELECT record_cash('X','A',10,500)"
deny reader_ab "SELECT record_cash('M','A',10,500)"
deny operator_a "INSERT INTO events VALUES('M','B',99)"
deny operator_a "UPDATE access_map SET can_combine=true"
deny operator_a "SELECT * FROM daily('M','2027-03-08','B')"
deny regional "SELECT * FROM daily('X','2027-03-08','A')"
for role in reader_ab operator_a outsider; do
  deny "$role" "COPY (SELECT * FROM daily('M','2027-03-08')) TO STDOUT CSV HEADER"
done
expect regional "SELECT * FROM daily('M','2027-03-08','A')" 'A|1|8500'
expect regional "SELECT * FROM daily('M','2027-03-08','B')" 'B|1|1500'
expect regional "SELECT * FROM daily('M','2027-03-09')" 'ALL|1|100'
expect regional "SELECT * FROM daily('M','2027-03-07')" 'ALL|1|200'
expect regional "COPY (SELECT * FROM daily('M','2027-03-08')) TO STDOUT CSV HEADER" $'outlet_id,tickets,total_sen\nALL,2,10000'
expect regional "COPY (SELECT * FROM daily('M','2027-03-08','A') UNION ALL SELECT * FROM daily('M','2027-03-08','B') ORDER BY 1) TO STDOUT CSV HEADER" $'outlet_id,tickets,total_sen\nA,1,8500\nB,1,1500'
expect regional "WITH parts AS (
  SELECT * FROM daily('M','2027-03-08','A')
  UNION ALL SELECT * FROM daily('M','2027-03-08','B')
) SELECT (sum(tickets),sum(total_sen))=(SELECT tickets,total_sen FROM daily('M','2027-03-08')) FROM parts" t
echo 'PASS scoped access, business day and CSV'

# Keep one cashier connection open across an administrator's committed revoke.
sql -U operator_a <<'SQL' >"$scratch/session"
PREPARE visible AS SELECT count(*) FROM sales;
PREPARE feed AS SELECT count(*) FROM events;
SELECT record_cash('M','A',10,500);
EXECUTE visible;
EXECUTE feed;
\! psql -Xq -U postgres -v ON_ERROR_STOP=1 -c "DELETE FROM access_map WHERE principal='operator_a'"
EXECUTE visible;
EXECUTE feed;
COPY (SELECT * FROM sales) TO STDOUT CSV;
DO $$
BEGIN
  BEGIN
    PERFORM record_cash('M','A',11,500);
    RAISE EXCEPTION 'Revoked write accepted';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM FROM daily('M','2027-03-08','A');
    RAISE EXCEPTION 'Revoked report accepted';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SQL
printf '\n3\n3\n0\n0\n' >"$scratch/expected"
diff -u "$scratch/expected" "$scratch/session"
expect postgres "SELECT count(*) FROM sales WHERE ticket=10" 1
expect postgres "SELECT count(*) FROM events WHERE ticket=10" 1
sql -c "DELETE FROM access_map WHERE principal='regional' AND outlet='B'"
deny regional "SELECT * FROM daily('M','2027-03-08')"
expect regional "SELECT count(*) FROM events WHERE outlet='B'" 0
echo 'PASS prepared reads, event polling, export and write revocation'

# Observe the contender waiting for the first transaction before releasing it.
race(){
  local first=$1 second=$2 first_sql=$3 second_sql=$4 blocked=0 holder contender i
  sql -c "INSERT INTO access_map VALUES('operator_a','M','A',true,false)"
  mkfifo "$scratch/commands"
  psql -XqAt -v ON_ERROR_STOP=1 -U "$first" <"$scratch/commands" >"$scratch/first" &
  holder=$!
  exec 3>"$scratch/commands"
  echo "$first_sql" >&3
  echo '\! touch '"$scratch/ready" >&3
  for ((i=0;i<300;i++)); do [[ -f $scratch/ready ]] && break; sleep .03; done
  [[ -f $scratch/ready ]] || { echo 'Holder failed' >&2; exit 1; }
  PGAPPNAME=contender psql -XqAt -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -U "$second" -c "$second_sql" 3>&- >"$scratch/out" 2>"$scratch/err" &
  contender=$!
  for ((i=0;i<300;i++)); do
    blocked=$(sql -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='contender' AND cardinality(pg_blocking_pids(pid))>0")
    [[ $blocked == 1 ]] && break
    sleep .03
  done
  echo 'COMMIT;' >&3
  exec 3>&-
  wait "$holder"
  if [[ $second == operator_a ]]; then
    if wait "$contender"; then echo 'Revoked write committed' >&2; exit 1; fi
    grep -q 42501 "$scratch/err" || { cat "$scratch/err" >&2; exit 1; }
  else
    wait "$contender" || { cat "$scratch/err" >&2; exit 1; }
  fi
  [[ $blocked == 1 ]] || { echo 'No lock contention observed' >&2; exit 1; }
  rm "$scratch/commands" "$scratch/ready"
  expect postgres "SELECT count(*) FROM access_map WHERE principal='operator_a'" 0
}
revoke="DELETE FROM access_map WHERE principal='operator_a';"
race postgres operator_a "BEGIN; $revoke" "SELECT record_cash('M','A',12,500)"
race operator_a postgres "BEGIN; SELECT record_cash('M','A',13,500);" "$revoke"
for relation in sales events; do
  expect postgres "SELECT ticket FROM $relation WHERE ticket>=11" 13
done
echo 'PASS revoke-first and write-first lock ordering'
