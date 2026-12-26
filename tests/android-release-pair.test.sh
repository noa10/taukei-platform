#!/usr/bin/env bash
# Exercise parser and policy with stand-ins only.
set -eu
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
export PATH="$dir:$PATH"
printf a >"$dir/1"
printf b >"$dir/2"
export APPROVED_PREVIOUS_SHA256=ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb
export APPROVED_CANDIDATE_SHA256=3e23e8160039594a33894f6564e1b1348bbd7a0088d42c4acb73eeaed59c009d
cat >"$dir/aapt" <<'MOCK'
#!/bin/bash
echo "package: name='com.taukei.tauke_merchant' versionCode='${VERSION:-${3##*/}}'"
if [[ $DEBUG = yes ]]; then echo application-debuggable; fi
MOCK
cat >"$dir/apksigner" <<'MOCK'
#!/bin/bash
echo 'Verified using v2 scheme (APK Signature Scheme v2): true'
echo "Signer #1 certificate SHA-256 digest: $APPROVED_PREVIOUS_SHA256"
MOCK
chmod +x "$dir/aapt" "$dir/apksigner"
pair(){ bash tests/android-release-pair.sh "$1" "$dir/1" "$dir/2"; }
pair "$APPROVED_PREVIOUS_SHA256"
if DEBUG=yes pair "$APPROVED_PREVIOUS_SHA256"; then exit 1; fi
if VERSION=1 pair "$APPROVED_PREVIOUS_SHA256"; then exit 1; fi
if pair "$APPROVED_CANDIDATE_SHA256"; then exit 1; fi
printf c >"$dir/2"
if pair "$APPROVED_PREVIOUS_SHA256"; then exit 1; fi
