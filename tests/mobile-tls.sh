#!/usr/bin/env bash
# Run after pnpm build from repository root with OpenSSL 3.
set -eu
umask 077
repo=$PWD
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=Test -keyout ca.key -out ca.crt
for id in server till other; do
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN="$id" -keyout "$id.key" -out "$id.csr"
  echo "extendedKeyUsage=clientAuth" >ext
  if [ "$id" = server ]; then printf 'extendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n' >ext; fi
  openssl x509 -req -in "$id.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile ext -out "$id.crt"
done
cd "$repo/apps/mobile"
TAUKEI_TLS_TEST_DIR="$tmp" flutter test --dart-define=TAUKEI_TRANSPORT=mtls --no-pub -r expanded test/device_test.dart
