export type Stage = "queued" | "preparing" | "ready"
export type Ticket = {
  schemaVersion: 1
  type: "order.updated"
  orderId: string
  eventId: string
  orderNumber: string
  revision: number
  stage: Stage
  createdAt: string
  items: {name:string; quantity:number; modifiers:string[]}[]
}

export class TicketConflict extends Error {}
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const stages = ["queued", "preparing", "ready"]

// Build a canonical representation before comparing REST and stream data.
// Reject unknown schema versions and inconsistent metadata rather than
// manufacturing a state transition on the board.
function readTicket(t: Ticket): Ticket {
  if (!t || t.type !== "order.updated" || t.schemaVersion !== 1 ||
      !uuid.test(t.orderId) || !uuid.test(t.eventId) ||
      typeof t.orderNumber !== "string" || !/^[1-9]\d*$/.test(t.orderNumber) ||
      !Number.isSafeInteger(t.revision) || t.revision < 1 || !t.stage ||
      stages[t.revision - 1] !== t.stage ||
      typeof t.createdAt !== "string" || !Number.isFinite(Date.parse(t.createdAt)) ||
      !Array.isArray(t.items) || !t.items.length) throw new TicketConflict("Invalid ticket")
  const items = t.items.map(item => {
    if (!item || typeof item.name !== "string" || !item.name ||
        !Number.isSafeInteger(item.quantity) || item.quantity < 1 ||
        !Array.isArray(item.modifiers) || !item.modifiers.every(m => typeof m === "string")) {
      throw new TicketConflict("Invalid order item")
    }
    return { name: item.name, quantity: item.quantity, modifiers: item.modifiers }
  })
  return {
    schemaVersion: 1, type: "order.updated", eventId: t.eventId, orderId: t.orderId,
    orderNumber: t.orderNumber, revision: t.revision, stage: t.stage, createdAt: t.createdAt, items,
  }
}

export class KitchenBoard {
  private readonly orders = new Map<string, Ticket>()
  private readonly events = new Map<string, string>()

  apply(input: Ticket): boolean {
    const ticket = readTicket(input)
    const eventKey = ticket.orderId + ":" + ticket.revision
    const previous = this.events.get(ticket.eventId)
    if (previous && previous !== eventKey) throw new TicketConflict("Event identity changed")
    const current = this.orders.get(ticket.orderId)
    if (current) {
      if (ticket.revision < current.revision) return false
      if (ticket.revision === current.revision) {
        if (JSON.stringify(current) !== JSON.stringify(ticket)) throw new TicketConflict("Conflicting revision")
        return false
      }
      if (current.orderNumber !== ticket.orderNumber || current.createdAt !== ticket.createdAt ||
          JSON.stringify(current.items) !== JSON.stringify(ticket.items)) {
        throw new TicketConflict("Order details changed")
      }
    }
    this.events.set(ticket.eventId, eventKey)
    this.orders.set(ticket.orderId, ticket)
    return true
  }

  // A new board belongs to exactly one connection. Live frames may arrive
  // before REST finishes. Merging by revision prevents a slow snapshot rollback.
  merge(tickets: Ticket[]): void {
    if (!Array.isArray(tickets)) throw new TicketConflict("Invalid snapshot")
    for (const ticket of tickets) this.apply(ticket)
  }

  list(): Ticket[] {
    return [...this.orders.values()].sort((a, b) =>
      a.orderNumber.length - b.orderNumber.length || a.orderNumber.localeCompare(b.orderNumber))
  }
}
