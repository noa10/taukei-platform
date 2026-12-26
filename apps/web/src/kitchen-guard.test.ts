import { describe, expect, it } from "vitest"
import { KitchenRecovery, type KitchenTimers } from "./kitchen-guard"

type Timer = { at: number; delay: number; callback: () => void; cancelled: boolean }

class FakeTimers implements KitchenTimers {
  now = 0
  private next = 1
  readonly requests: Timer[] = []

  setTimeout(callback: () => void, milliseconds: number) {
    const timer = { at: this.now + milliseconds, delay: milliseconds, callback, cancelled: false }
    this.requests.push(timer)
    return this.next++
  }

  clearTimeout(handle: number) {
    const timer = this.requests.find(timer => timer.delay >= 0 && handle > 0 &&
      this.requests.indexOf(timer) === handle - 1)
    if (timer) timer.cancelled = true
  }

  pending() {
    return this.requests.filter(timer => !timer.cancelled)
  }

  advance(milliseconds: number) {
    const target = this.now + milliseconds
    for (;;) {
      const timer = this.pending().filter(timer => timer.at <= target)
        .sort((left, right) => left.at - right.at)[0]
      if (!timer) break
      timer.cancelled = true
      this.now = timer.at
      timer.callback()
    }
    this.now = target
  }
}

describe("kitchen recovery timers", () => {
  it("requires a verified heartbeat after the initial watchdog is armed", () => {
    const timers = new FakeTimers()
    const expired: number[] = []
    const recovery = new KitchenRecovery(timers, generation => expired.push(generation))
    const generation = recovery.disconnect()
    recovery.watch(generation)
    expect(timers.pending().map(timer => timer.delay)).toEqual([6000])
    recovery.heartbeat(generation)
    expect(timers.pending()).toHaveLength(1)
    timers.advance(5999)
    expect(expired).toEqual([])
    timers.advance(1)
    expect(expired).toEqual([generation])
  })

  it("rearms only on a verified heartbeat after the stream is live", () => {
    const timers = new FakeTimers()
    const expired: number[] = []
    const recovery = new KitchenRecovery(timers, generation => expired.push(generation))
    const generation = recovery.disconnect()
    recovery.watch(generation)
    timers.advance(4000)
    recovery.live(generation)
    timers.advance(3000)
    recovery.heartbeat(generation)
    timers.advance(5999)
    expect(expired).toEqual([])
    timers.advance(1)
    expect(expired).toEqual([generation])
  })

  it("backs off to ten seconds and resets after a live recovery", () => {
    const timers = new FakeTimers()
    const recovery = new KitchenRecovery(timers, () => {})
    let reconnects = 0
    for (const expected of [1000, 2000, 4000, 8000, 10000, 10000]) {
      expect(recovery.scheduleReconnect(recovery.current(), () => reconnects++)).toBe(expected)
      expect(timers.pending().map(timer => timer.delay)).toEqual([expected])
      const before = reconnects
      timers.advance(expected - 1)
      expect(reconnects).toBe(before)
      timers.advance(1)
      expect(reconnects).toBe(before + 1)
    }
    expect(reconnects).toBe(6)
    recovery.live(recovery.current())
    expect(recovery.scheduleReconnect(recovery.current(), () => reconnects++)).toBe(1000)
  })

  it("disconnect clears pending work and makes old generations inert", () => {
    const timers = new FakeTimers()
    const expired: number[] = []
    const recovery = new KitchenRecovery(timers, generation => expired.push(generation))
    const old = recovery.disconnect()
    recovery.watch(old)
    recovery.live(old)
    recovery.scheduleReconnect(old, () => {
      throw new Error("stale reconnect ran")
    })
    const current = recovery.disconnect()
    expect(current).not.toBe(old)
    expect(timers.pending()).toEqual([])
    for (const timer of timers.requests) expect(() => timer.callback()).not.toThrow()
    recovery.watch(old)
    recovery.heartbeat(old)
    recovery.live(old)
    expect(recovery.scheduleReconnect(old, () => {
      throw new Error("stale reconnect accepted")
    })).toBe(0)
    expect(timers.pending()).toEqual([])
    timers.advance(60000)
    expect(expired).toEqual([])
  })
})
