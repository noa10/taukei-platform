#!/usr/bin/env bash
# Local synthetic checks only. Run from the candidate root after frozen install.
set -euo pipefail
umask 077
head=$(git rev-parse --verify HEAD)
check_tree() {
  local current dirty root
  root=$(git rev-parse --show-toplevel)
  current=$(git rev-parse --verify HEAD)
  dirty=$(git status --porcelain)
  [[ $PWD -ef $root && $current == "$head" && -z $dirty ]] ||
    { echo 'Run from the unchanged clean candidate root' >&2; exit 1; }
}
[[ $head == "${1:?Supply the full candidate SHA}" ]] || { echo 'Wrong candidate' >&2; exit 1; }
check_tree
command -v openssl >/dev/null || { echo 'Candidate TLS checks require openssl on PATH' >&2; exit 1; }
command -v timeout >/dev/null || { echo 'Requires timeout with -k support' >&2; exit 1; }
os=$(uname -s)
node_version=$(node -v)
pnpm_version=$(pnpm -v)
out=$(mktemp -d "${TMPDIR:-/tmp}/taukei-check.XXXXXXXX")
echo "Evidence $out"
echo "$head $os node $node_version pnpm $pnpm_version" >"$out/summary"
pids=()
names=()
starts=()
cancel() {
  trap '' INT TERM HUP
  for pid in "${pids[@]}"; do
    if [[ -n $pid ]]; then kill -TERM "$pid" 2>/dev/null || true; fi
  done
  wait || true
  exit 1
}
trap cancel INT TERM HUP
start() {
  local name=$1
  shift
  mkdir "$out/$name"
  names+=("$name")
  starts+=("$SECONDS")
  TMPDIR="$out/$name" timeout -k 10 180 "$@" >"$out/$name.log" 2>&1 &
  pids+=("$!")
}
collect() {
  local i=$1 rc=0 name=${names[$1]}
  wait "${pids[$i]}" || rc=$?
  pids[$i]=''
  [[ -s "$out/$name.log" ]] || rc=1
  echo "$name exit=$rc collected_after=$((SECONDS-starts[i]))s" >>"$out/summary"
  if ((rc)); then failed=1; fi
}
failed=0
start build pnpm build
collect 0
if (( !failed )); then
  start web pnpm --filter @taukei/web test
  start web-browser bash -c 'cd apps/web && pnpm exec node tests/station-open.mjs && pnpm exec node tests/manager-drawer.mjs && pnpm exec node tests/kitchen-heartbeat.mjs'
  start cleanup bash tests/drill-cleanup.test.sh
  start android bash -c 'bash tests/android-release-pair.test.sh && bash scripts/android-release.test.sh'
  start node node --test tests/receipt-connector.test.mjs tests/production.test.mjs tests/pilot-rehearsal.test.mjs tests/drill-alert.test.mjs tests/recovery-budget.test.mjs tests/station-upstream.test.mjs tests/close-bounded.test.mjs tests/station-harness.test.mjs tests/manager-history.test.mjs tests/kitchen/*.test.mjs
  start rc bash -c 'bash scripts/rc-start.test.sh && node --test scripts/rc-health.test.mjs scripts/rc-gateway.test.mjs'
  for ((i=1; i<${#pids[@]}; i++)); do collect "$i"; done
fi
check_tree
cat "$out/summary"
(( !failed )) || exit 1
echo PASS >>"$out/summary"
