export async function cleanupResources(steps, primaryError) {
  const errors = []
  for (const step of steps) {
    try {
      await step()
    } catch (error) {
      errors.push(error)
    }
  }
  if (primaryError && errors.length) {
    throw new AggregateError([primaryError, ...errors], "primary failure and cleanup failures")
  }
  if (primaryError) throw primaryError
  if (errors.length === 1) throw errors[0]
  if (errors.length) throw new AggregateError(errors, "resource cleanup failures")
}
