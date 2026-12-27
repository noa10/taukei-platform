#!/usr/bin/env bash
# Local synthetic checks only. Run from the candidate root after frozen install.
set -euo pipefail
umask 077
head=$(git rev-parse --verify HEAD)
check_tree() {
  [[ $(git rev-parse HEAD) == "$head" && -z $(git status --porcelain) ]] ||
    { echo 'Candidate changed or dirty' >&2; return 1; }
}
[[ $head == "${1:?Supply the full candidate SHA}" ]] || { echo 'Wrong candidate' >&2; exit 1; }
check_tree
out=$(mktemp -d "${TMPDIR:-/tmp}/taukei-check.XXXXXXXX")
echo "Evidence $out"
exec > >(tee "$out/summary") 2>&1
echo "$head $(uname -s) node $(node -v) pnpm $(pnpm -v)"
run() {
  local name=$1 start=$SECONDS rc=0
  shift
  "$@" >"$out/$name.log" 2>&1 || rc=$?
  echo "$name exit=$rc elapsed=$((SECONDS-start))s"
  return "$rc"
}
run build pnpm build
run web pnpm --filter @taukei/web test &
web=$!
run cleanup bash tests/drill-cleanup.test.sh &
cleanup=$!
run android bash tests/android-release-pair.test.sh &
android=$!
run node node --test tests/drill-alert.test.mjs tests/recovery-budget.test.mjs tests/kitchen/*.test.mjs &
suite=$!
failed=0
for pid in "$web" "$cleanup" "$android" "$suite"; do
  wait "$pid" || failed=1
done
check_tree
exit "$failed"
