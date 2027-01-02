import { StrictCatalogDrawerWitnessController } from "./strict-catalog-drawer-witness.controller";
import { StrictCatalogDrawerCountController } from "./strict-catalog-drawer-count.controller";
import { StrictCatalogDrawerReadController } from "./strict-catalog-drawer-read.controller";
import { StrictCatalogPostingController } from "./strict-catalog-posting.controller";
import { CatalogController } from "./catalog.controller";
import { StrictCatalogController } from "./strict-catalog.controller";
import { StrictCatalogSettlementController } from "./strict-catalog-settlement.controller";
import { StrictCatalogPrepareController } from "./strict-catalog-prepare.controller";
import { StrictCatalogCashController } from "./strict-catalog-cash.controller";
import { SyntheticShiftCloseController } from "./synthetic-shift-close.controller";
import { TableController } from "./table.controller";
import { CashController } from "./cash.controller";
import { Module } from "@nestjs/common";
import { APP_GUARD } from "@nestjs/core";
import { AuthController } from "./auth.controller";
import { AuthGuard } from "./auth.guard";
import { AuthService } from "./auth.service";
import { APP_CONFIG, staffCatalogEnabled, practiceKitchenEnabled, syntheticIntegratedEnabled, syntheticShiftCloseEnabled, strictCatalogEnabled, strictCatalogCashEnabled, strictCatalogPrepareEnabled, strictCatalogSettlementEnabled, strictCatalogPostingEnabled, strictCatalogDrawerReadEnabled, strictCatalogDrawerCountEnabled, strictCatalogDrawerWitnessEnabled, loadConfig } from "./config";
import { DatabaseService } from "./database.service";
import { KitchenController, KitchenFeed } from "./kitchen.controller";
import { HealthController } from "./health.controller";
import { ReportsController } from "./reports.controller";
import { ReportsService } from "./reports.service";
import { ReceiptCheckoutController, SalesController } from "./sales.controller";
import { SalesService } from "./sales.service";

@Module({
  // The qualification station cannot submit a quote to the legacy cash routes.
  controllers: strictCatalogDrawerWitnessEnabled ? [StrictCatalogDrawerWitnessController, HealthController] : strictCatalogDrawerCountEnabled ? [StrictCatalogDrawerCountController, HealthController] : strictCatalogDrawerReadEnabled ? [StrictCatalogDrawerReadController, HealthController] : strictCatalogPostingEnabled ? [StrictCatalogPostingController, HealthController] : strictCatalogSettlementEnabled ? [StrictCatalogSettlementController, HealthController] : strictCatalogPrepareEnabled ? [StrictCatalogPrepareController, HealthController] : strictCatalogCashEnabled ? [StrictCatalogCashController, HealthController] : strictCatalogEnabled ? [StrictCatalogController, HealthController] : practiceKitchenEnabled
    ? [KitchenController, AuthController, HealthController]
    : staffCatalogEnabled
    ? [CatalogController, HealthController, ...(syntheticIntegratedEnabled ? [AuthController, KitchenController, ReportsController, ReceiptCheckoutController, ...(syntheticShiftCloseEnabled() ? [SyntheticShiftCloseController] : [])] : [])]
    : [TableController, CashController, HealthController, KitchenController, AuthController, SalesController, ReportsController],
  providers: [
    { provide: APP_CONFIG, useFactory: loadConfig },
    { provide: APP_GUARD, useClass: AuthGuard },
    DatabaseService,
    AuthService,
    ...(strictCatalogEnabled ? [] : practiceKitchenEnabled ? [KitchenFeed] : staffCatalogEnabled ? (syntheticIntegratedEnabled ? [KitchenFeed, ReportsService, SalesService] : []) : [KitchenFeed, ReportsService, SalesService]),
  ],
  exports: [APP_CONFIG, DatabaseService],
})
export class AppModule {}
