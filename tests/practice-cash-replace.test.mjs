import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFileSync } from 'node:fs';
import { replacementSql } from '../scripts/practice-cash-replace.mjs';

const source = readFileSync(new URL('./practice-cash.sql', import.meta.url), 'utf8');
const known = '8814d03caff25a7d9b15c6e8f12890b729f46db98fd5d4c1e007b5b6ed05420b';

test('replacement contains exactly one function, verifies before and after, no table DDL', () => {
  const sql = replacementSql('private_rehearsal', known, source);
  assert.equal((sql.match(/^CREATE OR REPLACE FUNCTION public\.practice_cash\(/gm) ?? []).length, 1);
  assert.doesNotMatch(sql, /^CREATE TABLE/m);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.practice_cash.* FROM PUBLIC;/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.practice_cash.* TO taukei_app;/);
  assert.equal((sql.match(/Practice table contract or grants differ/g) ?? []).length, 2);
  assert.equal((sql.match(/Practice function owner, metadata, grants or expected body digest differ/g) ?? []).length, 2);
  assert.ok(sql.indexOf(known) < sql.indexOf('CREATE OR REPLACE FUNCTION'));
  assert.ok(sql.lastIndexOf('4ba01e34ee01ad5987ee33189b570ca6a4d19401e29157857e804b48fa49f46a') > sql.indexOf('CREATE OR REPLACE FUNCTION'));
  assert.ok(sql.endsWith('COMMIT;\n'));
});

test('wrong recorded database identifier, old hash, or altered source fail closed', () => {
  assert.throws(() => replacementSql("bad'db", known, source));
  assert.throws(() => replacementSql('private_rehearsal', '0'.repeat(64), source));
  assert.throws(() => replacementSql('private_rehearsal', known, source.replace('STAFF_FORBIDDEN', 'IGNORED')));
});
