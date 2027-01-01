import {Controller, Get, Header, Inject, Req} from "@nestjs/common";
import {ApiExcludeController} from "@nestjs/swagger";
import {TLSSocket} from "node:tls";
import {RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {APP_CONFIG, AppConfig, strictCatalogActive, strictCatalogEnabled} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem, problemForDatabaseError} from "./errors";

// Stage A deliberately mounts no mutation endpoint, including typed opening.
@ApiExcludeController()
@Controller("catalog")
@RequireAuth("bearer")
export class StrictCatalogController {
  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig, private readonly db: DatabaseService) {}

  @Get()
  @Header("Cache-Control","no-store")
  catalog(@Req() req: AuthenticatedRequest) {
    return this.read(req,"catalog");
  }

  @Get("strict/scope")
  @Header("Cache-Control","no-store")
  scope(@Req() req: AuthenticatedRequest) {
    return this.read(req,"scope");
  }

  private async read(req: AuthenticatedRequest, operation: "scope" | "catalog") {
    if (!strictCatalogEnabled || !strictCatalogActive() ||
        !(req.socket instanceof TLSSocket) || !req.socket.authorized)
      throw new ApiProblem("DISABLED","Strict catalog unavailable",404);
    const staff=req.staff!;
    const pin=req.socket.getPeerCertificate().fingerprint256;
    try {
      const [row]=await this.db.guardedQuery(
        "SELECT public.strict_catalog_command($1,$2,$3,$4,$5,$6,$7) AS result",
        [this.config.installationId,staff.host,staff.id,staff.sessionVersion,pin,operation,{}]);
      return row.result;
    } catch(error) {
      throw problemForDatabaseError(error) ?? new ApiProblem("UNAVAILABLE","Strict catalog unavailable",503);
    }
  }
}
