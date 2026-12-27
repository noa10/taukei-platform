import test from 'node:test'
import assert from 'node:assert/strict'
import { assertWithinBudget } from './recovery-budget.mjs'

test('inclusive deadline and first overrun', () => {
  const check = now => assertWithinBudget('100', 'snapshot', now, '5')
  assert.equal(check(5000100n), 5)
  for (const now of [5000101n, 6000100n]) assert.throws(() => check(now), /ALERT recovery budget exceeded snapshot 6ms/)
})
test('invalid clocks and limits fail closed', () => {
  for (const start of ['', undefined, 'later', '-1', '11'])
    assert.throws(() => assertWithinBudget(start, 'API', 10n, '1'), /ALERT .*drill start time/)
  for (const limit of ['', '0', '-1', 'Infinity', 'NaN', '1e4', ' 2', '1000000000'])
    assert.throws(() => assertWithinBudget('1', 'API', 10n, limit), /ALERT invalid recovery budget/)
})
