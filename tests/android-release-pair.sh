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
previous=0
approved=("${APPROVED_PREVIOUS_SHA256:?missing previous APK digest}" "${APPROVED_CANDIDATE_SHA256:?missing candidate APK digest}")
index=0
for apk in "$@"; do
  [[ -f "$apk" && "$apk" != -* ]]
  digest=$(openssl dgst -sha256 -binary "$apk" | od -An -tx1 | tr -d '[:space:]')
  [[ $digest =~ ^[a-f0-9]{64}$ && $digest = "${approved[$index]}" ]] || { echo 'Artifact mismatch' >&2; exit 1; }
  index=$((index+1))
  manifest=$(aapt dump badging "$apk")
  package=$(sed -n "s/^package: name='\\([^']*\\)'.*/\\1/p" <<<"$manifest")
  version=$(sed -n "s/^package: .*versionCode='\\([0-9]*\\)'.*/\\1/p" <<<"$manifest")
  [[ "$package" = com.taukei.tauke_merchant && "$version" =~ ^[1-9][0-9]{0,9}$ ]]
  (( version > previous && version <= 2100000000 )) || { echo 'Invalid version progression' >&2; exit 1; }
  previous=$version
  if grep -q '^application-debuggable' <<<"$manifest"; then echo 'Debug build rejected' >&2; exit 1; fi
  echo "$package versionCode=$version"
  echo "SHA256 $digest"
  report=$(apksigner verify --verbose --print-certs "$apk")
  grep -Eq '^Verified using v(2|3) scheme .*: true$' <<<"$report"
  fingerprints=$(sed -n 's/^Signer #[0-9]* certificate SHA-256 digest: //p' <<<"$report" | tr A-F a-f)
  [[ "$fingerprints" = "$expected" ]] || { echo 'Unexpected signing identity' >&2; exit 1; }
done
echo "Both APKs match the approved signing certificate $expected. Runtime qualification remains separate."
