#!/usr/bin/env bash
set -euo pipefail
dir=$(mktemp -d /tmp/enroll.XXXXXXXX)
trap 'pg_ctl -D "$dir/db" -m immediate stop >/dev/null && rm -rf "$dir"' EXIT
initdb -D "$dir/db" -A trust --no-locale -E UTF8 >/dev/null
export PGHOST=$dir PGDATABASE=postgres
pg_ctl -D "$dir/db" -l "$dir/log" -o "-k $dir -h ''" start
enroll() {
  psql -Xq -v site="$1" -v host="$2" -v merchant="Chef's" -v outlet=Central \
    -v operator_name="Operator One" -f db/bootstrap/outlet.sql
}
for bad in 'a pos.example.org' 'central localhost' 'central pos.example.org/path' 'central 127.0.0.1'; do
  if enroll $bad 2>"$dir/error"; then exit 1; fi
  grep -q 'violates check constraint' "$dir/error"
done
enroll central pos.example.org
if enroll another other.example.org 2>"$dir/error"; then exit 1; fi
grep -q 'Expected a new dedicated cluster' "$dir/error"
result=$(psql -XAt -v ON_ERROR_STOP=1 <<'SQL'
SELECT installations.active,installation_id,allowed_host,merchant_id,outlet_id,staff_id,m.role
FROM installations JOIN outlet_memberships m USING(outlet_id);
SELECT (SELECT count(*) FROM merchants),(SELECT count(*) FROM outlets),
 (SELECT count(*) FROM staff),(SELECT count(*) FROM shifts),(SELECT count(*) FROM menu_items);
SELECT rolcanlogin FROM pg_roles WHERE rolname='taukei_app';
SELECT has_function_privilege('taukei_app','admin_bind_installation(text,text,text,text)','EXECUTE');
SQL
)
echo "$result"
test "$result" = 'f|central|pos.example.org|merchant-central|outlet-central|owner-central|owner
1|1|1|0|0
f
f'
psql -X -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
UPDATE installations SET active=true;
INSERT INTO outlets VALUES ('other','merchant-central','Other',true);
INSERT INTO dining_tables VALUES ('other','Private'),('outlet-central','T1');
INSERT INTO menu_items VALUES ('rice','Rice',500,true),('soup','Soup',700,true),('old','Old',100,false);
INSERT INTO outlet_products VALUES ('other','soup'),('outlet-central','rice'),('outlet-central','old');
INSERT INTO modifiers VALUES ('egg','Egg',150,true);
INSERT INTO product_modifiers VALUES ('rice','egg');
DO $$
DECLARE v integer; data jsonb; bad text;
BEGIN
  SELECT session_version INTO STRICT v FROM staff;
  data := staff_catalog('central','pos.example.org','owner-central',v);
  IF data IS DISTINCT FROM '{"installationId":"central","outletId":"outlet-central","tables":["T1"],"products":[{"id":"rice","name":"Rice","priceSen":500,"modifiers":[{"id":"egg","name":"Egg","priceSen":150}]}]}'::jsonb THEN
    RAISE EXCEPTION 'Unexpected catalog %',data;
  END IF;
  FOREACH bad IN ARRAY ARRAY['anonymous','site','host','revoked'] LOOP
    IF bad='revoked' THEN UPDATE outlet_memberships SET active=false; END IF;
    BEGIN
      PERFORM staff_catalog(CASE WHEN bad='site' THEN 'other' ELSE 'central' END,
        CASE WHEN bad='host' THEN 'other.example.org' ELSE 'pos.example.org' END,
        CASE WHEN bad='anonymous' THEN NULL ELSE 'owner-central' END,v);
      RAISE EXCEPTION 'unexpected access %',bad USING ERRCODE='XX000';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
      IF SQLERRM NOT IN ('INSTALLATION_UNAVAILABLE','HOST_NOT_ALLOWED','SESSION_REVOKED','STAFF_FORBIDDEN') THEN RAISE; END IF;
    END;
  END LOOP;
END $$;
ROLLBACK;
SQL
