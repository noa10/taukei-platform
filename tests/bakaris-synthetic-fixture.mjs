// Generates a test-only variant of a reviewed Central practice fixture.
// Two explicit source profiles exist: the PR #63 baseline and the opening
// evidence fixture. Each is pinned to its own reviewed hash and substitution
// counts; unknown profiles and count deviations fail closed.
// Provisioning and database selection are deliberately outside this module.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const profiles = {
  baseline: {
    file: 'practice-cash.sql',
    sourceHash: 'ab26830815392647ef054a5674e6fc8dc8bd0d9562bd5069fbf6806d8d90088b',
    substitutions: [
      ["'central'", "'bakaris-synthetic'", 1],
      ["'pos.example.org'", "'pos.bakaris-synthetic.test'", 1],
      ["'clerk'", "'clerk-bakaris-synthetic'", 1],
      ["'outlet-central'", "'outlet-bakaris-synthetic'", 4],
    ],
  },
  opening: {
    file: 'practice-cash-opening.sql',
    sourceHash: 'c0f73477985323a5d0edb1b303f84a95345cdc787dd32f70b3cc2c48e8ec4c56',
    substitutions: [
      ["'central'", "'bakaris-synthetic'", 1],
      ["'pos.example.org'", "'pos.bakaris-synthetic.test'", 1],
      ["'clerk'", "'clerk-bakaris-synthetic'", 1],
      ["'outlet-central'", "'outlet-bakaris-synthetic'", 12],
    ],
  },
};

export function syntheticPracticeFixture(source, profile = 'baseline') {
  if (!Object.hasOwn(profiles, profile)) {
    throw new Error(`Unknown practice fixture profile: ${profile}`);
  }
  const { sourceHash, substitutions } = profiles[profile];
  if (createHash('sha256').update(source).digest('hex') !== sourceHash) {
    throw new Error(`Practice fixture changed; review its safety before updating the pinned hash (${profile})`);
  }
  let sql = source;
  for (const [from, to, count] of substitutions) {
    if (sql.split(from).length - 1 !== count) throw new Error(`Unexpected occurrence count for ${from} (${profile})`);
    sql = sql.replaceAll(from, to);
  }
  // Fail before creating objects unless the database has exactly the intended binding.
  const guard = `BEGIN;
DO $$ BEGIN
  IF (SELECT count(*) FROM installations) <> 1 OR NOT EXISTS (
    SELECT FROM installations WHERE installation_id='bakaris-synthetic'
      AND allowed_host='pos.bakaris-synthetic.test'
      AND outlet_id='outlet-bakaris-synthetic'
      AND merchant_id='merchant-bakaris-synthetic'
  ) THEN RAISE EXCEPTION 'Expected dedicated Bakaris synthetic installation'; END IF;
  EXECUTE $create$CREATE FUNCTION public.synthetic_site_ready() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
  SET search_path=pg_catalog,public AS $body$
  SELECT (SELECT count(*) FROM public.installations)=1 AND EXISTS (
    SELECT FROM public.installations WHERE installation_id='bakaris-synthetic' AND active
      AND allowed_host='pos.bakaris-synthetic.test' AND outlet_id='outlet-bakaris-synthetic'
      AND merchant_id='merchant-bakaris-synthetic'
  )
$body$;$create$;
  EXECUTE 'REVOKE ALL ON FUNCTION public.synthetic_site_ready() FROM PUBLIC';
  EXECUTE 'GRANT EXECUTE ON FUNCTION public.synthetic_site_ready() TO taukei_app';
END $$;`;
  return sql.replace('BEGIN;', () => guard);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const profile = process.argv[2] ?? 'baseline';
  if (!Object.hasOwn(profiles, profile)) {
    process.stderr.write(`Unknown practice fixture profile: ${profile}\n`);
    process.exit(1);
  }
  const source = readFileSync(new URL(`./${profiles[profile].file}`, import.meta.url), 'utf8');
  process.stdout.write(syntheticPracticeFixture(source, profile));
}
