import {
  Controller, Get, HttpCode, Inject, Injectable, OnModuleDestroy, Param, ParseUUIDPipe,
  Post, Req, Res,
} from "@nestjs/common";
import { ApiExcludeController } from "@nestjs/swagger";
import { Response } from "express";
import { Client } from "pg";
import { RequireAuth } from "./auth.decorators";
import { AuthenticatedRequest } from "./auth.guard";
import { AuthedStaff, AuthService } from "./auth.service";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";
import { ApiProblem, problemForDatabaseError } from "./errors";

interface Ticket {
  schemaVersion: number;
  type: "order.updated";
  orderId: string;
  eventId: string;
  revision: number;
  orderNumber: string;
  stage: string;
  createdAt: string;
  items: unknown[];
}

// One listener per API process. NOTIFY is only a wake-up signal. Its raw body
// is never forwarded to a client or used to decide which orders it may read.
@Injectable()
export class KitchenFeed implements OnModuleDestroy {
  private client?: Client;
  private readonly subscribers = new Set<() => void>();
  private stopped = false;

  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig) {}

  subscribe(refresh: () => void): () => void {
    this.subscribers.add(refresh);
    this.connect();
    return () => this.subscribers.delete(refresh);
  }

  private connect(): void {
    if (this.client || this.stopped) return;
    const client = new Client({
      connectionString: this.config.databaseUrl,
      application_name: "taukei-kitchen",
      connectionTimeoutMillis: 3000,
    });
    this.client = client;
    const reset = () => {
      if (this.client !== client) return;
      this.client = undefined;
      void client.end().catch(() => {});
      // The next heartbeat will reconnect and read the durable projection.
    };
    client.on("error", reset);
    client.on("end", reset);
    client.on("notification", () => {
      for (const refresh of this.subscribers) refresh();
    });
    void client.connect().then(() => client.query("LISTEN taukei_order_updated")).catch(reset);
  }

  ensureListener(): void {
    if (this.subscribers.size) this.connect();
  }

  async onModuleDestroy(): Promise<void> {
    this.stopped = true;
    const client = this.client;
    this.client = undefined;
    if (client) await client.end();
  }
}

@ApiExcludeController()
@Controller("kitchen")
@RequireAuth("either")
export class KitchenController {
  constructor(
    private readonly auth: AuthService,
    private readonly db: DatabaseService,
    private readonly feed: KitchenFeed,
  ) {}

  private args(staff: AuthedStaff) {
    return [staff.installationId, staff.host, staff.id, staff.sessionVersion, staff.sessionHash,
      this.auth.now().toISOString()];
  }

  private async tickets(staff: AuthedStaff): Promise<Ticket[]> {
    const rows = await this.db.guardedQuery<{ ticket: Ticket }>(
      "SELECT ticket FROM api_kitchen_tickets($1,$2,$3,$4,$5,$6) AS ticket",
      this.args(staff),
    );
    return rows.map(row => row.ticket);
  }

  @Get("tickets")
  async snapshot(@Req() request: AuthenticatedRequest, @Res() response: Response): Promise<void> {
    const staff = request.staff!;
    const tickets = await this.tickets(staff);
    response.setHeader("Cache-Control", "no-store");
    response.json({ installationId: staff.installationId, outletId: staff.outletId, serverTime: new Date().toISOString(), tickets });
  }

  @Post("tickets/:orderId/advance")
  @HttpCode(202)
  async advance(
    @Req() request: AuthenticatedRequest,
    @Param("orderId", ParseUUIDPipe) orderId: string,
  ): Promise<{ eventId: string }> {
    const body = request.body;
    if (!body || Object.keys(body).length !== 1 ||
        !Number.isSafeInteger(body.revision) || body.revision < 1 || body.revision > 3) {
      throw new ApiProblem("INVALID_REVISION", "Send only the current ticket revision", 400);
    }
    const [row] = await this.db.guardedQuery<{ id: string }>(
      "SELECT api_advance_kitchen($1,$2,$3,$4,$5,$6,$7,$8) AS id",
      [...this.args(request.staff!), orderId, body.revision],
    );
    return { eventId: row.id };
  }

