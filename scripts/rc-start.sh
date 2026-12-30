#!/usr/bin/env bash
# Run from private release src directory on the staging host. Synthetic only.
set -euo pipefail
umask 077
docker image inspect taukei-rc1:5a99cbb --format '{{.Id}}'
for site in b a; do
  port=43102
  if [[ $site == a ]]; then port=43101; fi
  file=../$site.env
  if [[ ! -e $file ]]; then
    (set -C; {
      printf 'SITE=%s\nAPI_PORT=%s\n' "$site" "$port"
      for k in OWNER_PASSWORD APP_PASSWORD JWT_KEY; do printf '%s=%s\n' "$k" "$(openssl rand -hex 32)"; done
    } > "$file")
  fi
  grep -qx "SITE=$site" "$file" && grep -qx "API_PORT=$port" "$file" || exit 1
  docker compose -p taukei-rc1-$site --env-file "$file" -f infrastructure/docker/compose.yaml -f infrastructure/docker/rc.yaml up --wait --no-build -d
  curl -fsS "http://127.0.0.1:$port/api/v1/health/ready"
done
