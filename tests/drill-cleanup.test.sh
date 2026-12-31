#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
helper="$here/drill-cleanup.sh"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

expect_success() {
  local name=$1 body=$2 t0=$SECONDS
  echo "RUN pass $name"
  if ! DRILL_HELPER="$helper" bash -c "$body"; then
    echo "FAIL expected pass: $name" >&2
    exit 1
  fi
  echo "OK pass $name ($((SECONDS-t0))s)"
}

expect_failure() {
  local name=$1 expected_rc=$2 body=$3 t0=$SECONDS
  echo "RUN fail $name"
  set +e
  DRILL_HELPER="$helper" bash -c "$body" >"$tmp/out" 2>&1
  local rc=$?
  set -e
  echo "DONE fail $name rc=$rc ($((SECONDS-t0))s)"
  if [ "$rc" -ne "$expected_rc" ]; then
    echo "FAIL $name: expected rc=$expected_rc got rc=$rc" >&2
    cat "$tmp/out" >&2
    exit 1
  fi
}

# 1. Normal stop of an idle group removes scratch.
expect_success normal "scratch=\$(mktemp -d '$tmp/ok.XXXXXX'); source '$helper'; start_child api sleep 30; stop_child \"\$api\"; api="

# 2. Grandchildren in the same process group are reaped; ignoring TERM triggers KILL quickly.
expect_success grandchildren "$(cat <<'TEST'
  set -eu
  scratch=$(mktemp -d)
  source "$DRILL_HELPER"
  start_child worker bash -c '
    trap "" TERM
    sleep 60 &
    echo "$!" > "$1/ready"
    exec sleep 60
  ' _ "$scratch"
  for i in {1..100}; do
    [ -s "$scratch/ready" ] && break
    sleep 0.02
  done
  read -r grandchild < "$scratch/ready"
  kill -TERM -- "-$worker"
  sleep 0.2
  kill -0 "$worker"
  kill -0 "$grandchild"
  escalated_group=
  kill() {
    if [ "$1" = -KILL ]; then escalated_group=$3; fi
    builtin kill "$@"
  }
  start=$SECONDS
  stop_child "$worker" 1
  [ "$escalated_group" = "-$worker" ]
  if group_running "$worker"; then exit 8; else [ "$?" = 1 ]; fi
  [ $((SECONDS-start)) -lt 8 ]
  worker=
TEST
)"

# 3. A child that fails on its own (exit 7) fails cleanup and retains scratch.
expect_failure crashed 1 "scratch=\$(mktemp -d '$tmp/crash.XXXXXX'); source '$helper'; echo \"\$scratch\" > '$tmp/crash.path';
  start_child api bash -c 'exit 7'; sleep 0.2; false"

expect_failure crash_on_exit0 1 "scratch=\$(mktemp -d '$tmp/crash0.XXXXXX'); source '$helper'; echo \"\$scratch\" > '$tmp/crash0.path';
  start_child api bash -c 'exit 7'; sleep 0.2; stop_child \"\$api\""

for p in "$tmp"/crash.path "$tmp"/crash0.path; do
  d=$(cat "$p"); [ -d "$d" ] || { echo "FAIL expected retained scratch $d" >&2; exit 1; }; rm -rf -- "$d"
done

expect_failure missing_command 1 "scratch=\$(mktemp -d '$tmp/missing.XXXXXX'); source '$helper'; start_child api '$tmp/nonexistent'; sleep .2; exit 0"
expect_failure failed_removal 1 "scratch=\$(mktemp -d '$tmp/remove.XXXXXX'); source '$helper'; rm(){ return 1; }; exit 143"

# 4. Original nonzero exit code is preserved when stop also fails.
expect_failure original_rc 37 "scratch=\$(mktemp -d '$tmp/orig.XXXXXX'); source '$helper';
  start_child api bash -c 'exit 7'; sleep 0.2; exit 37"

# 5. Simulated pg_ctl failures: fast stop failure with successful immediate stop still flags failure,
#    status!=3 flags failure, leftover postmaster.pid flags failure, non-running cluster at stop is fine.
cat > "$tmp/pg_ctl" <<'STUB'
#!/usr/bin/env bash
set -u
dir=
prev=
for a in "$@"; do [ "$prev" = -D ] && dir=$a; prev=$a; done
mode=${STUB_MODE:-ok}
cmd=${@: -1}
if [ "$mode" = crash_status ]; then [ "$cmd" = status ] && exit 1; fi
if [ "$cmd" = start ]; then touch "$dir/running"; exit 0; fi
if [ "$cmd" = stop ]; then
  if [ "$mode" = never_stops ]; then exit 1; fi
  if [ "$mode" = fast_fails ] && [[ " $* " != *" immediate "* ]]; then exit 1; fi
  rm -f "$dir/running"; exit 0
