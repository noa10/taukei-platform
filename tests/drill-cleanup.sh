# Sourced by offline-return.sh. Only track children of this shell.
api= worker= monitor= listener= failed_stop=0
clusters=()
start_cluster(){
  local dir=$1 socket=$2
  clusters+=("$dir")
  pg_ctl -D "$scratch/$dir" -l "$scratch/$dir.log" -t 15 -w \
    -o "-k '$socket' -h ''" start
}
stop_child(){
  local child=$1 i status=0
  if ! kill -TERM "$child" 2>/dev/null; then failed_stop=1; return 1; fi
  for i in {1..50}; do
    if ! kill -0 "$child" 2>/dev/null; then
      wait "$child" || status=$?
      if [[ $status = 0 || $status = 143 ]]; then return 0; fi
      break
    fi
    sleep .1
  done
  failed_stop=1
  if kill -0 "$child" 2>/dev/null; then
    kill -KILL "$child" 2>/dev/null || :
    for i in {1..20}; do kill -0 "$child" 2>/dev/null || break; sleep .1; done
  fi
  return 1
}
cleanup_drill(){
  local rc=$? child dir
  trap - EXIT
  trap '' INT TERM
  set +e
  for child in "$monitor" "$listener" "$worker" "$api"; do
    if [[ -n "$child" ]]; then stop_child "$child" || failed_stop=1; fi
  done
  set +u
  for dir in "${clusters[@]}"; do
    if ! pg_ctl -D "$scratch/$dir" -t 10 -w -m fast stop; then
      failed_stop=1
      pg_ctl -D "$scratch/$dir" -t 5 -w -m immediate stop || :
    fi
    [[ ! -e "$scratch/$dir/postmaster.pid" ]] || failed_stop=1
    pg_ctl -D "$scratch/$dir" status >/dev/null 2>&1
    [[ $? = 3 ]] || failed_stop=1
  done
  if [[ $failed_stop = 0 ]]; then rm -rf -- "$scratch" || failed_stop=1; fi
  if [[ $failed_stop != 0 ]]; then
    echo "Shutdown or cleanup failed. Inspect retained private directory $scratch" >&2
    if [[ $rc = 0 ]]; then rc=1; fi
  fi
  exit "$rc"
}
trap cleanup_drill EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
