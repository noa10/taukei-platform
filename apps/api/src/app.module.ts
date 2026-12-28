import { CatalogController } from "./catalog.controller";
import { TableController } from "./table.controller";
import { CashController } from "./cash.controller";
import { Module } from "@nestjs/common";
import { APP_GUARD } from "@nestjs/core";
import { AuthController } from "./auth.controller";
import { AuthGuard } from "./auth.guard";
import { AuthService } from "./auth.service";
import { APP_CONFIG, loadConfig } from "./config";
import { DatabaseService } from "./database.service";
import { KitchenController, KitchenFeed } from "./kitchen.controller";
import { HealthController } from "./health.controller";
import { ReportsController } from "./reports.controller";
import { ReportsService } from "./reports.service";
import { SalesController } from "./sales.controller";
import { SalesService } from "./sales.service";

@Module({
  // The qualification station cannot submit a quote to the legacy cash routes.
  controllers: process.env.TAUKEI_STAFF_CATALOG === "enabled"
    ? [CatalogController, HealthController]
    : [TableController, CashController, HealthController, KitchenController, AuthController, SalesController, ReportsController],
  providers: [
    { provide: APP_CONFIG, useFactory: loadConfig },
    { provide: APP_GUARD, useClass: AuthGuard },
    DatabaseService,
    KitchenFeed,
    AuthService,
    ReportsService,
    SalesService,
  ],
  exports: [APP_CONFIG, DatabaseService],
})
export class AppModule {}
