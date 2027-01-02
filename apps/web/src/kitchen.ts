import {handoff} from "./staff-entry"
import "./kitchen.css"
import { KitchenBoard, TicketConflict, type Stage, type Ticket } from "./kitchen-board"
import { KitchenRecovery } from "./kitchen-guard"

const root = "/api/v1"
const expected = import.meta.env.VITE_TAUKEI_INSTALLATION_ID?.trim()
const get = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T
const connection = get("connection")
const workspace = get("workspace")
const message = get("message")
const signIn = get<HTMLFormElement>("signin")
const signOut = get<HTMLButtonElement>("signout")
const token = get<HTMLInputElement>("token")
const refresh = get<HTMLButtonElement>("refresh")
const clock = new Intl.DateTimeFormat("en-MY", {
  hour: "2-digit", minute: "2-digit", timeZone: "Asia/Kuala_Lumpur",
})
const empty: Record<Stage, string> = {
  queued: "No new orders", preparing: "No orders in preparation", ready: "No orders ready yet",
}

class AccessEnded extends Error {}
class NoSession extends AccessEnded {}
class SignOutUnconfirmed extends Error {}
const accessEnded = "Kitchen access ended. Sign in with a kitchen staff token."
type Session = { installationId: string; outletId: string; staffId: string; csrfToken: string }
let session: Session | undefined
let signedOutConfirmed = false
let stream: EventSource | undefined
const recovery = new KitchenRecovery({
  setTimeout: (callback, milliseconds) => window.setTimeout(callback, milliseconds),
  clearTimeout: handle => window.clearTimeout(handle),
}, generation => lost(new Error("Kitchen timeout"), generation))

async function request(path: string, options: RequestInit = {}) {
  const response = await fetch(root + path, {
    cache: "no-store", redirect: "error", signal: AbortSignal.timeout(8000), ...options,
  })
  // A rejected CSRF token or wrong host does not confirm that the cookie was revoked.
  if (path === "/auth/session" && options.method !== "POST" && response.status === 401) throw new NoSession()
  if (options.method === "DELETE" && response.status !== 204) throw new SignOutUnconfirmed()
  if ([401, 403, 421].includes(response.status)) throw new AccessEnded()
  if (response.status === 409) throw new TicketConflict()
  if (!response.ok) throw new Error("Request failed")
  if (response.status !== 204) return response.json()
}

function status(text: string, live = false) {
  connection.textContent = text
  connection.toggleAttribute("data-live", live)
}

const pending = new Map<string, number>()
let serverClock: { time: number; monotonic: number } | undefined

function disconnect() {
  recovery.disconnect()
  pending.clear()
  serverClock = undefined
  stream?.close()
  stream = undefined
  workspace.hidden = true
  for (const key of Object.keys(empty)) get(key).replaceChildren()
}

function askForAccess(reason = "", confirmed = false) {
  disconnect()
  session = undefined
  signedOutConfirmed = confirmed
  handoff(confirmed ? "" : "Reload and verify kitchen access before switching roles.")
  status(confirmed ? "Signed out" : "Access unconfirmed")
  get("site").textContent = ""
  signIn.hidden = false
  signOut.hidden = true
  message.textContent = reason
}

function lost(error: unknown, current: number) {
  if (recovery.current() !== current) return
  if (error instanceof AccessEnded) {
    askForAccess(accessEnded)
    return
  }
  disconnect()
  status("Reconnecting…")
  message.textContent = error instanceof TicketConflict ?
    "The order changed. Checking the kitchen again…" :
    "Connection interrupted. Waiting for current orders…"
  recovery.scheduleReconnect(recovery.current(), connect)
}

function element(tag: string, text: string, className = "") {
  const node = document.createElement(tag)
  node.className = className
  node.textContent = text
  return node
}

function updateElapsed() {
  if (!serverClock) return
  const now = serverClock.time + (performance.now() - serverClock.monotonic)
  workspace.querySelectorAll<HTMLElement>(".elapsed").forEach(node => {
    const minutes = Math.max(0, Math.floor((now - Number(node.dataset.start)) / 60000))
    const label = minutes + " min since order"
    if (node.textContent !== label) node.textContent = label
  })
}

