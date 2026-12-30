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
  child.stdout.setEncoding("utf8").on("data", collect)
  child.stderr.setEncoding("utf8").on("data", collect)

  let exited
  const operationErrors = []
  let resolveSpawnError
  const spawnErrorPromise = new Promise(resolve => { resolveSpawnError = resolve })
  const closePromise = new Promise(resolve => {
    child.on("error", error => {
      operationErrors.push(error)
      if (child.pid === undefined) {
        resolveSpawnError(error)
      }
    })
    child.once("exit", (code, signal) => {
      exited = { code, signal }
    })
    child.once("close", (code, signal) => {
      resolve({ code, signal })
    })
  })

  const describe = result =>
    `code ${result.code ?? "none"}, signal ${result.signal ?? "none"}`
  const sendSignal = signal => {
    try {
      return child.kill(signal)
    } catch (error) {
      operationErrors.push(error)
      return false
    }
  }
  const errorDetails = () => operationErrors.length
    ? `; process errors: ${operationErrors.map(error => error.message).join("; ")}`
    : ""

  return {
    child,
    output: () => output,
    assertRunning(context) {
      if (exited) {
        throw new Error(`${label} exited before ${context}: ${describe(exited)}`)
      }
      if (child.pid === undefined) {
        throw new Error(`${label} could not start before ${context}: ${
          operationErrors.map(error => error.message).join("; ") || "no process id"
        }`)
      }
    },
    async stop() {
      if (exited) {
        throw new Error(`${label} exited unexpectedly before shutdown: ${describe(exited)}`)
      }
      if (child.pid === undefined) {
        let error
        try {
          error = await within(spawnErrorPromise, shutdownMs, `${label} did not report spawn failure`)
        } catch (timeoutError) {
          throw new Error(`${label} could not start and did not report an error`, { cause: timeoutError })
        }
        throw new Error(`${label} could not start: ${error.message}`, { cause: error })
      }

      let result = exited
      let shutdownFailure
      if (!sendSignal("SIGTERM")) {
        shutdownFailure = new Error(`${label} could not receive SIGTERM`)
      } else {
        try {
          result = await within(closePromise, shutdownMs, `${label} did not stop within ${shutdownMs}ms`)
        } catch (error) {
          shutdownFailure = error
        }
      }

      if (!result && exited) throw shutdownFailure
      if (!result) {
        let killFailure
        if (!sendSignal("SIGKILL")) {
          killFailure = new Error(`${label} could not receive SIGKILL`)
        }
        try {
          result = await within(closePromise, killMs, `${label} did not exit after SIGKILL`)
        } catch (error) {
          throw new Error(`${label} termination was not verified after ${describe({ code: null, signal: "SIGKILL" })}: ${
            killFailure?.message ?? error.message
          }; pid ${child.pid}${errorDetails()}`, { cause: shutdownFailure ?? error })
        }
        throw new Error(`${label} required SIGKILL after ${shutdownFailure?.message ?? "shutdown bound"}: ${
          describe(result)
        }${killFailure ? `; ${killFailure.message}` : ""}${errorDetails()}`, {
          cause: shutdownFailure ?? killFailure,
        })
      }
      if (result.code === 0 && result.signal === null) return result
      throw new Error(`${label} exited unexpectedly during shutdown: ${describe(result)}${errorDetails()}`)
    },
  }
}
