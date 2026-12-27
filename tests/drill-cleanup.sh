# Bounded process and PostgreSQL cleanup for synthetic drills. Source after setting scratch.
api= worker= monitor= listener= drill= failed_stop=0
stopped_pids=" "
clusters=()

start_child() {
  local name=$1
  shift
  local pidfile pid pgid i
  pidfile=$(mktemp "${TMPDIR:-/tmp}/taukei-child.XXXXXX")
  if ! node --input-type=module -e "import {spawn} from 'node:child_process';import fs from 'node:fs';const [file,...args]=process.argv.slice(1);const child=spawn(process.execPath,['tests/child-supervisor.mjs',...args],{detached:true,stdio:'inherit'});fs.writeFileSync(file,String(child.pid));child.unref()" "$pidfile" "$@" || ! pid=$(cat "$pidfile"); then
    rm -f -- "$pidfile"
    failed_stop=1
    echo "ALERT could not start detached child: $*" >&2
    return 1
  fi
  rm -f -- "$pidfile"
  # spawn(detached) creates a new process group led by the child before it runs.
  for i in {1..100}; do
    kill -0 "$pid" 2>/dev/null || break
    pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ') || true
    [ "$pgid" = "$pid" ] && break
    sleep 0.02
  done
  if [ "$pgid" != "$pid" ]; then
    failed_stop=1
    echo "ALERT child $pid did not establish its own process group (pgid=$pgid)" >&2
    return 1
  fi
  printf -v "$name" '%s' "$pid"
}

group_running() {
  # Zombies are already dead and remain visible to kill -0 until wait reaps them.
  [ -n "${1:-}" ] || return 1
  ps -eo pgid=,stat= 2>/dev/null | awk -v g="$1" '$1 == g && $2 !~ /^Z/ { found=1 } END { exit !found }'
}

group_signalable() {
  [ -n "${1:-}" ] && kill -0 -- "-$1" 2>/dev/null
}

# stop_child PID [GRACE_SECONDS]. A nested drill needs longer to stop its own children.
stop_child() {
  local child=${1:-} grace=${2:-5} status=0 escalated=0 i statusfile recorded
  [ -n "$child" ] || return 0
  case "$stopped_pids" in *" $child "*) return 0 ;; esac
  stopped_pids="$stopped_pids$child "
  if group_signalable "$child"; then
    kill -TERM -- "-$child" 2>/dev/null || kill -TERM "$child" 2>/dev/null || true
    for ((i=0; i<grace*10; i++)); do
      group_signalable "$child" || break
      sleep 0.1
    done
    if group_running "$child"; then
      escalated=1
      kill -KILL -- "-$child" 2>/dev/null || kill -KILL "$child" 2>/dev/null || true
      for _ in {1..20}; do
        group_signalable "$child" || break
        sleep 0.1
      done
    fi
  fi
  # The drills run with errexit, so a SIGTERM status must not abort them here.
  wait "$child" 2>/dev/null || status=$?
  if group_running "$child"; then
    failed_stop=1
    echo "ALERT process group $child survived stop" >&2
    return 1
  fi
  statusfile="${TMPDIR:-/tmp}/taukei-child-status-$child"
  if [ -s "$statusfile" ]; then
    recorded=$(cat "$statusfile")
    rm -f -- "$statusfile"
    case "$recorded" in
      0|143|127) ;;
      137) [ "$escalated" = 1 ] || {
        failed_stop=1
        echo "ALERT child $child exited with unexpected status $recorded" >&2
        return 1
      } ;;
      *)
        failed_stop=1
        echo "ALERT child $child exited with unexpected status $recorded" >&2
        return 1
        ;;
    esac
  fi
  # 0 and 143 (SIGTERM) are normal drill stops. 137 is accepted only after our KILL
  # escalation; 127 means the child was already reaped. Any other exit means the
  # child failed independently and must fail the drill.
  case "$status" in
    0|143|127) return 0 ;;
    137) [ "$escalated" = 1 ] && return 0 ;;
  esac
  failed_stop=1
  echo "ALERT child $child exited with unexpected status $status" >&2
  return 1
}

# finish_child PID: wait for a child that should end by itself, confirm its group is gone,
# and return the status recorded by its supervisor.
finish_child() {
  local child=${1:-} statusfile status i
  [ -n "${1:-}" ] || return 0
  case "$stopped_pids" in *" $child "*) return 0 ;; esac
  statusfile="${TMPDIR:-/tmp}/taukei-child-status-$child"
  for i in {1..1200}; do
    group_running "$child" || break
    sleep .05
  done
  if group_running "$child"; then
    failed_stop=1
    echo "ALERT process group $child outlived its child" >&2
    return 1
  fi
  if [ ! -s "$statusfile" ]; then
    failed_stop=1
    echo "ALERT child $child exited without recording its status" >&2
    return 1
  fi
  status=$(cat "$statusfile")
  rm -f -- "$statusfile"
  stopped_pids="$stopped_pids$child "
  if [ "$status" != 0 ]; then
    failed_stop=1
    echo "ALERT child $child exited with status $status" >&2
    return 1
  fi
}

start_cluster() {
  local dir=$1 socket=$2
  clusters+=("$dir")
  pg_ctl -D "$scratch/$dir" -l "$scratch/$dir.log" -t 15 -w -o "-k '$socket' -h ''" start
}

cleanup_drill() {
  local rc=$? dir state
  trap - EXIT
  trap '' INT TERM
  set +e
  stop_child "$monitor" || true
  stop_child "$drill" 90 || true
  stop_child "$listener" || true
  stop_child "$worker" || true
  stop_child "$api" || true
  for dir in ${clusters[@]+"${clusters[@]}"}; do
    pg_ctl -D "$scratch/$dir" status >/dev/null 2>&1
    state=$?
    if [ "$state" -eq 0 ]; then
      pg_ctl -D "$scratch/$dir" -t 10 -w -m fast stop >/dev/null 2>&1 || {
        failed_stop=1
        pg_ctl -D "$scratch/$dir" -t 5 -w -m immediate stop >/dev/null 2>&1 || true
      }
    elif [ "$state" -ne 3 ]; then
      failed_stop=1
    fi
    if [ -e "$scratch/$dir/postmaster.pid" ] || pg_ctl -D "$scratch/$dir" status >/dev/null 2>&1; then
      failed_stop=1
    fi
  done
  if [ "$failed_stop" -ne 0 ]; then
    echo "ALERT retained scratch $scratch" >&2
    # 130 and 143 tell a parent drill that this one stopped cleanly.
    case "$rc" in 0|130|143) rc=1 ;; esac
  else
    rm -rf -- "$scratch" || { failed_stop=1; if [[ $rc = 0 ]]; then rc=1; fi; }
  fi
  if [[ -n ${alert_id:-} ]]; then
    if [[ $failed_stop != 0 ]]; then alert_phase=cleanup; fi
    if ! node tests/drill-alert.mjs finish "${SITE:-a}" "$alert_id" "$alert_phase" "$rc"; then
      echo "ALERT cannot persist drill result $alert_id" >&2
      if [[ $rc = 0 ]]; then rc=1; fi
    fi
  fi
  exit "$rc"
}

trap cleanup_drill EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
