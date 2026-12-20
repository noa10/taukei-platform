import { Module } from "@nestjs/common";
import { AuthService } from "./auth.service";
import { APP_CONFIG, loadConfig } from "./config";
import { DatabaseService } from "./database.service";
import { HealthController } from "./health.controller";
import { SalesController } from "./sales.controller";
import { SalesService } from "./sales.service";

@Module({
  controllers: [HealthController, SalesController],
  providers: [
    { provide: APP_CONFIG, useFactory: loadConfig },
    DatabaseService,
    AuthService,
    SalesService,
  ],
  exports: [APP_CONFIG, DatabaseService],
})
export class AppModule {}
