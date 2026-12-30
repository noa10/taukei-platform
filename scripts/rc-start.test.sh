#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
mkdir -p "$dir/src/infrastructure/docker" "$dir/src/scripts" "$dir/bin" "$dir/unrelated"
cp infrastructure/docker/{compose.yaml,rc.yaml,taukei-rc1@.service} "$dir/src/infrastructure/docker/"
cp scripts/rc-start.sh "$dir/src/scripts/"
dir=$(cd "$dir" && pwd -P)
script="$dir/src/scripts/rc-start.sh"
export PATH="$dir/bin:$PATH" CALLS="$dir/calls"
cd "$dir/src"
cat > ../bin/docker <<'EOF'
#!/bin/bash
printf '%s\n' "$PWD" "$@" >> "$CALLS"
EOF
cat > ../bin/openssl <<'EOF'
#!/bin/bash
[[ ${fail:-} != yes ]] || exit 1
printf '%064d\n' 1
EOF
cat > ../bin/curl <<'EOF'
#!/bin/bash
[[ $* == *'--max-time 5 '* && $* == *'--connect-timeout 5 '* ]] || exit 1
case "${*: -1}" in
  http://127.0.0.1:43101/api/v1/health/ready) site=a ;;
  http://127.0.0.1:43102/api/v1/health/ready) site=b ;;
  *) exit 1 ;;
esac
[[ ${http_fail:-} != yes ]] || exit 22
printf '{"installationId":"%s","status":"%s"}' "${override:-$site}" "${status:-ready}"
EOF
chmod +x ../bin/*
reject() {
  : > "$CALLS"
  local output code=0
  bash "$script" > "$dir/stdout" 2> "$dir/stderr" || code=$?
  output=$(<"$dir/stderr")
  if [[ $code != 1 || $output != "$1" || -s $dir/stdout ]]; then
    printf 'Expected exit 1 and stderr <%s>, got exit %s and stderr <%s>\n' "$1" "$code" "$output" >&2
    exit 1
  fi
}
fail=yes reject 'Could not generate RC environment for site b'
[[ ! -e ../b.env && $(<"$CALLS") != *compose* ]]
: > "$CALLS"
(cd "$dir/unrelated" && bash "$script")
[[ -f ../a.env && -f ../b.env ]]
{
  printf '%s\n' "$dir/src" image inspect taukei-rc1:5a99cbb --format '{{.Id}}'
  for site in b a; do
    printf '%s\n' "$dir/src" compose -p "taukei-rc1-$site" --env-file "../$site.env" \
      -f infrastructure/docker/compose.yaml -f infrastructure/docker/rc.yaml up --wait --wait-timeout 100 --no-build -d
  done
} > "$dir/expected"
diff -u "$dir/expected" "$CALLS"
ln -s ../src/scripts/rc-start.sh "$dir/bin/rc-start"
: > "$CALLS"
(cd "$dir/unrelated" && bash "$dir/bin/rc-start")
diff -u "$dir/expected" "$CALLS"
override=a reject 'Unexpected readiness response for site b'
[[ $(grep -cx compose "$CALLS") == 1 ]]
status=starting reject 'Unexpected readiness response for site b'
[[ $(grep -cx compose "$CALLS") == 1 ]]
http_fail=yes reject 'Unexpected readiness response for site b'
[[ $(grep -cx compose "$CALLS") == 1 ]]
cp ../b.env original
for key in OWNER_PASSWORD APP_PASSWORD JWT_KEY; do
  sed "s/^$key=.*/$key=/" original > ../b.env
  reject "Missing or invalid $key in ../b.env"
  [[ $(<"$CALLS") != *compose* ]]
done
sed 's/^SITE=b$/SITE=a/' original > ../b.env
reject 'Expected SITE=b in ../b.env'
[[ $(<"$CALLS") != *compose* ]]
sed 's/^API_PORT=43102$/API_PORT=43101/' original > ../b.env
reject 'Expected API_PORT=43102 in ../b.env'
[[ $(<"$CALLS") != *compose* ]]
cp original ../b.env
chmod 644 ../b.env
reject 'Expected a regular file owned by the current user with mode 600: ../b.env'
[[ $(<"$CALLS") != *compose* ]]
chmod 600 ../b.env
printf 'process.geteuid = () => -1;\n' > "$dir/not-owner.cjs"
NODE_OPTIONS="--require=\"$dir/not-owner.cjs\"" reject 'Expected a regular file owned by the current user with mode 600: ../b.env'
[[ $(<"$CALLS") != *compose* ]]
mv ../b.env ../original.env
ln -s original.env ../b.env
reject 'Expected a regular file owned by the current user with mode 600: ../b.env'
[[ $(<"$CALLS") != *compose* ]]
rm ../b.env
mv ../original.env ../b.env
for file in infrastructure/docker/{rc.yaml,taukei-rc1@.service}; do
  mv "$file" saved
  sed 's/taukei-rc1/taukei-other/' saved > "$file"
  reject 'RC candidate pins disagree'
  [[ ! -s $CALLS ]]
  mv saved "$file"
done
echo 'RC startup checks passed'