function render(board: KitchenBoard, current: number) {
  const tickets = board.list()
  const focus = document.activeElement?.closest("article")?.dataset.order
  for (const stage of Object.keys(empty) as Stage[]) {
    const lane = get(stage)
    const orders = tickets.filter(t => t.stage === stage)
    get(stage + "-count").textContent = String(orders.length)
    lane.replaceChildren()
    if (!orders.length) lane.append(element("p", empty[stage], "empty"))
    for (const ticket of orders) {
      const card = element("article", "")
      card.dataset.order = ticket.orderId
      card.dataset.revision = String(ticket.revision)
      card.setAttribute("aria-label", "Order " + ticket.orderNumber)
      const top = element("div", "", "ticket-top")
      const placed = element("time", clock.format(new Date(ticket.createdAt)))
      placed.setAttribute("datetime", ticket.createdAt)
      top.append(element("h3", "#" + ticket.orderNumber), placed)
      const meta = element("div", "", "ticket-meta")
      const count = ticket.items.reduce((sum, item) => sum + item.quantity, 0)
      meta.append(element("span", count === 1 ? "1 item" : count + " items"))
      if (stage === "ready") meta.append(element("span", "Ready for pickup", "pickup"))
      else {
        const elapsed = element("span", "", "elapsed")
        elapsed.dataset.start = String(Date.parse(ticket.createdAt))
        meta.append(elapsed)
      }
      card.append(top, meta)
      for (const item of ticket.items) {
        const row = element("div", "", "item")
        const detail = element("div", item.name)
        for (const modifier of item.modifiers) detail.append(element("p", "+ " + modifier, "extra"))
        row.append(element("span", String(item.quantity), "qty"), detail)
        card.append(row)
      }
      if (pending.get(ticket.orderId) !== ticket.revision) pending.delete(ticket.orderId)
      if (stage !== "ready") {
        const button = document.createElement("button")
        button.disabled = pending.has(ticket.orderId)
        button.textContent = button.disabled ? "Updating…" : stage === "queued" ? "Start preparing" : "Mark ready"
        button.setAttribute("aria-label", button.textContent + " order " + ticket.orderNumber)
        button.onclick = () => void advance(ticket, button, current)
        card.append(button)
      }
      lane.append(card)
      if (ticket.orderId === focus) {
        const button = card.querySelector("button")
        ;(button && !button.disabled ? button : refresh).focus({ preventScroll: true })
      }
    }
  }
  updateElapsed()
}

async function advance(ticket: Ticket, button: HTMLButtonElement, current: number) {
  if (!session || current !== recovery.current() || !button.isConnected || pending.has(ticket.orderId)) return
  pending.set(ticket.orderId, ticket.revision)
  button.setAttribute("aria-label", "Updating… order " + ticket.orderNumber)
  button.disabled = true
  button.textContent = "Updating…"
  try {
    await request(`/kitchen/tickets/${ticket.orderId}/advance`, {
      method: "POST", headers: { "Content-Type": "application/json", "X-CSRF-Token": session.csrfToken },
      body: JSON.stringify({ revision: ticket.revision }),
    })
    // The outbox is asynchronous. Never infer the next stage from a click.
    window.setTimeout(() => {
      if (current === recovery.current() && pending.get(ticket.orderId) === ticket.revision) void connect()
    }, 5000)
  } catch (error) {
    lost(error, current)
  }
}

