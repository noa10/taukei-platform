#!/usr/bin/env bash
# Disposable local PostgreSQL only. Run from the repository root.
set -euo pipefail
umask 077
scratch=$(mktemp -d /tmp/taukei-owner.XXXXXXXX)
cleanup() {
  local rc=$?
  if [[ -f $scratch/data/postmaster.pid ]]; then
    pg_ctl -D "$scratch/data" -m fast -w stop || { echo "Stop failed: $scratch" >&2; exit 1; }
  fi
  if [[ $rc -ne 0 ]]; then echo "Diagnostics retained: $scratch" >&2; return 1; fi
  rm -rf "$scratch"
}
trap cleanup EXIT
unset PGSERVICE PGHOSTADDR PGOPTIONS
export PGHOST=$scratch PGUSER=postgres PGDATABASE=taukei PGPORT=5432
initdb -D "$scratch/data" -U postgres -A trust >/dev/null
pg_ctl -D "$scratch/data" -o "-k $scratch -h ''" -l "$scratch/server.log" -w start
createdb taukei
APP_PASSWORD=$(openssl rand -hex 24)
export APP_PASSWORD SITE=b API_PORT=13758
sql(){ psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
sed 's@/fixtures/@db/@g' infrastructure/docker/init.sql | sql
for f in db/migrations/0007* db/migrations/0010* tests/membership.sql db/migrations/0012* db/migrations/001[5-9]* db/migrations/0020*; do
  sql -f "$f"
done
verify(){ sql -v expected_db=taukei -v expected_merchant=merchant-synthetic -v expected_outlet=outlet-synthetic -v expected_site="$SITE" -v expected_owner="$1" -f scripts/check-drawer-owner.sql; }
reject(){
  if verify "$1" >"$scratch/result" 2>&1; then exit 1; fi
  if grep -q 'Drawer migration owner verified' "$scratch/result"; then exit 1; fi
  grep -q 'Drawer migration owner mismatch' "$scratch/result"
}
verify postgres
SITE=a reject postgres
fn='public.api_drawer(text,text,text,integer,text,timestamptz,text,text,uuid,integer,text,text)'
for obj in 'TABLE public.installations' 'TABLE public.payments' 'TABLE public.drawer_events' "FUNCTION $fn"; do
  sql -c "ALTER $obj OWNER TO taukei_app"
  reject postgres
  sql -c "ALTER $obj OWNER TO postgres"
done
sql -c "ALTER FUNCTION $fn RENAME TO missing_fn"
if verify postgres >"$scratch/result" 2>&1; then exit 1; fi
grep -q 'api_drawer' "$scratch/result"
sql -c "ALTER FUNCTION ${fn/api_drawer/missing_fn} RENAME TO api_drawer"
verify postgres
reject ''
reject "postgres' OR true --"
reject "$(printf 'postgres%080d' 1)"
sql -c 'CREATE ROLE drift NOLOGIN;
  ALTER TABLE public.installations OWNER TO drift;
  ALTER TABLE public.payments OWNER TO drift;
  ALTER TABLE public.drawer_events OWNER TO drift;
'
reject postgres
reject drift
sql -c 'ALTER FUNCTION public.api_drawer(text,text,text,integer,text,timestamptz,text,text,uuid,integer,text,text) OWNER TO drift'
reject postgres
verify drift
sql -c 'ALTER TABLE public.drawer_events RENAME TO missing_drawer'
if verify drift >"$scratch/result" 2>&1; then exit 1; fi
grep -q 'public.drawer_events' "$scratch/result"
sql -c 'ALTER TABLE public.missing_drawer RENAME TO drawer_events'
verify drift
sql -c "ALTER TABLE public.installations OWNER TO taukei_app;
 ALTER TABLE public.payments OWNER TO taukei_app;
 ALTER TABLE public.drawer_events OWNER TO taukei_app;
 ALTER FUNCTION $fn OWNER TO taukei_app"
reject taukei_app
echo 'Partial and coordinated owner drift and missing table detected'
