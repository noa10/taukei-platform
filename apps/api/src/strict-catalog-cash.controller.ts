import {Controller, Get, Header, Inject, Req} from "@nestjs/common";
import {ApiExcludeController} from "@nestjs/swagger";
import {TLSSocket} from "node:tls";
import {RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {verifiedBearerExpiry} from "./auth.service";
import {APP_CONFIG, AppConfig, strictCatalogCashActive, strictCatalogCashEnabled} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem, problemForDatabaseError} from "./errors";

// B0 proves the verified expiry carrier on reads alone. No financial routes.
@ApiExcludeController()
@Controller("catalog")
@RequireAuth("bearer")
export class StrictCatalogCashController {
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
    if (!strictCatalogCashEnabled || !strictCatalogCashActive() ||
        !(req.socket instanceof TLSSocket) || !req.socket.authorized)
      throw new ApiProblem("DISABLED","Strict cash unavailable",404);
    const staff=req.staff;
    const expiry=verifiedBearerExpiry(staff);
    if (!staff || typeof expiry !== "number" || !Number.isSafeInteger(expiry) || expiry <= 0 || Date.now()/1000 >= expiry)
      throw new ApiProblem("INVALID_SESSION","The staff session is invalid or expired",401);
    if (Object.keys(req.query).length !== 0 || (req.body !== undefined &&
        (!req.body || typeof req.body !== "object" || Array.isArray(req.body) || Object.keys(req.body).length !== 0)))
      throw new ApiProblem("INVALID_REQUEST","Strict reads accept no arguments",400);
    const pin=req.socket.getPeerCertificate().fingerprint256;
    try {
      const [row]=await this.db.guardedQuery(
        "SELECT public.strict_cash_command($1,$2,$3,$4,$5,$6::bigint,$7,$8) AS result",
        [this.config.installationId,staff.host,staff.id,staff.sessionVersion,pin,expiry,operation,{}]);
      return row.result;
    } catch(error) {
      throw problemForDatabaseError(error) ?? new ApiProblem("UNAVAILABLE","Strict cash unavailable",503);
    }
  }
}
