#!/usr/bin/env bash
# Run on the staging host from a private release tree. Synthetic only.
set -euo pipefail
umask 077
script=$(node -e 'process.stdout.write(require("node:fs").realpathSync(process.argv[1]))' -- "${BASH_SOURCE[0]}")
CDPATH='' cd -P -- "$(dirname -- "$script")/.."
candidate=5a99cbb
command -v openssl >/dev/null
[[ $(grep -Fxc "    image: taukei-rc1:$candidate" infrastructure/docker/rc.yaml) == 2 ]] &&
  grep -Fxq "WorkingDirectory=%h/taukei-rc1-$candidate/web-%i" infrastructure/docker/taukei-rc1@.service ||
  { echo 'RC candidate pins disagree' >&2; exit 1; }
docker image inspect "taukei-rc1:$candidate" --format '{{.Id}}'
for site in b a; do
  port=43102
  if [[ $site == a ]]; then port=43101; fi
  file=../$site.env
  if [[ ! -e $file && ! -L $file ]]; then
    owner=$(openssl rand -hex 32) && app=$(openssl rand -hex 32) && jwt=$(openssl rand -hex 32) &&
      [[ -n $owner && -n $app && -n $jwt ]] ||
      { echo "Could not generate RC environment for site $site" >&2; exit 1; }
    (set -C; printf 'SITE=%s\nAPI_PORT=%s\nOWNER_PASSWORD=%s\nAPP_PASSWORD=%s\nJWT_KEY=%s\n' \
      "$site" "$port" "$owner" "$app" "$jwt" > "$file")
  fi
  node -e '
    const info = require("node:fs").lstatSync(process.argv[1]);
    if (!info.isFile() || info.uid !== process.geteuid() || (info.mode & 0o7777) !== 0o600) process.exit(1);
  ' "$file" 2>/dev/null ||
    { echo "Expected a regular file owned by the current user with mode 600: $file" >&2; exit 1; }
  for key in SITE API_PORT OWNER_PASSWORD APP_PASSWORD JWT_KEY; do
    [[ $(grep -c "^$key=" "$file") == 1 ]] && grep -Eq "^$key=[^[:space:]]+$" "$file" ||
      { echo "Missing or invalid $key in $file" >&2; exit 1; }
  done
  for expected in "SITE=$site" "API_PORT=$port"; do
    grep -Fxq "$expected" "$file" || { echo "Expected $expected in $file" >&2; exit 1; }
  done
  docker compose -p "taukei-rc1-$site" --env-file "$file" \
    -f infrastructure/docker/compose.yaml -f infrastructure/docker/rc.yaml up --wait --wait-timeout 100 --no-build -d
  curl -fs --connect-timeout 5 --max-time 5 "http://127.0.0.1:$port/api/v1/health/ready" |
    node -e '
      const body = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
      if (body.status !== "ready" || body.installationId !== process.argv[1]) process.exit(1);
    ' "$site" 2>/dev/null ||
    { echo "Unexpected readiness response for site $site" >&2; exit 1; }
done
