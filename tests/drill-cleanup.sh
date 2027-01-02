# Bounded process and PostgreSQL cleanup for synthetic drills. Source after setting scratch.
api= worker= monitor= listener= drill= failed_stop=0
stopped_pids=" "
clusters=()

start_child() {
  local name=$1
  shift
  local pid pgid= i pending_signal=0
  # Defer exit until the freshly launched child is recorded, even if a signal
  # arrives between the asynchronous launch and the next shell command.
  trap 'pending_signal=130' INT
  trap 'pending_signal=143' TERM
  trap 'pending_signal=129' HUP
  # Keep the group leader waitable. A detached grandchild always yields 127.
  perl -MPOSIX -e 'POSIX::setsid() or die "setsid: $!"; exec @ARGV or exit 127' -- "$@" &
  pid=$!
  printf -v "$name" '%s' "$pid"
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  [ "$pending_signal" = 0 ] || exit "$pending_signal"
  for i in {1..100}; do
    kill -0 "$pid" 2>/dev/null || break
    pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ') || true
    [ "$pgid" = "$pid" ] && break
    sleep 0.02
  done
  if [ "$pgid" != "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    failed_stop=1
    echo "ALERT child $pid did not establish its own process group (pgid=$pgid)" >&2
    return 1
  fi
}

group_running() {
  # Zombies are already dead and remain visible to kill -0 until wait reaps them.
  # macOS can report ? during process creation. Count it as live.
  # 0 live, 1 confirmed absent, 2 unknown. Utility failures never mean absence.
  local rows result
  rows=$(ps -eo pid=,pgid=,stat= 2>/dev/null) || return 2
  result=$(awk -v g="$1" -v observer="$$" '
    NF != 3 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || ($2 == g && $3 !~ /^[A-Z?]/) { bad=1 }
    $1 == observer { seen=1 }
    $2 == g && $3 !~ /^Z/ { found=1 }
    END { if (!bad && seen) print found ? "live" : "gone" }
  ' <<< "$rows") || return 2
  case "$result" in
    live) return 0 ;;
    gone) return 1 ;;
    *) return 2 ;;
  esac
}

group_signalable() {
  [ -n "${1:-}" ] && kill -0 -- "-$1" 2>/dev/null
}

# stop_child PID [GRACE_SECONDS]. A nested drill needs longer to stop its own children.
stop_child() {
  local child=${1:-} grace=${2:-5} status=0 escalated=0 i state=live direct=0
  [ -n "$child" ] || return 0
  case "$stopped_pids" in *" $child "*) return 0 ;; esac
  stopped_pids="$stopped_pids$child "
  # During startup the child may not have called setsid yet. Stop that
  # owned PID directly, then also check for a group created during the race.
  if ! group_signalable "$child" && kill -0 "$child" 2>/dev/null; then
    direct=1
    kill -TERM "$child" 2>/dev/null || true
    for ((i=0; i<grace*10; i++)); do
      group_signalable "$child" && break
      state=$(ps -o stat= -p "$child" 2>/dev/null) || {
        # ps can return nonzero when the child has already exited.
        if kill -0 "$child" 2>/dev/null; then
          failed_stop=1
          echo "ALERT cannot observe child $child" >&2
          return 1
        fi
        state=
      }
      state=${state//[[:space:]]/}
      if [ -z "$state" ] && kill -0 "$child" 2>/dev/null; then
        failed_stop=1
        echo "ALERT cannot observe child $child" >&2
        return 1
      fi
      case "$state" in ''|Z*) break ;; [A-Z?]*) ;; *)
        failed_stop=1
        echo "ALERT cannot interpret state of child $child" >&2
        return 1 ;;
      esac
      sleep 0.1
    done
    if [[ $state != Z* && -n $state ]] && ! group_signalable "$child" && kill -0 "$child" 2>/dev/null; then
      if kill -KILL "$child" 2>/dev/null; then escalated=1; fi
    fi
  fi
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
    elif [ "$?" != 1 ]; then
      failed_stop=1
      echo "ALERT cannot observe group $child" >&2
      return 1
    fi
  fi
  if group_running "$child"; then
    failed_stop=1
    echo "ALERT process group $child survived stop" >&2
    return 1
  elif [ "$?" != 1 ]; then
    failed_stop=1
    echo "ALERT cannot verify group $child" >&2
    return 1
  fi
  # A pre-session leader is not covered by group_running. Verify that it is
  # dead (or a waitable zombie) with a deadline before calling wait.
  if [ "$direct" = 1 ]; then
    for i in {1..20}; do
      state=$(ps -o stat= -p "$child" 2>/dev/null) || {
        if kill -0 "$child" 2>/dev/null; then
          failed_stop=1
          echo "ALERT cannot verify child $child" >&2
          return 1
        fi
        state=
      }
      state=${state//[[:space:]]/}
      if [ -z "$state" ] && kill -0 "$child" 2>/dev/null; then
        failed_stop=1
        echo "ALERT cannot observe child $child" >&2
        return 1
      fi
      case "$state" in ''|Z*) break ;; [A-Z?]*) ;; *)
        failed_stop=1
        echo "ALERT cannot interpret state of child $child" >&2
        return 1 ;;
      esac
      sleep 0.1
    done
    case "$state" in ''|Z*) ;; *)
      failed_stop=1
      echo "ALERT child $child survived stop" >&2
      return 1 ;;
    esac
  fi
  # The drills run with errexit, so a SIGTERM status must not abort them here.
  wait "$child" 2>/dev/null || status=$?
  # 0 and 143 (SIGTERM) are normal drill stops. 137 is accepted only after our KILL
  # escalation; 127 is ambiguous and must fail closed. Any other exit means the
  # child failed independently and must fail the drill.
  case "$status" in
    0|143) return 0 ;;
    137) [ "$escalated" = 1 ] && return 0 ;;
  esac
  failed_stop=1
  echo "ALERT child $child exited with unexpected status $status" >&2
  return 1
}

