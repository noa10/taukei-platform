#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
source "$root/tests/synthetic-preflight.sh"
require_synthetic_docker_tools
container=$(docker run -d --pull=never --network none --tmpfs /var/lib/postgresql -e POSTGRES_HOST_AUTH_METHOD=trust -v "$root:/fixture:ro" postgres:18)
trap 'docker rm -f "$container" >/dev/null' EXIT
for _ in {1..60}; do
  if docker exec "$container" pg_isready -U postgres >/dev/null 2>&1; then break; fi
  sleep 1
done
docker exec "$container" sh -ec "cp -R /fixture/db/bootstrap /tmp/bootstrap; ln -s /fixture/db/migrations /tmp/migrations; sed -i \"s/ AND site !~ 'synthetic'//; s/ AND host !~ 'synthetic'//\" /tmp/bootstrap/outlet.sql"
docker exec "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres -v site=bakaris-synthetic -v host=pos.bakaris-synthetic.test -v merchant='Synthetic Merchant' -v outlet='Synthetic Outlet' -v operator_name='Synthetic Owner' -f /tmp/bootstrap/outlet.sql >/dev/null
node "$root/tests/bakaris-synthetic-fixture.mjs" | docker exec -i "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres >/dev/null
docker exec "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres -f /fixture/tests/bakaris-shift-close.sql >/dev/null
docker exec -i "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres <<'SQL'
DO $$ BEGIN
 IF to_regprocedure('public.synthetic_shift_close(text,text,text,integer,text,timestamptz,text,uuid,integer)') IS NULL THEN
  RAISE EXCEPTION 'synthetic shift close authority missing';
 END IF;
END $$;
UPDATE installations SET active=true;
INSERT INTO staff(id,display_name,role) VALUES ('clerk-bakaris-synthetic','Cashier','cashier');
INSERT INTO outlet_memberships VALUES ('clerk-bakaris-synthetic','outlet-bakaris-synthetic','cashier',true);
INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id) VALUES
 ('close-test','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic'),
 ('pending-test','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic'),
 ('collision-test','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic'),
 ('owner-test','owner-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic'),
 ('variance-test','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic');
INSERT INTO cash_intents(checkout_id,installation_id,outlet_id,merchant_id,cashier,shift_id,request_key,fingerprint,tendered_sen)
 VALUES ('pending','bakaris-synthetic','outlet-bakaris-synthetic','merchant-bakaris-synthetic','clerk-bakaris-synthetic','pending-test','pending-key','pending-fp',100);
DO $$ DECLARE receipt jsonb; retry jsonb; BEGIN
 IF synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','clerk-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='clerk-bakaris-synthetic'),NULL,clock_timestamp(),'close-test','11111111-1111-1111-1111-111111111111',100) IS NOT NULL THEN RAISE EXCEPTION 'cashier accepted'; END IF;
 IF synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'owner-test','44444444-4444-4444-4444-444444444444',100) IS NOT NULL THEN RAISE EXCEPTION 'self-close accepted'; END IF;
 IF synthetic_shift_close('other','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'close-test','11111111-1111-1111-1111-111111111111',100) IS NOT NULL THEN RAISE EXCEPTION 'foreign site accepted'; END IF;
 IF synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'pending-test','22222222-2222-2222-2222-222222222222',100) IS NOT NULL THEN RAISE EXCEPTION 'pending intent accepted'; END IF;
 IF EXISTS (SELECT FROM shifts WHERE id='pending-test' AND closed_at IS NOT NULL) THEN RAISE EXCEPTION 'pending shift closed'; END IF;
 receipt:=synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'close-test','11111111-1111-1111-1111-111111111111',100);
 retry:=synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'close-test','11111111-1111-1111-1111-111111111111',100);
 IF receipt IS NULL OR receipt IS DISTINCT FROM retry OR receipt->>'state'<>'balanced' OR receipt->>'expectedSen'<>'100' THEN RAISE EXCEPTION 'close or retry failed'; END IF;
 IF synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'collision-test','11111111-1111-1111-1111-111111111111',100) IS NOT NULL OR EXISTS (SELECT FROM shifts WHERE id='collision-test' AND closed_at IS NOT NULL) THEN RAISE EXCEPTION 'event collision closed another shift'; END IF;
 receipt:=synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'variance-test','55555555-5555-5555-5555-555555555555',80);
 IF receipt->>'state'<>'hold' OR receipt->>'varianceSen'<>'-20' THEN RAISE EXCEPTION 'variance not held'; END IF;
 IF synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'close-test','11111111-1111-1111-1111-111111111111',101) IS NOT NULL THEN RAISE EXCEPTION 'conflicting retry accepted'; END IF;
 BEGIN
   UPDATE synthetic_shift_counts SET amount_sen=0 WHERE shift_id='close-test';
   RAISE EXCEPTION 'mutable count';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'IMMUTABLE_COUNT' THEN RAISE; END IF;
 END;
