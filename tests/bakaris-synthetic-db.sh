#!/usr/bin/env bash
set -euo pipefail
# The only database this test can address is the container it creates itself.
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
# Copy the bootstrap into the container; the repository remains read-only. Only
# the two synthetic-name exclusions are relaxed in this disposable cluster.
docker exec "$container" sh -ec "cp -R /fixture/db/bootstrap /tmp/bootstrap; ln -s /fixture/db/migrations /tmp/migrations; sed -i \"s/ AND site !~ 'synthetic'//; s/ AND host !~ 'synthetic'//\" /tmp/bootstrap/outlet.sql"
docker exec "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres \
  -v site=bakaris-synthetic -v host=pos.bakaris-synthetic.test \
  -v merchant='Synthetic Merchant' -v outlet='Synthetic Outlet' -v operator_name='Synthetic Owner' \
  -f /tmp/bootstrap/outlet.sql >/dev/null
# An incorrect binding must abort before any fixture object is created.
docker exec "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -c "UPDATE installations SET allowed_host='other.example.org'" >/dev/null
if node "$root/tests/bakaris-synthetic-fixture.mjs" | docker exec -i "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres >/dev/null 2>&1; then
  printf '%s\n' 'fixture unexpectedly accepted a foreign host' >&2; exit 1
fi
docker exec "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres -c "UPDATE installations SET allowed_host='pos.bakaris-synthetic.test'" >/dev/null
node "$root/tests/bakaris-synthetic-fixture.mjs" | docker exec -i "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres >/dev/null
docker exec -i "$container" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres <<'SQL'
DO $$
DECLARE site text; host text; actor text;
BEGIN
  FOR site,host,actor IN VALUES
    ('central','pos.bakaris-synthetic.test','clerk-bakaris-synthetic'),
    ('bakaris-synthetic','pos.example.org','clerk-bakaris-synthetic'),
    ('bakaris-synthetic','pos.bakaris-synthetic.test','clerk'),
    (NULL,'pos.bakaris-synthetic.test','clerk-bakaris-synthetic')
  LOOP
    BEGIN
      PERFORM practice_cash(site,host,actor,1,NULL,'open','{"shiftId":"s","openingSen":0}');
      RAISE EXCEPTION 'foreign identity accepted' USING ERRCODE='XX000';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM <> 'STAFF_FORBIDDEN' THEN RAISE; END IF;
    END;
  END LOOP;
  IF EXISTS (SELECT FROM shifts) THEN RAISE EXCEPTION 'unexpected shift'; END IF;
END $$;
SQL
printf '%s\n' 'Synthetic fixture provisioning and foreign identity checks passed.'
