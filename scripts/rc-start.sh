#!/usr/bin/env bash
# Run from private release src directory on the staging host. Synthetic only.
set -euo pipefail
umask 077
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
  if [[ ! -e $file ]]; then
    owner=$(openssl rand -hex 32)
    app=$(openssl rand -hex 32)
    jwt=$(openssl rand -hex 32)
    [[ -n $owner && -n $app && -n $jwt ]]
    (set -C; printf 'SITE=%s\nAPI_PORT=%s\nOWNER_PASSWORD=%s\nAPP_PASSWORD=%s\nJWT_KEY=%s\n' \
      "$site" "$port" "$owner" "$app" "$jwt" > "$file")
  fi
  for key in SITE API_PORT OWNER_PASSWORD APP_PASSWORD JWT_KEY; do
    [[ $(grep -c "^$key=" "$file") == 1 ]] && grep -Eq "^$key=[^[:space:]]+$" "$file" ||
      { echo "Missing or invalid $key in $file" >&2; exit 1; }
  done
  grep -qx "SITE=$site" "$file" && grep -qx "API_PORT=$port" "$file" || exit 1
  docker compose -p taukei-rc1-$site --env-file "$file" -f infrastructure/docker/compose.yaml -f infrastructure/docker/rc.yaml up --wait --no-build -d
  curl -fsS --connect-timeout 5 --max-time 5 "http://127.0.0.1:$port/api/v1/health/ready" |
    node -e '
      const body = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
      if (body.status !== "ready" || body.installationId !== process.argv[1]) {
        console.error("Unexpected readiness response for site " + process.argv[1]);
        process.exit(1);
      }' "$site"
done
