import { Module } from "@nestjs/common";
import { APP_CONFIG, loadConfig } from "./config";
import { DatabaseService } from "./database.service";
import { OutboxService } from "./outbox.service";

@Module({
  providers: [
    { provide: APP_CONFIG, useFactory: () => loadConfig(true) },
    DatabaseService,
    OutboxService,
  ],
})
export class WorkerModule {}