fi
if [ "$cmd" = status ]; then
  [ -f "$dir/running" ] && exit 0
  [ "$mode" = post_error ] && exit 4
  exit 3
fi
exit 0
STUB
chmod +x "$tmp/pg_ctl"

for mode in fast_fails never_stops post_error; do
  expect_failure "pg_ctl_$mode" 1 "export PATH='$tmp':\$PATH STUB_MODE=$mode; scratch=\$(mktemp -d '$tmp/pg-$mode.XXXXXX'); echo \"\$scratch\" > '$tmp/pg.path'; source '$helper';
    mkdir \"\$scratch/data\"; start_cluster data \"\$scratch\"; exit 0"
  d=$(cat "$tmp/pg.path"); [ -d "$d" ] || { echo "FAIL expected retained pg scratch ($mode)" >&2; exit 1; }; rm -rf -- "$d"
done

expect_failure pg_ctl_crash_status 1 "export PATH='$tmp':\$PATH STUB_MODE=crash_status; scratch=\$(mktemp -d '$tmp/pgc.XXXXXX'); echo \"\$scratch\" > '$tmp/pg.path'; source '$helper';
  mkdir \"\$scratch/data\"; start_cluster data \"\$scratch\"; exit 0"
d=$(cat "$tmp/pg.path"); rm -rf -- "$d"

expect_success pg_stopped_before_cleanup "export PATH='$tmp':\$PATH STUB_MODE=ok; scratch=\$(mktemp -d '$tmp/pgs.XXXXXX'); source '$helper';
  mkdir \"\$scratch/data\"; start_cluster data \"\$scratch\"; pg_ctl -D \"\$scratch/data\" -m fast stop"

# 6. The drills use errexit. Stopping a healthy child must not end them early.
expect_success errexit_stop "set -euo pipefail; scratch=\$(mktemp -d '$tmp/errexit.XXXXXX'); source '$helper';
  start_child api sleep 30; stop_child \"\$api\"; api=; echo reached > '$tmp/errexit.reached'"
[ -f "$tmp/errexit.reached" ] || { echo 'FAIL drill ended at stop_child' >&2; exit 1; }

# 7. PIDs inherited through the environment belong to someone else and must survive.
#    The bystander leads its own group, so stop_child could really signal it.
perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' -- sleep 60 & bystander=$!
for i in {1..50}; do kill -0 -- "-$bystander" 2>/dev/null && break; sleep 0.1; done
kill -0 -- "-$bystander"
expect_success inherited_pids "export api=$bystander worker=$bystander monitor=$bystander listener=$bystander drill=$bystander;
  bash -c \"set -euo pipefail; scratch=\\\$(mktemp -d '$tmp/inherit.XXXXXX'); source '$helper'; true\""
kill -0 "$bystander" 2>/dev/null || { echo 'FAIL inherited PID was stopped' >&2; exit 1; }
kill "$bystander"; wait "$bystander" 2>/dev/null || true

# 8. Stopping a parent drill stops the nested drill and the processes the nested drill owns.
nested="drill-nested-$$-$RANDOM"
cat > "$tmp/nested.sh" <<NESTED
set -euo pipefail
scratch=\$(mktemp -d '$tmp/nested.XXXXXX')
source '$helper'
start_child worker bash -c 'exec -a $nested sleep 60'
touch '$tmp/nested.ready'
sleep 60
NESTED
expect_failure nested_drill 9 "set -euo pipefail; scratch=\$(mktemp -d '$tmp/outer.XXXXXX'); source '$helper';
  start_child drill bash '$tmp/nested.sh';
  for i in {1..50}; do [ -f '$tmp/nested.ready' ] && break; sleep 0.1; done;
  [ -f '$tmp/nested.ready' ]; exit 9"