async function connect() {
  signedOutConfirmed = false
  disconnect()
  const current = recovery.current()
  handoff("Checking kitchen access…")
  status("Connecting…")
  const board = new KitchenBoard()
  try {
    const identity: Session = await request("/auth/session")
    if (recovery.current() !== current) return
    if (!expected || identity.installationId !== expected || !identity.staffId || !identity.outletId || !identity.csrfToken ||
        (session && (session.staffId !== identity.staffId || session.outletId !== identity.outletId))) {
      throw new AccessEnded()
    }
    session = identity
    handoff("Sign out before switching roles.")
    get("site").textContent = "Kitchen · " + expected.toUpperCase()
    signIn.hidden = true
    signOut.hidden = false
    let ready = false
    let snapshotLoaded = false
    const verify = (value: Session) => {
      if (value.installationId !== expected || value.outletId !== identity.outletId) throw new AccessEnded()
    }
    const source = new EventSource(root + "/kitchen/stream")
    stream = source
    recovery.watch(current)
    source.addEventListener("heartbeat", event => {
      if (recovery.current() !== current) return
      try {
        verify(JSON.parse(event.data))
        if (!snapshotLoaded) return
        if (ready) {
          recovery.heartbeat(current)
          updateElapsed()
          return
        }
        ready = true
        recovery.live(current)
        render(board, current)
        workspace.hidden = false
        message.textContent = ""
        status("Live", true)
      } catch (error) {
        lost(error, current)
      }
    })
    source.onerror = () => lost(new Error("Disconnected"), current)
    source.addEventListener("access-ended", () => lost(new AccessEnded(), current))
    source.addEventListener("order.updated", event => {
      if (recovery.current() !== current) return
      try {
        const ticket = JSON.parse(event.data)
        if (ticket.eventId !== event.lastEventId) throw new TicketConflict()
        if (board.apply(ticket) && ready) render(board, current)
      } catch (error) {
        lost(error, current)
      }
    })
    // Subscribe first. While REST is in flight the board buffers newer events.
    source.addEventListener("ready", async event => {
      if (recovery.current() !== current) return
      try {
        verify(JSON.parse(event.data))
        const snapshot = await request("/kitchen/tickets")
        if (recovery.current() !== current) return
        verify(snapshot)
        const serverTime = typeof snapshot.serverTime === "string" ? Date.parse(snapshot.serverTime) : NaN
        if (!Number.isFinite(serverTime)) throw new Error("Missing kitchen server time")
        serverClock = { time: serverTime, monotonic: performance.now() }
        board.merge(snapshot.tickets)
        snapshotLoaded = true
      } catch (error) {
        lost(error, current)
      }
    })
  } catch (error) {
    if (error instanceof NoSession && recovery.current() === current) {
      askForAccess(session ? accessEnded : "", true)
    } else lost(error, current)
  }
}

signIn.onsubmit = async event => {
  event.preventDefault()
  const submit = signIn.querySelector("button")!
  if (submit.disabled) return
  submit.disabled = true
  handoff("Checking kitchen access…")
  const headers = { Authorization: "Bearer " + token.value.trim() }
  token.value = ""
  try {
    const snapshot = await request("/kitchen/tickets", { credentials: "omit", headers })
    if (!expected || snapshot.installationId !== expected) throw new AccessEnded()
    const created: Session = await request("/auth/session", { method: "POST", headers })
    if (!created?.staffId || created.installationId !== expected || created.outletId !== snapshot.outletId || !created.csrfToken) {
      // A successful POST may have set a cookie even if the identity cannot be verified.
      askForAccess("Could not verify the kitchen session. Reload to verify access.")
      return
    }
    session = created
    message.textContent = ""
    await connect()
  } catch (error) {
    askForAccess(error instanceof AccessEnded ? "This token does not grant kitchen access here." :
      "Could not reach the kitchen. Check your connection and try again.", signedOutConfirmed && error instanceof AccessEnded)
  } finally {
    submit.disabled = false
  }
}

signOut.onclick = async () => {
  if (!session || signOut.disabled) return
  signOut.disabled = true
  disconnect()
  status("Signing out…")
  try {
    await request("/auth/session", { method: "DELETE", headers: { "X-CSRF-Token": session.csrfToken } })
    askForAccess("", true)
  } catch (error) {
    if (error instanceof NoSession) askForAccess("", true)
    else {
      status(error instanceof SignOutUnconfirmed ? "Access unconfirmed" : "Offline")
      message.textContent = "Sign-out could not be confirmed. Retry or reload to verify access before leaving this device."
    }
  } finally {
    signOut.disabled = false
  }
}

refresh.onclick = () => void connect()
window.addEventListener("pagehide", disconnect)
window.addEventListener("pageshow", event => { if (event.persisted) void connect() })
void connect()
