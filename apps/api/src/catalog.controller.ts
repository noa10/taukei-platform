import {Controller, Get, Header, Inject, Req} from "@nestjs/common";
import {ApiExcludeController} from "@nestjs/swagger";
import {RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {APP_CONFIG, AppConfig} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem, problemForDatabaseError} from "./errors";

@ApiExcludeController()
@Controller("catalog")
export class CatalogController {
  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig, private readonly db: DatabaseService) {}

  @Get()
  @RequireAuth("bearer")
  @Header("Cache-Control", "no-store")
  async read(@Req() request: AuthenticatedRequest) {
    if (process.env.TAUKEI_STAFF_CATALOG !== "enabled" || !process.env.TAUKEI_MTLS_PINS)
      throw new ApiProblem("DISABLED", "Catalog unavailable", 404);
    const staff = request.staff!;
    try {
      return await this.db.transaction(async client => {
        const result = await client.query("SELECT public.staff_catalog($1,$2,$3,$4) AS catalog",
          [this.config.installationId, staff.host, staff.id, staff.sessionVersion]);
        return result.rows[0].catalog;
      });
    } catch (error) {
      throw problemForDatabaseError(error) ?? new ApiProblem("UNAVAILABLE", "Catalog unavailable", 503);
    }
  }
}
