// Client-side SSE parser used by the disposable kitchen integration probe.
// Complete frames from one push are committed together: a malformed frame
// later in the same chunk cannot leak an earlier frame or be bypassed later.
export function createKitchenEventStreamParser() {
  let buffer = ""
  let failure
  return {
    push(text) {
      if (failure) throw failure
      buffer += text
      const frames = []
      try {
        for (;;) {
          const boundary = buffer.indexOf("\n\n")
          if (boundary < 0) return frames
          const frame = buffer.slice(0, boundary)
          buffer = buffer.slice(boundary + 2)
          if (!frame || frame.split("\n").every(line => line.startsWith(":"))) continue
          const event = /^event: (.*)$/m.exec(frame)?.[1]
          const id = /^id: (.*)$/m.exec(frame)?.[1]
          const data = /^data: (.*)$/m.exec(frame)?.[1]
          if (!event || !data) throw new SyntaxError("Kitchen frame requires event and data")
          frames.push({ event, ...(id ? { id } : {}), data: JSON.parse(data) })
        }
      } catch (error) {
        buffer = ""
        failure = error
        throw error
      }
    },
    finish() {
      if (failure) throw failure
      if (buffer) {
        failure = new SyntaxError("Unterminated kitchen frame")
        throw failure
      }
    },
    reset() {
      if (!failure) buffer = ""
    },
  }
}
