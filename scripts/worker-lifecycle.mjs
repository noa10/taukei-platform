import { spawn } from "node:child_process"

function within(promise, milliseconds, message) {
  let timer
  return Promise.race([
    promise,
    new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error(message)), milliseconds)
    }),
  ]).finally(() => clearTimeout(timer))
}

export function startBoundedProcess({
  command,
  args,
  cwd,
  env,
  label = "worker",
  shutdownMs = 5000,
  killMs = 2000,
}) {
  const child = spawn(command, args, {
    cwd,
    env,
    stdio: ["ignore", "pipe", "pipe"],
  })
  let output = ""
  const collect = chunk => { output += chunk }
  child.stdout.on("data", collect)
  child.stderr.on("data", collect)

  let exited
  const exitPromise = new Promise(resolve => {
    child.once("error", error => {
      exited = { code: null, signal: null, error }
      resolve(exited)
    })
    child.once("exit", (code, signal) => {
      exited = { code, signal }
      resolve(exited)
    })
  })

  const describe = result => result.error?.message ??
    `code ${result.code ?? "none"}, signal ${result.signal ?? "none"}`

  return {
    child,
    output: () => output,
    assertRunning(context) {
      if (exited || child.exitCode !== null || child.signalCode !== null) {
        throw new Error(`${label} exited before ${context}: ${exited ? describe(exited) : "unknown status"}`)
      }
    },
    async stop() {
      if (exited) {
        throw new Error(`${label} exited unexpectedly before shutdown: ${describe(exited)}`)
      }
      if (!child.kill("SIGTERM")) {
        throw new Error(`${label} could not receive SIGTERM`)
      }
      let result
      try {
        result = await within(exitPromise, shutdownMs, `${label} did not stop within ${shutdownMs}ms`)
      } catch (error) {
        if (!exited && !child.kill("SIGKILL")) {
          throw new Error(`${label} did not stop and could not receive SIGKILL`, { cause: error })
        }
        result = await within(exitPromise, killMs, `${label} did not exit after SIGKILL`)
        throw new Error(`${label} required SIGKILL after ${shutdownMs}ms: ${describe(result)}`, { cause: error })
      }
      if (result.code === 0 && result.signal === null) return result
      throw new Error(`${label} exited unexpectedly during shutdown: ${describe(result)}`)
    },
  }
}