  @Get("stream")
  async stream(@Req() request: AuthenticatedRequest, @Res() response: Response): Promise<void> {
    const initial = request.staff!;
    // Deny before flushing any stream headers. Subscribe before the client
    // reads its REST snapshot. The first refresh also covers the LISTEN gap.
    const baseline = await this.tickets(initial);
    if (response.destroyed) return;
    const seen = new Map(baseline.map(t => [t.orderId, t]));
    let running = false;
    let dirty = false;
    let closed = false;

    const close = () => {
      if (closed) return;
      closed = true;
      clearInterval(heartbeat);
      clearTimeout(deadline);
      unsubscribe();
      if (!response.destroyed) response.end();
    };
    const send = (event: string, data: unknown, id?: string) => {
      if (closed) return;
      const frame = (id ? `id: ${id}\n` : "") + `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
      if (!response.write(frame)) close(); // slow consumers recover through REST
    };

    const refresh = async () => {
      if (closed) return;
      if (running) {
        dirty = true;
        return;
      }
      running = true;
      try {
        do {
          dirty = false;
          const current = await this.auth.authenticate({
            authorization: request.headers.authorization,
            cookie: request.headers.cookie, method: "GET", host: initial.host,
          }, "either");
          if (current.id !== initial.id || current.installationId !== initial.installationId ||
              current.outletId !== initial.outletId || current.merchantId !== initial.merchantId) {
            throw new ApiProblem("SESSION_REVOKED", "Kitchen scope changed", 401);
          }
          const tickets = await this.tickets(current);
          if (closed) return;
          const ids = new Set(tickets.map(ticket => ticket.orderId));
          if (ids.size !== tickets.length || [...seen.keys()].some(id => !ids.has(id))) {
            throw new ApiProblem("KITCHEN_PROJECTION_CONFLICT", "Missing or duplicate ticket", 409);
          }
          deadline.refresh();
          for (const ticket of tickets) {
            const prior = seen.get(ticket.orderId);
            if (prior && (
              ticket.revision < prior.revision ||
              (ticket.revision === prior.revision && (ticket.stage !== prior.stage ||
                ticket.eventId !== prior.eventId || ticket.type !== prior.type ||
                ticket.schemaVersion !== prior.schemaVersion)) ||
              ticket.orderNumber !== prior.orderNumber ||
              ticket.createdAt !== prior.createdAt ||
              JSON.stringify(ticket.items) !== JSON.stringify(prior.items)
            )) {
              throw new ApiProblem(
                "KITCHEN_PROJECTION_CONFLICT",
                "Kitchen projection regressed or changed an immutable order field",
                409,
              );
            }
            if (prior && ticket.revision <= prior.revision) continue;
            seen.set(ticket.orderId, ticket);
            send("order.updated", ticket, ticket.eventId);
          }
          send("heartbeat", { installationId: current.installationId, outletId: current.outletId });
        } while (dirty && !closed);
      } catch (error) {
        const problem = error instanceof ApiProblem ? error : problemForDatabaseError(error);
        const status = problem?.getStatus();
        if (status === 401 || status === 403 || status === 421) {
          send("access-ended", {});
        } else {
          console.error("Kitchen stream refresh interrupted", {
            code: problem?.code ?? "UNEXPECTED_ERROR",
            status: status ?? 500,
          });
        }
        close();
      } finally {
        running = false;
      }
    };

    const unsubscribe = this.feed.subscribe(() => void refresh());
    const deadline = setTimeout(close, 5000);
    const heartbeat = setInterval(() => {
      this.feed.ensureListener();
      void refresh();
      if (!closed && !response.write(": keep-alive\n\n")) close();
    }, 1000);
    response.once("close", close);
    response.once("error", close);
    response.set({
      "Content-Type": "text/event-stream; charset=utf-8", "Cache-Control": "no-store, no-transform",
      "X-Accel-Buffering": "no",
    });
    send("ready", { installationId: initial.installationId, outletId: initial.outletId });
    void refresh();
  }
}
