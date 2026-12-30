import assert from "node:assert/strict"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import test from "node:test"
import { startBoundedProcess } from "../scripts/worker-lifecycle.mjs"

const POSIX = process.platform !== "win32"

function fixture(source) {
  const dir = mkdtempSync(join(tmpdir(), "taukei-worker-lifecycle-"))
  const file = join(dir, "fixture.mjs")
  writeFileSync(file, source)
  return { dir, file, cleanup: () => rmSync(dir, { recursive: true, force: true }) }
}

const worker = (dir, source, options = {}) => startBoundedProcess({
  command: process.execPath,
  args: ["-e", source],
  cwd: dir,
  env: process.env,
  shutdownMs: 500,
  killMs: 500,
  ...options,
})

async function waitForOutput(child, text) {
  const deadline = Date.now() + 2000
  while (!child.output().includes(text)) {
    if (Date.now() >= deadline) throw new Error(`fixture did not report ${text}`)
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}

async function waitForExit(child) {
  const deadline = Date.now() + 2000
  while (child.child.exitCode === null && child.child.signalCode === null) {
    if (Date.now() >= deadline) throw new Error("fixture did not exit")
    await new Promise(resolve => setTimeout(resolve, 10))
  }
}

async function forceTerminate(child) {
  if (!child.child.pid || child.child.exitCode !== null || child.child.signalCode !== null) return
  const exit = new Promise(resolve => child.child.once("exit", resolve))
  try {
    process.kill(child.child.pid, "SIGKILL")
  } catch (error) {
    if (error.code !== "ESRCH") throw error
  }
  await Promise.race([
    exit,
    new Promise((_, reject) => setTimeout(() => reject(new Error("fixture did not terminate")), 2000)),
  ])
}

async function withWorker(source, run, options = {}) {
  const f = fixture("")
  const child = worker(f.dir, source, options)
  let primaryError
  try {
    await waitForOutput(child, "ready")
    await run(child)
  } catch (error) {
    primaryError = error
  } finally {
    try {
      await forceTerminate(child)
    } catch (error) {
      primaryError = primaryError
        ? new AggregateError([primaryError, error], "worker test and cleanup failed")
        : error
    } finally {
      f.cleanup()
    }
  }
  if (primaryError) throw primaryError
}

test("normal stop confirms process exit", { skip: POSIX ? false : "requires catchable POSIX SIGTERM" }, async () => {
  await withWorker(
    "process.on('SIGTERM', () => process.exit(0)); console.log('ready'); setInterval(() => {}, 1000)",
    async child => {
      child.assertRunning("normal shutdown")
      const result = await child.stop()
      assert.equal(result.code, 0)
      assert.equal(result.signal, null)
    },
  )
})

test("unexpected prior exit is not accepted as a clean stop", async () => {
  await withWorker("console.log('ready'); setTimeout(() => process.exit(7), 25)", async child => {
    await waitForExit(child)
    assert.throws(() => child.assertRunning("prior exit"), /exited before prior exit: code 7/)
    await assert.rejects(child.stop(), /exited unexpectedly before shutdown.*code 7/)
  })
})

test("stalled shutdown is killed, awaited and reported", {
  skip: POSIX ? false : "requires catchable POSIX SIGTERM and SIGKILL",
}, async () => {
  await withWorker("process.on('SIGTERM', () => {}); console.log('ready'); setInterval(() => {}, 1000)", async child => {
    await assert.rejects(child.stop(), /required SIGKILL after.*signal SIGKILL/)
    assert.notEqual(child.child.exitCode ?? child.child.signalCode, null)
  })
})

test("worker output is retained for exact publication evidence", async () => {
  await withWorker(
    "console.log('ready'); console.log(JSON.stringify({event:'order.updated',id:'exact'})); setTimeout(() => process.exit(0), 25)",
    async child => {
      await waitForExit(child)
      assert.equal(child.child.exitCode, 0)
      assert.equal(child.child.signalCode, null)
      assert.match(child.output(), /"id":"exact"/)
    },
  )
})

test("post-spawn signalling errors are not treated as exit and failed TERM escalates", {
  skip: POSIX ? false : "requires POSIX signal and SIGKILL verification",
}, async () => {
  await withWorker("process.on('SIGTERM', () => process.exit(0)); console.log('ready'); setInterval(() => {}, 1000)", async child => {
    const originalKill = child.child.kill.bind(child.child)
    const attempts = []
    child.child.kill = signal => {
      attempts.push(signal)
      if (signal === "SIGTERM") {
        child.child.emit("error", new Error("simulated signalling failure"))
        child.assertRunning("post-spawn signalling error")
        return false
      }
      return originalKill(signal)
    }
    await assert.rejects(child.stop(), /required SIGKILL.*signal SIGKILL.*simulated signalling failure/)
    assert.deepEqual(attempts, ["SIGTERM", "SIGKILL"])
    assert.equal(child.child.signalCode, "SIGKILL")
    assert.equal(child.child.exitCode, null)
  })
})

test("failed spawn is reported rather than accepted as an exit", async () => {
  const dir = mkdtempSync(join(tmpdir(), "taukei-worker-lifecycle-"))
  try {
    const child = startBoundedProcess({
      command: join(dir, "missing-worker"),
      args: [],
      cwd: dir,
      env: process.env,
      label: "missing worker",
      shutdownMs: 500,
      killMs: 500,
    })
    await assert.rejects(child.stop(), /missing worker could not start:.*ENOENT/)
    assert.throws(() => child.assertRunning("startup"), /missing worker could not start/)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test("stop waits for closed pipes and decodes split UTF-8", {
  skip: POSIX ? false : "requires catchable POSIX SIGTERM",
}, async () => {
  await withWorker(`
    process.on('SIGTERM', () => {
      for (const stream of [process.stdout, process.stderr]) stream.write(Buffer.from([0x82, 0xac]))
      clearInterval(timer)
    })
    const timer = setInterval(() => {}, 1000)
    console.log('ready')
    for (const stream of [process.stdout, process.stderr]) stream.write(Buffer.from([0xe2]))
  `, async child => {
    let closed = false
    child.child.once("close", () => { closed = true })
    await child.stop()
    assert.ok(closed)
    assert.equal(child.output().trim(), "ready\n€€")
  })
})
