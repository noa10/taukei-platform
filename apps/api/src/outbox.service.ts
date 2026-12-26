import { randomUUID } from "node:crypto";
import { rmSync, writeFileSync } from "node:fs";
import { Inject, Injectable } from "@nestjs/common";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";

interface ClaimedEvent {
  id: string;
  job_id: string;
  order_id: string;
  revision: number;
  attempts: number;
  payload: Record<string, unknown>;
}

@Injectable()
export class OutboxService {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly database: DatabaseService,
  ) {}

  async run(signal: AbortSignal): Promise<void> {
    rmSync(process.env.WORKER_HEARTBEAT ?? "/tmp/poll", { force: true });
    console.log(
      JSON.stringify({
        event: "worker_started",
        workerId: this.config.workerId,
        installationId: this.config.installationId,
      }),
    );
    while (!signal.aborted) {
      const claimant = this.config.workerId + ":" + randomUUID();
      try {
        const claimed = await this.database.transaction(async client => {
          await client.query("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ");
          if (!(await this.database.ready(client))) throw new Error("Worker database not ready");
          const { rows } = await client.query<ClaimedEvent>(
            "SELECT * FROM worker_claim_events($1::text, $2::text, $3::integer)",
            [this.config.installationId, claimant, 20],
          );
          return rows;
        });
        writeFileSync(process.env.WORKER_HEARTBEAT ?? "/tmp/poll", "");
        for (const notification of claimed) {
          try {
            if (
              notification.payload.schemaVersion !== 1 ||
              notification.payload.eventId !== notification.id ||
              notification.job_id !== `order.updated:${notification.order_id}:${notification.revision}` ||
              notification.payload.type !== "order.updated" ||
              notification.payload.orderId !== notification.order_id ||
              notification.payload.revision !== notification.revision
            ) {
              throw new Error("Outbox payload does not match immutable event metadata");
            }
            const completed = await this.database.checkedQuery<{ completed: boolean }>(
              "SELECT worker_complete_event($1::uuid, $2::text) AS completed",
              [notification.id, claimant],
            );
            if (!completed[0]?.completed) {
              console.error(`Worker lost its claim on ${notification.id}`);
              continue;
            }
            console.log(JSON.stringify({
              event: "order.updated",
              installationId: this.config.installationId,
              jobId: notification.job_id,
              attempts: notification.attempts,
              payload: notification.payload,
            }));
          } catch (error) {
            const message = error instanceof Error ? error.message : String(error);
            await this.database.checkedQuery(
              "SELECT worker_fail_event($1::uuid, $2::text, $3::text) AS failed",
              [notification.id, claimant, message],
            );
            console.error(`Outbox delivery failed for ${notification.id}: ${message}`);
          }
        }
        if (claimed.length === 0) {
          await new Promise((resolve) => setTimeout(resolve, this.config.workerPollMs));
        }
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        rmSync(process.env.WORKER_HEARTBEAT ?? "/tmp/poll", { force: true });
        console.error(`Worker polling failed: ${message}`);
        await new Promise((resolve) => setTimeout(resolve, Math.max(1000, this.config.workerPollMs)));
      }
    }
  }
}
