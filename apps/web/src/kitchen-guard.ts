export interface KitchenTimers {
  setTimeout(callback: () => void, milliseconds: number): number;
  clearTimeout(handle: number): void;
}

type WatchdogExpired = (generation: number) => void;

// Own the two timers that decide whether a kitchen screen is live or must
// resynchronize. Callbacks carry the connection generation so an old timer
// can never close or redraw the current stream.
export class KitchenRecovery {
  private generation = 0;
  private ready = false;
  private failures = 0;
  private watchdog?: number;
  private retry?: number;

  constructor(
    private readonly timers: KitchenTimers,
    private readonly onWatchdogExpired: WatchdogExpired,
  ) {}

  current(): number {
    return this.generation;
  }

  disconnect(): number {
    this.generation++;
    this.ready = false;
    if (this.watchdog !== undefined) this.timers.clearTimeout(this.watchdog);
    if (this.retry !== undefined) this.timers.clearTimeout(this.retry);
    this.watchdog = undefined;
    this.retry = undefined;
    return this.generation;
  }

  watch(generation: number): void {
    if (generation !== this.generation) return;
    if (this.watchdog !== undefined) this.timers.clearTimeout(this.watchdog);
    this.watchdog = this.timers.setTimeout(() => {
      if (generation === this.generation) this.onWatchdogExpired(generation);
    }, 6000);
  }

  heartbeat(generation: number): void {
    if (generation === this.generation && this.ready) this.watch(generation);
  }

  live(generation: number): void {
    if (generation !== this.generation) return;
    this.ready = true;
    this.failures = 0;
    this.watch(generation);
  }

  scheduleReconnect(generation: number, reconnect: () => void): number {
    if (generation !== this.generation) return 0;
    if (this.retry !== undefined) this.timers.clearTimeout(this.retry);
    const delay = Math.min(1000 * 2 ** this.failures++, 10000);
    this.retry = this.timers.setTimeout(() => {
      this.retry = undefined;
      if (generation === this.generation) reconnect();
    }, delay);
    return delay;
  }
}
