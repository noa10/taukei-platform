import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { syntheticPracticeFixture } from './bakaris-synthetic-fixture.mjs';

const original = readFileSync(new URL('./practice-cash.sql', import.meta.url), 'utf8');
const opening = readFileSync(new URL('./practice-cash-opening.sql', import.meta.url), 'utf8');

function unguard(generated) {
  return generated.replace(/DO \$\$ BEGIN\n  IF \(SELECT count\(\*\) FROM installations\)[\s\S]*?END \$\$;\n/, '')
    .replaceAll("'bakaris-synthetic'", "'central'")
    .replaceAll("'pos.bakaris-synthetic.test'", "'pos.example.org'")
    .replaceAll("'clerk-bakaris-synthetic'", "'clerk'")
    .replaceAll("'outlet-bakaris-synthetic'", "'outlet-central'");
}

test('the dedicated baseline fixture preserves the complete practice implementation with fixed identities', () => {
  const generated = syntheticPracticeFixture(original);
  assert.match(generated, /installation_id='bakaris-synthetic'/);
  assert.match(generated, /allowed_host='pos\.bakaris-synthetic\.test'/);
  assert.match(generated, /outlet_id='outlet-bakaris-synthetic'/);
  assert.match(generated, /merchant_id='merchant-bakaris-synthetic'/);
  assert.match(generated, /IF site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos\.bakaris-synthetic\.test'/);
  assert.match(generated, /actor IS DISTINCT FROM 'clerk-bakaris-synthetic'/);
  assert.equal(unguard(generated), original);
});

test('the dedicated opening fixture preserves the opening evidence implementation with fixed identities', () => {
  const generated = syntheticPracticeFixture(opening, 'opening');
  assert.match(generated, /installation_id='bakaris-synthetic'/);
  assert.match(generated, /allowed_host='pos\.bakaris-synthetic\.test'/);
  assert.match(generated, /outlet_id='outlet-bakaris-synthetic'/);
  assert.match(generated, /merchant_id='merchant-bakaris-synthetic'/);
  assert.match(generated, /IF site IS DISTINCT FROM 'bakaris-synthetic' OR hostname IS DISTINCT FROM 'pos\.bakaris-synthetic\.test'/);
  assert.match(generated, /actor IS DISTINCT FROM 'clerk-bakaris-synthetic'/);
  assert.match(generated, /'COMMITTED'/);
  assert.match(generated, /'FENCED_NO_OPENING'/);
  assert.match(generated, /op='opening-scope'/);
  assert.equal((generated.match(/'outlet-bakaris-synthetic'/g) ?? []).length, 14);
  assert.equal(unguard(generated), opening);
});

test('profiles are explicit and wrong source or unknown profile fail closed', () => {
  assert.throws(() => syntheticPracticeFixture(original, 'unknown'), /Unknown practice fixture profile/);
  assert.throws(() => syntheticPracticeFixture(opening), /review its safety/);
  assert.throws(() => syntheticPracticeFixture(original, 'opening'), /review its safety/);
});

test('source changes fail closed pending review', () => {
  assert.throws(() => syntheticPracticeFixture(original.replace('STAFF_FORBIDDEN', 'IGNORED')), /review its safety/);
  assert.throws(() => syntheticPracticeFixture(opening.replace('FENCED_NO_OPENING', 'IGNORED'), 'opening'), /review its safety/);
});
