import assert from "node:assert/strict"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import test from "node:test"
import { startBoundedProcess } from "../scripts/worker-lifecycle.mjs"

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

test("normal stop confirms process exit", async () => {
  const f = fixture("")
  try {
    const child = worker(f.dir, "process.on('SIGTERM', () => process.exit(0)); console.log('ready'); setInterval(() => {}, 1000)")
    await waitForOutput(child, "ready")
    child.assertRunning("normal shutdown")
    const result = await child.stop()
    assert.equal(result.code, 0)
    assert.equal(result.signal, null)
  } finally {
    f.cleanup()
  }
})

test("unexpected prior exit is not accepted as a clean stop", async () => {
  const f = fixture("")
  try {
    const child = worker(f.dir, "process.exit(7)")
    await new Promise(resolve => setTimeout(resolve, 100))
    await assert.rejects(child.stop(), /exited unexpectedly.*code 7/)
  } finally {
    f.cleanup()
  }
})

test("stalled shutdown is killed, awaited and reported", async () => {
  const f = fixture("")
  try {
    const child = worker(f.dir, "process.on('SIGTERM', () => {}); setInterval(() => {}, 1000)")
    await new Promise(resolve => setTimeout(resolve, 100))
    await assert.rejects(child.stop(), /required SIGKILL.*signal SIGKILL/)
    assert.notEqual(child.child.exitCode ?? child.child.signalCode, null)
  } finally {
    f.cleanup()
  }
})

test("worker output is retained for exact publication evidence", async () => {
  const f = fixture("")
  try {
    const child = worker(f.dir, "process.on('SIGTERM', () => process.exit(0)); console.log(JSON.stringify({event:'order.updated',id:'exact'})); setInterval(() => {}, 1000)")
    await new Promise(resolve => setTimeout(resolve, 100))
    assert.match(child.output(), /"id":"exact"/)
    await child.stop()
  } finally {
    f.cleanup()
  }
})
