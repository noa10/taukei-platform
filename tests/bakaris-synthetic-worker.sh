#!/usr/bin/env bash
set -euo pipefail
# No connection parameters are accepted: all commands target this new container.
root=$(cd "$(dirname "$0")/.." && pwd -P)
source "$root/tests/synthetic-preflight.sh"
require_synthetic_docker_tools
container=$(docker run -d --pull=never --network none --tmpfs /var/lib/postgresql \
  -e POSTGRES_HOST_AUTH_METHOD=trust -v "$root:/fixture:ro" postgres:18)
cleanup() { docker rm -f "$container" >/dev/null; }
trap cleanup EXIT
for _ in {1..60}; do
  if docker exec "$container" pg_isready -U postgres >/dev/null 2>&1; then break; fi
  sleep 1
done
docker exec "$container" pg_isready -U postgres >/dev/null
docker exec "$container" sh -ec "cp -R /fixture/db/bootstrap /tmp/bootstrap; ln -s /fixture/db/migrations /tmp/migrations; sed -i \"s/ AND site !~ 'synthetic'//; s/ AND host !~ 'synthetic'//\" /tmp/bootstrap/outlet.sql"
docker exec "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres \
  -v site=bakaris-synthetic -v host=pos.bakaris-synthetic.test \
  -v merchant='Synthetic Merchant' -v outlet='Synthetic Outlet' -v operator_name='Synthetic Owner' \
  -f /tmp/bootstrap/outlet.sql >/dev/null
node "$root/tests/bakaris-synthetic-fixture.mjs" | docker exec -i "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres >/dev/null
docker exec "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -f /fixture/tests/bakaris-synthetic-worker.sql
