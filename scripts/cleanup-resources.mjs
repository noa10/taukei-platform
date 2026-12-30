export async function cleanupResources(steps, primaryError) {
  const errors = []
  for (const step of steps) {
    try {
      await step()
    } catch (error) {
      errors.push(error)
    }
  }
  if (primaryError) errors.unshift(primaryError)
  if (errors.length === 1) throw errors[0]
  if (errors.length) {
    const messages = errors.map(error => error?.message ?? String(error))
    throw new AggregateError(errors, messages.join("; "))
  }
}
