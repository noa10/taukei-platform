#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
export PATH="$dir:$PATH"
printf 1 > "$dir/previous.apk"
printf 2 > "$dir/candidate.apk"
export APPROVED_PREVIOUS_SHA256=$(openssl dgst -sha256 -r "$dir/previous.apk" | cut -d' ' -f1)
export APPROVED_CANDIDATE_SHA256=$(openssl dgst -sha256 -r "$dir/candidate.apk" | cut -d' ' -f1)
export signer=$(printf 'a%.0s' {1..64})
cat > "$dir/aapt" <<'EOF'
#!/bin/bash
printf "package: name='com.taukei.tauke_merchant' versionCode='%s'\n" "$(<"$3")"
EOF
cat > "$dir/apksigner" <<'EOF'
#!/bin/bash
echo 'Verified using v2 scheme (APK Signature Scheme v2): true'
echo "Signer #1 certificate SHA-256 digest: $signer"
EOF
cat > "$dir/apkanalyzer" <<'EOF'
#!/bin/bash
[[ $1 == manifest && $2 == print ]] || exit 1
attrs='android:allowBackup="false"'
if [[ $(<"$3") == "$target" ]]; then attrs=$flags; fi
printf '<manifest xmlns:android="http://schemas.android.com/apk/res/android"><application %s/></manifest>\n' "$attrs"
if [[ $status_code != 0 ]]; then echo 'Mock analyzer failed' >&2; exit "$status_code"; fi
EOF
chmod +x "$dir/aapt" "$dir/apksigner" "$dir/apkanalyzer"
pair() { bash scripts/android-release.sh "$1" "$dir/previous.apk" "$dir/candidate.apk"; }
reject() {
  if pair "$1" > "$dir/log" 2>&1; then
    echo "Unexpected pass for target=$target flags=$flags" >&2
    exit 1
  fi
  if ! grep -Fxq "$2" "$dir/log"; then
    echo "Expected diagnostic: $2" >&2
    cat "$dir/log" >&2
    exit 1
  fi
}
export status_code=0 target=1 flags='android:allowBackup="false"'
pair "$signer"
reject "$APPROVED_PREVIOUS_SHA256" "Unexpected signing identity"
(export status_code=1; reject "$signer" "Mock analyzer failed")
for target in 1 2; do
  apk=previous.apk
  if [[ $target == 2 ]]; then apk=candidate.apk; fi
  for flags in '' 'android:allowBackup="true"' 'android:allowBackup="false" android:testOnly="true"' \
    'android:allowBackup="false" android:debuggable="true"' 'android:allowBackup="false" android:testOnly="@bool/test"' \
    'broken' 'android:allowBackup="false"/><application android:allowBackup="false"'; do
    case "$flags" in
      broken) reason="invalid manifest XML" ;;
      *'<application'*) reason="requires exactly one application" ;;
      *testOnly*) reason="requires android:testOnly to be false" ;;
      *debuggable*) reason="requires android:debuggable to be false" ;;
      *) reason="requires android:allowBackup to be false" ;;
    esac
    reject "$signer" "$apk $reason"
  done
done
printf 'Android release manifest checks passed\n'
