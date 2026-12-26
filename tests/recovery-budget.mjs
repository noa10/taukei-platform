// Shared by the API checks and the kitchen listener so both report from the same hop start.
export function elapsedMs(started) {
  if (!started) throw new Error('ALERT missing drill start time')
  return Number((process.hrtime.bigint() - BigInt(started)) / 1000000n)
}

export function assertWithinBudget(started, label) {
  const ms = elapsedMs(started)
  console.log(label, 'ms', ms)
  if (ms > Number(process.env.DRILL_LIMIT_MS || 30000)) {
    throw new Error('ALERT recovery budget exceeded ' + label + ' ' + ms + 'ms')
  }
  return ms
}
