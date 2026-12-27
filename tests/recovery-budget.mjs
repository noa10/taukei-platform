// Both API and kitchen probes use the same monotonic hop start.
export function elapsedMs(started, now = process.hrtime.bigint()) {
  if (!/^[0-9]{1,24}$/.test(started)) throw Error('ALERT invalid drill start time')
  const elapsed = now - BigInt(started)
  if (elapsed < 0n) throw Error('ALERT future drill start time')
  // Round up so even a sub-millisecond overrun fails.
  return Number((elapsed + 999999n) / 1000000n)
}

export function assertWithinBudget(started, label, now, limit = process.env.DRILL_LIMIT_MS ?? '30000') {
  if (!/^[1-9][0-9]{0,8}$/.test(limit)) throw Error('ALERT invalid recovery budget')
  const ms = elapsedMs(started, now)
  console.log(label, 'ms', ms)
  if (ms > Number(limit)) throw Error('ALERT recovery budget exceeded ' + label + ' ' + ms + 'ms')
  return ms
}