# finish_child PID: wait for a child that should end by itself, confirm its group is gone,
# and verify its exit status.
finish_child() {
  local child=${1:-} status=0 i
  [ -n "${1:-}" ] || return 0
  case "$stopped_pids" in *" $child "*) return 0 ;; esac
  local gone=0
  for i in {1..1200}; do
    if group_running "$child"; then
      sleep .05
    elif [ "$?" = 1 ]; then
      gone=1
      break
    else
      failed_stop=1
      echo "ALERT cannot verify group $child" >&2
      return 1
    fi
  done
  if [ "$gone" = 0 ]; then
    failed_stop=1
    echo "ALERT group $child not confirmed gone" >&2
    return 1
  fi
  wait "$child" 2>/dev/null || status=$?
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
  trap '' INT TERM HUP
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
    pg_ctl -D "$scratch/$dir" status >/dev/null 2>&1
    if [ "$?" -ne 3 ] || [ -e "$scratch/$dir/postmaster.pid" ]; then
      failed_stop=1
    fi
  done
  if [ "$failed_stop" -ne 0 ]; then
    echo "ALERT retained scratch $scratch" >&2
    # Signal exit codes tell a parent drill that this one stopped cleanly.
    case "$rc" in 0|129|130|143) rc=1 ;; esac
  else
    rm -rf -- "$scratch" || { failed_stop=1; case "$rc" in 0|129|130|143) rc=1 ;; esac; }
  fi
  if [[ -n ${alert_id:-} ]]; then
    if [[ $failed_stop != 0 ]]; then alert_phase=cleanup; fi
    if ! node tests/drill-alert.mjs finish "${SITE:-a}" "$alert_id" "$alert_phase" "$rc"; then
      echo "ALERT cannot persist drill result $alert_id" >&2
      case "$rc" in 0|129|130|143) rc=1 ;; esac
    elif [[ $rc != 0 && -n ${TAUKEI_DRILL_TELEGRAM_FILE:-} ]]; then
      if ! node scripts/telegram-drill.mjs "${SITE:-a}" "$alert_id"; then
        echo "ALERT Telegram delivery unconfirmed for $alert_id. Inspect before retry." >&2
      fi
    fi
  fi
  exit "$rc"
}

trap cleanup_drill EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
