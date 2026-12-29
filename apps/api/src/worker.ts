import { checkProduction } from "./config";
import "reflect-metadata";
import { NestFactory } from "@nestjs/core";
import { OutboxService } from "./outbox.service";
import { WorkerModule } from "./worker.module";

async function bootstrap(): Promise<void> {
  checkProduction(process.env, true);
  const app = await NestFactory.createApplicationContext(WorkerModule, {
    logger: ["log", "warn", "error"],
  });
  const abortController = new AbortController();
  const stop = (): void => abortController.abort();
  process.once("SIGINT", stop);
  process.once("SIGTERM", stop);
  await app.get(OutboxService).run(abortController.signal);
  await app.close();
}

void bootstrap();
