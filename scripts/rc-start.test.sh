#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
mkdir -p "$dir/src/infrastructure/docker" "$dir/bin"
cp infrastructure/docker/{rc.yaml,taukei-rc1@.service} "$dir/src/infrastructure/docker/"
cp scripts/rc-start.sh "$dir/src/"
cd "$dir/src"
export PATH="$PWD/../bin:$PATH"
cat > ../bin/docker <<'EOF'
#!/bin/bash
echo "$1" >> calls
EOF
cat > ../bin/openssl <<'EOF'
#!/bin/bash
[[ ${fail:-} != yes ]] || exit 1
printf '%064d\n' 1
EOF
cat > ../bin/curl <<'EOF'
#!/bin/bash
[[ $* == *'--max-time 5 '* && $* == *'--connect-timeout 5 '* ]] || exit 1
site=b
if [[ $* == *43101* ]]; then site=a; fi
printf '{"installationId":"%s","status":"ready"}' "${override:-$site}"
EOF
chmod +x ../bin/*
reject() {
  : > calls
  if bash rc-start.sh; then echo 'Unexpected rollout success' >&2; exit 1; fi
}
fail=yes reject
[[ ! -e ../b.env && $(<calls) != *compose* ]]
bash rc-start.sh
[[ $(grep -cx compose calls) == 2 ]]
override=a reject
[[ $(grep -cx compose calls) == 1 ]]
cp ../b.env original
for key in OWNER_PASSWORD APP_PASSWORD JWT_KEY; do
  sed "s/^$key=.*/$key=/" original > ../b.env
  reject
  [[ $(<calls) != *compose* ]]
done
cp original ../b.env
for file in infrastructure/docker/*; do
  mv "$file" saved
  sed 's/taukei-rc1/taukei-other/' saved > "$file"
  reject
  [[ ! -s calls ]]
  mv saved "$file"
done
echo 'RC startup checks passed'
