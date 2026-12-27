#!/usr/bin/env bash
# Synthetic only. Never sign external input or use operational keys here.
set -euo pipefail
umask 077
dir=$(mktemp -d /tmp/taukei-alerts.XXXXXXXX)
trap 'rm -rf -- "$dir"' EXIT
export SITE=a DRILL_PORT=13757 ACTIVE_SHIFT=yes CONTROL_SITE=no
export DRILL_ALERT_DB="$dir/source.sqlite" DRILL_INBOX_DB="$dir/inbox.sqlite"
export DRILL_SOURCE_PUBLIC_KEY="$dir/source.pub" DRILL_OPERATOR_PUBLIC_KEY="$dir/operator.pub"
unset DRILL_CHECKOUT_IDS
for key in source operator; do
  openssl genpkey -algorithm ED25519 -out "$dir/$key.key"
  openssl pkey -in "$dir/$key.key" -pubout -out "$dir/$key.pub"
done
journal(){ node tests/drill-alert.mjs "$@"; }
receiver(){ (unset DRILL_ALERT_DB; journal "$@"); }
for fault in backup service; do
  log="$dir/$fault.log"
  if DRILL_FAULT=$fault bash tests/offline-return.sh >"$log" 2>&1; then
    echo "Unexpected success for $fault" >&2
    exit 1
  else
    rc=$?
  fi
  grep -E "^ALERT (drill failure|API did not answer|retained scratch)" "$log" >&2 || true
  id=$(awk '/^Drill record /{print $3}' "$log")
  [[ $id =~ ^[a-f0-9-]{36}$ ]]
  grep -Fxq "ALERT drill failure a $id cut-$fault $rc" "$log"
  if [[ $fault = backup ]]; then
    grep -q 'pg_restore: error:' "$log"
  else
    grep -q 'ALERT API did not answer identity' "$log"
  fi
  journal source a "$id" >"$dir/failure"
  openssl pkeyutl -sign -rawin -inkey "$dir/source.key" -in "$dir/failure" -out "$dir/source.sig"
  journal challenge a "$id" "$dir/source.sig" >"$dir/challenge"
  receiver deliver a "$id" "$dir/challenge"
  receiver inspect a "$id" >"$dir/reviewed"
  cmp "$dir/challenge" "$dir/reviewed"
  openssl pkeyutl -sign -rawin -inkey "$dir/operator.key" -in "$dir/reviewed" -out "$dir/operator.sig"
  journal ack a "$id" "$dir/operator.sig" >"$dir/receipt"
  journal verify a "$id" >"$dir/verified"
  cmp "$dir/receipt" "$dir/verified"
  receiver offline a "$id" "$dir/receipt"
  echo "Synthetic $fault alert round trip passed"
done
