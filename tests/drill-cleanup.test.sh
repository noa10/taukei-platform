#!/usr/bin/env bash
set -eu
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
for rc in 0 37; do
  result=0
  bash -c '
    scratch=$1
    source tests/drill-cleanup.sh
    clusters=(data)
    pg_ctl(){ echo "$*" >>"$scratch/attempts"; return 1; }
    exit "$2"
  ' _ "$root" "$rc" || result=$?
  [[ $result = "$((rc ? rc : 1))" && -d $root ]]
  grep -q 'immediate stop' "$root/attempts"
done
echo 'Failed shutdown retained logs and preserved exit status'
