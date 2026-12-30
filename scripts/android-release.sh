#!/usr/bin/env bash
set -euo pipefail
[[ $# == 3 ]] || { echo "Usage: $0 approved-certificate-sha256 previous.apk candidate.apk" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
umask 077
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
previous="$stage/previous.apk"
candidate="$stage/candidate.apk"
for apk in "$2" "$3"; do
  [[ -f "$apk" && $apk != -* ]] || { echo 'Invalid APK path' >&2; exit 1; }
done
cp "$2" "$previous"
cp "$3" "$candidate"
chmod 400 "$previous" "$candidate"
# Inspect only the snapshots authenticated by the pair check.
bash "$root/tests/android-release-pair.sh" "$1" "$previous" "$candidate" > "$stage/report"
for apk in "$previous" "$candidate"; do
  apkanalyzer manifest print "$apk" > "$stage/manifest.xml"
  python3 -I - "$stage/manifest.xml" "${apk##*/}" <<'PY'
import sys
import xml.etree.ElementTree as ET

try:
    root = ET.parse(sys.argv[1]).getroot()
except ET.ParseError:
    sys.exit(f'{sys.argv[2]} invalid manifest XML')
apps = root.findall('application')
if root.tag != 'manifest' or len(apps) != 1:
    sys.exit(f'{sys.argv[2]} requires exactly one application')
android = '{http://schemas.android.com/apk/res/android}'
for flag, default in [('allowBackup', 'true'), ('debuggable', 'false'), ('testOnly', 'false')]:
    if apps[0].get(android + flag, default) != 'false':
        sys.exit(f'{sys.argv[2]} requires android:{flag} to be false')
PY
done
cmp "$2" "$previous"
cmp "$3" "$candidate"
cat "$stage/report"
echo 'Both APKs passed release manifest checks.'