if ps -eo command= | grep -F "$nested" | grep -v grep >/dev/null; then echo 'FAIL nested process survived' >&2; exit 1; fi
for d in "$tmp"/nested.?????? "$tmp"/outer.??????; do
  [ ! -d "$d" ] || { echo "FAIL scratch left behind: $d" >&2; exit 1; }
done

expect_success empty_clusters "scratch=\$(mktemp -d '$tmp/empty.XXXXXX'); source '$helper'; true"
# The leader exits successfully, leaving a live descendant in its session.
for action in stop_child finish_child; do
  expect_failure "unknown_$action" 1 "set -eu; scratch='$tmp/$action'; mkdir \"\$scratch\"; source '$helper'
    start_child api bash -c 'sleep 30 & sleep .2'
    sleep .4
    ps(){ return 1; }
    kill(){ return 1; }
    rc=0; $action \"\$api\" || rc=\$?
    alive=0; builtin kill -0 -- \"-\$api\" && alive=1
    builtin kill -KILL -- \"-\$api\" || exit 8
    [ \"\$alive/\$rc/\$failed_stop\" = 1/1/1 ] || exit 9
    exit 0"
  test -d "$tmp/$action"
done
expect_failure malformed 1 "scratch='$tmp/malformed'; mkdir \"\$scratch\"; source '$helper'
  ps(){ echo garbage; }; finish_child 999999 || true"
test -d "$tmp/malformed"

expect_failure incomplete 1 "scratch='$tmp/incomplete'; mkdir \"\$scratch\"; source '$helper'
  ps(){ echo '1 1 S'; }; finish_child 999999 || true"
test -d "$tmp/incomplete"
expect_failure escalation 1 "scratch='$tmp/escalation'; mkdir \"\$scratch\"; source '$helper'
  ps(){ echo '1 1 S'; return 1; }; kill(){ return 0; }; stop_child 999999 0 || true"
test -d "$tmp/escalation"

expect_success transient_state "scratch='$tmp/transient'; source '$helper'; ps(){ echo \"\$\$ 999999 ?\"; }; group_running 999999 || exit 9"

# A failed process-group readiness check must still stop the recorded child.
expect_failure startup_failure 1 "set -eu; scratch='$tmp/startup'; mkdir \"\$scratch\"; source '$helper'
  ps(){ if [ \"\$1\" = -o ] && [ \"\$2\" = pgid= ]; then printf '%s\\n' \"\$4\" > '$tmp/startup.pid'; printf '999999\\n'; else command ps \"\$@\"; fi; }
  start_child api sleep 60"
read -r startup_pid < "$tmp/startup.pid"
! kill -0 "$startup_pid" 2>/dev/null || { echo 'FAIL child survived startup failure' >&2; exit 1; }
[ -d "$tmp/startup" ] || { echo 'FAIL expected retained startup scratch' >&2; exit 1; }

# Deliver HUP during startup polling while the pre-session child ignores TERM.
hup_started=$SECONDS
expect_failure startup_hup 129 "set -eu; scratch='$tmp/hup'; mkdir \"\$scratch\"; source '$helper'
  perl(){ trap '' TERM; touch '$tmp/hup.ready'; exec sleep 60; }
  kill(){ if [ \"\$1\" = -KILL ]; then printf '%s\\n' \"\$2\" > '$tmp/hup.killed'; fi; builtin kill \"\$@\"; }
  ps(){ if [ \"\$1\" = -o ] && [ \"\$2\" = pgid= ]; then
      for i in {1..100}; do [ -f '$tmp/hup.ready' ] && break; sleep .02; done
      [ -f '$tmp/hup.ready' ] || exit 8
      printf '%s\\n' \"\$4\" > '$tmp/hup.pid'; kill -HUP \"\$\$\"; printf '999999\\n'
    else command ps \"\$@\"; fi; }
  start_child api sleep 60"
[ $((SECONDS-hup_started)) -lt 15 ] || { echo 'FAIL pre-session stop exceeded deadline' >&2; exit 1; }
read -r hup_pid < "$tmp/hup.pid"
[ "$(<"$tmp/hup.killed")" = "$hup_pid" ] || { echo 'FAIL expected direct PID escalation' >&2; exit 1; }
! kill -0 "$hup_pid" 2>/dev/null || { echo 'FAIL child survived HUP during startup' >&2; exit 1; }
[ ! -d "$tmp/hup" ] || { echo 'FAIL HUP scratch not removed' >&2; exit 1; }

echo "drill cleanup tests passed"
