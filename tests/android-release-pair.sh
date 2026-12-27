#!/usr/bin/env bash
# Public artifacts only. No key access, signing, installation or device operations.
set -euo pipefail
export LC_ALL=C
[[ $# = 3 && $1 =~ ^[0-9a-fA-F]{64}$ ]] || {
  echo "Usage: $0 approved-certificate-sha256 previous.apk candidate.apk" >&2
  exit 2
}
expected=$(printf '%s' "$1" | tr A-F a-f)
shift
[[ ${APPROVED_PREVIOUS_SHA256:-} =~ ^[0-9a-fA-F]{64}$ ]] || {
  echo 'Missing or invalid previous APK digest' >&2
  exit 2
}
[[ ${APPROVED_CANDIDATE_SHA256:-} =~ ^[0-9a-fA-F]{64}$ ]] || {
  echo 'Missing or invalid candidate APK digest' >&2
  exit 2
}
previous=0
approved=(
  "$(printf '%s' "$APPROVED_PREVIOUS_SHA256" | tr A-F a-f)"
  "$(printf '%s' "$APPROVED_CANDIDATE_SHA256" | tr A-F a-f)"
)
umask 077
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
index=0
for apk in "$@"; do
  [[ -f "$apk" && "$apk" != -* ]] || { echo "Artifact missing: $apk" >&2; exit 1; }
  original=$apk
  apk="$stage/$((index+1))"
  cp "$original" "$apk"
  chmod 400 "$apk"
  digest=$(openssl dgst -sha256 -binary "$apk" | od -An -tx1 | tr -d '[:space:]') || {
    echo "Unable to hash $apk" >&2
    exit 1
  }
  [[ $digest =~ ^[a-f0-9]{64}$ && $digest = "${approved[$index]}" ]] || { echo 'Artifact mismatch' >&2; exit 1; }
  index=$((index+1))
  manifest=$(aapt dump badging "$apk") || { echo "Unable to inspect manifest in $apk" >&2; exit 1; }
  package=$(sed -n "s/^package: name='\\([^']*\\)'.*/\\1/p" <<<"$manifest")
  version=$(sed -n "s/^package: .*versionCode='\\([0-9]*\\)'.*/\\1/p" <<<"$manifest")
  [[ "$package" = com.taukei.tauke_merchant ]] || { echo 'Unexpected package' >&2; exit 1; }
  [[ "$version" =~ ^[1-9][0-9]{0,9}$ ]] || { echo 'Invalid version code' >&2; exit 1; }
  (( version > previous && version <= 2100000000 )) || { echo 'Invalid version progression' >&2; exit 1; }
  previous=$version
  if grep -q '^application-debuggable' <<<"$manifest"; then echo 'Debug build rejected' >&2; exit 1; fi
  echo "$package versionCode=$version"
  echo "SHA256 $digest"
  report=$(apksigner verify --verbose --print-certs "$apk") || { echo "Unable to verify signature in $apk" >&2; exit 1; }
  grep -Eq '^Verified using v(2|3) scheme .*: true$' <<<"$report"
  cmp -s "$original" "$apk" || { echo 'Artifact changed' >&2; exit 1; }
  [[ $(openssl dgst -sha256 -binary "$apk" | od -An -tx1 | tr -d '[:space:]') = "$digest" ]]
  fingerprints=$(sed -n 's/^Signer #[0-9]* certificate SHA-256 digest: //p' <<<"$report" | tr A-F a-f)
  [[ "$fingerprints" = "$expected" ]] || { echo 'Unexpected signing identity' >&2; exit 1; }
done
echo "Both APKs match the approved signing certificate $expected. Runtime qualification remains separate."