END $$;
SQL
docker exec "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres -c "INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id) VALUES ('race-test','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic')" >/dev/null
docker exec -e PGAPPNAME=shift_intent_race "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres -c "BEGIN; INSERT INTO cash_intents(checkout_id,installation_id,outlet_id,merchant_id,cashier,shift_id,request_key,fingerprint,tendered_sen) VALUES ('race','bakaris-synthetic','outlet-bakaris-synthetic','merchant-bakaris-synthetic','clerk-bakaris-synthetic','race-test','race-key','race-fp',100); SELECT pg_sleep(3); COMMIT" >/dev/null &
intent_pid=$!
for _ in {1..50}; do
  waiting=$(docker exec "$container" psql -XAt -U postgres -d postgres -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='shift_intent_race' AND wait_event='PgSleep'")
  [[ $waiting == 1 ]] && break
  sleep .1
done
[[ ${waiting:-0} == 1 ]]
result=$(docker exec "$container" psql -XAt -v ON_ERROR_STOP=1 -U postgres -d postgres -c "SELECT synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'race-test','33333333-3333-3333-3333-333333333333',100) IS NULL")
wait "$intent_pid"
[[ $result == t ]]
if docker exec "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres -c "INSERT INTO cash_intents(checkout_id,installation_id,outlet_id,merchant_id,cashier,shift_id,request_key,fingerprint,tendered_sen) VALUES ('late','bakaris-synthetic','outlet-bakaris-synthetic','merchant-bakaris-synthetic','clerk-bakaris-synthetic','close-test','late-key','late-fp',100)" >/dev/null 2>&1; then
  printf '%s\n' 'closed shift accepted late intent' >&2; exit 1
fi
docker exec "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres -c "INSERT INTO shifts(id,staff_id,opened_at,opening_float_sen,outlet_id) VALUES ('collision-race-a','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic'),('collision-race-b','clerk-bakaris-synthetic',clock_timestamp()-interval '1 minute',100,'outlet-bakaris-synthetic')" >/dev/null
docker exec -e PGAPPNAME=shift_close_race "$container" psql -Xq -v ON_ERROR_STOP=1 -U postgres -d postgres -c "BEGIN; SELECT synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'collision-race-a','66666666-6666-6666-6666-666666666666',100); SELECT pg_sleep(3); COMMIT" >/dev/null &
close_pid=$!
for _ in {1..50}; do
  waiting=$(docker exec "$container" psql -XAt -U postgres -d postgres -c "SELECT count(*) FROM pg_stat_activity WHERE application_name='shift_close_race' AND wait_event='PgSleep'")
  [[ $waiting == 1 ]] && break
  sleep .1
done
[[ ${waiting:-0} == 1 ]]
result=$(docker exec "$container" psql -XAt -v ON_ERROR_STOP=1 -U postgres -d postgres -c "SELECT synthetic_shift_close('bakaris-synthetic','pos.bakaris-synthetic.test','owner-bakaris-synthetic',(SELECT session_version FROM staff WHERE id='owner-bakaris-synthetic'),NULL,clock_timestamp(),'collision-race-b','66666666-6666-6666-6666-666666666666',100) IS NULL")
wait "$close_pid"
[[ $result == t ]]
[[ $(docker exec "$container" psql -XAt -U postgres -d postgres -c "SELECT closed_at IS NULL FROM shifts WHERE id='collision-race-b'") == t ]]
printf '%s\n' 'Synthetic close authority checks passed.'
