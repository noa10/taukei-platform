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
if [[ -n ${REPLACE_INPUT:-} ]]; then printf x >"$REPLACE_INPUT"; fi
if [[ ${AAPT_FAIL:-no} = yes ]]; then
  echo 'synthetic manifest failure' >&2
  exit 9
fi
if [[ $3 = */1 ]]; then version=${PREVIOUS_VERSION:-${VERSION:-1}}; else version=${CANDIDATE_VERSION:-${VERSION:-2}}; fi
echo "package: name='${PACKAGE:-com.taukei.tauke_merchant}' versionCode='$version'"
if [[ ${DEBUG:-no} = yes ]]; then echo application-debuggable; fi
MOCK
cat >"$dir/apksigner" <<'MOCK'
#!/bin/bash
if [[ ${APKSIGNER_FAIL:-no} = yes ]]; then
  echo 'synthetic signature failure' >&2
  exit 8
fi
case ${SIGNER_MODE:-v2} in
  v1)
    echo 'Verified using v1 scheme (JAR signing): true'
    ;;
  v2false)
    echo 'Verified using v2 scheme (APK Signature Scheme v2): false'
    echo 'Verified using v3 scheme (APK Signature Scheme v3): false'
    ;;
  second)
    echo 'Verified using v2 scheme (APK Signature Scheme v2): true'
    echo "Signer #1 certificate SHA-256 digest: ${SIGNER_DIGEST:-$APPROVED_PREVIOUS_SHA256}"
    echo "Signer #2 certificate SHA-256 digest: ${SIGNER_DIGEST:-$APPROVED_PREVIOUS_SHA256}"
    exit 0
    ;;
  *)
    echo 'Verified using v2 scheme (APK Signature Scheme v2): true'
    ;;
esac
echo "Signer #1 certificate SHA-256 digest: ${SIGNER_DIGEST:-$APPROVED_PREVIOUS_SHA256}"
MOCK
chmod +x "$dir/aapt" "$dir/apksigner"
pair(){ bash tests/android-release-pair.sh "$1" "$dir/1" "$dir/2"; }
fail(){ echo "FAIL: $1" >&2; exit 1; }

pair "$APPROVED_PREVIOUS_SHA256"
APPROVED_PREVIOUS_SHA256=CA978112CA1BBDCAFAC231B39A23DC4DA786EFF8147C4E72B9807785AFEE48BB \
  APPROVED_CANDIDATE_SHA256=3E23E8160039594A33894F6564E1B1348BBD7A0088D42C4ACB73EEAED59C009D \
  pair "$APPROVED_PREVIOUS_SHA256"

if DEBUG=yes pair "$APPROVED_PREVIOUS_SHA256"; then fail 'debug build accepted'; fi
if PACKAGE=com.taukei.other pair "$APPROVED_PREVIOUS_SHA256"; then fail 'wrong package accepted'; fi
if VERSION=1 pair "$APPROVED_PREVIOUS_SHA256"; then fail 'equal versions accepted'; fi
if VERSION=0 pair "$APPROVED_PREVIOUS_SHA256"; then fail 'zero version accepted'; fi
if PREVIOUS_VERSION=2 CANDIDATE_VERSION=1 pair "$APPROVED_PREVIOUS_SHA256"; then fail 'decreasing version accepted'; fi
if CANDIDATE_VERSION=2100000001 pair "$APPROVED_PREVIOUS_SHA256"; then fail 'out-of-range version accepted'; fi
if SIGNER_MODE=v1 pair "$APPROVED_PREVIOUS_SHA256"; then fail 'v1-only signature accepted'; fi
if SIGNER_MODE=v2false pair "$APPROVED_PREVIOUS_SHA256"; then fail 'false v2/v3 signature accepted'; fi
if SIGNER_MODE=second pair "$APPROVED_PREVIOUS_SHA256"; then fail 'second signer accepted'; fi
if pair "$APPROVED_CANDIDATE_SHA256"; then fail 'wrong certificate accepted'; fi
if AAPT_FAIL=yes pair "$APPROVED_PREVIOUS_SHA256"; then fail 'manifest tool failure accepted'; fi
if APKSIGNER_FAIL=yes pair "$APPROVED_PREVIOUS_SHA256"; then fail 'signature tool failure accepted'; fi
if env -u APPROVED_PREVIOUS_SHA256 bash tests/android-release-pair.sh "$APPROVED_PREVIOUS_SHA256" "$dir/1" "$dir/2"; then
  fail 'missing previous digest accepted'
fi
if env -u APPROVED_CANDIDATE_SHA256 bash tests/android-release-pair.sh "$APPROVED_PREVIOUS_SHA256" "$dir/1" "$dir/2"; then
  fail 'missing candidate digest accepted'
fi
if bash tests/android-release-pair.sh "$APPROVED_PREVIOUS_SHA256" "$dir/missing" "$dir/2"; then
  fail 'missing artifact accepted'
fi
if REPLACE_INPUT="$dir/1" pair "$APPROVED_PREVIOUS_SHA256"; then fail 'artifact replacement accepted'; fi
printf c >"$dir/2"
if pair "$APPROVED_PREVIOUS_SHA256"; then fail 'modified artifact accepted'; fi
echo 'Android release pair policy tests passed'
