import {Body, Controller, Get, Header, HttpCode, Inject, Post, Req} from "@nestjs/common";
import {ApiExcludeController} from "@nestjs/swagger";
import {TLSSocket} from "node:tls";
import {RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {verifiedBearerExpiry} from "./auth.service";
import {APP_CONFIG, AppConfig, strictCatalogDrawerReadActive, strictCatalogDrawerReadEnabled} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem, problemForDatabaseError} from "./errors";

import {validStrictOpening, validStrictQuote, validStrictPrepare} from "./strict-catalog-prepare.controller";

const exact = (value: unknown, keys: string[]): value is Record<string, unknown> =>
  !!value && typeof value==="object" && !Array.isArray(value) &&
  Object.keys(value).length===keys.length && keys.every(k=>Object.hasOwn(value,k));

type Operation = "scope"|"catalog"|"opening-scope"|"opening"|"opening-lookup"|"opening-reconcile"|"quote"|"prepare"|"lookup"|"settle"|"drawer-read";

// C01 preserves exactly B2b synthetic data operations and adds one read only.
export function validStrictDrawerRead(v:unknown):boolean {
  if (!exact(v,["shiftId","expectedScope"]) || typeof v.shiftId!=="string" || !/^[a-zA-Z0-9_-]{1,100}$/.test(v.shiftId)) return false;
  const sc=v.expectedScope;
  const identity=(x:unknown)=>typeof x==="string" && x.length>0 && x.length<=256 && !/[\x00-\x1f\x7f]/.test(x);
  return exact(sc,["installationId","outletId","staffId","sessionVersion","deviceFingerprint"]) &&
    identity(sc.installationId) && identity(sc.outletId) && identity(sc.staffId) &&
    typeof sc.sessionVersion==="number" && Number.isSafeInteger(sc.sessionVersion) &&
    sc.sessionVersion>=1 && sc.sessionVersion<=2147483647 &&
    typeof sc.deviceFingerprint==="string" && /^(?:[A-F0-9]{2}:){31}[A-F0-9]{2}$/.test(sc.deviceFingerprint);
}
@ApiExcludeController()
@Controller("catalog")
@RequireAuth("bearer")
export class StrictCatalogDrawerReadController {
  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig, private readonly db: DatabaseService) {}

  @Get() @Header("Cache-Control","no-store") catalog(@Req() req:AuthenticatedRequest) { return this.read(req,"catalog"); }
  @Get("strict/scope") @Header("Cache-Control","no-store") scope(@Req() req:AuthenticatedRequest) { return this.read(req,"scope"); }
  @Get("opening/scope") @Header("Cache-Control","no-store") openingScope(@Req() req:AuthenticatedRequest) { return this.read(req,"opening-scope"); }
  @Post("opening") @HttpCode(200) @Header("Cache-Control","no-store")
  opening(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"opening",body,validStrictOpening); }
  @Post("opening/lookup") @HttpCode(200) @Header("Cache-Control","no-store")
  openingLookup(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"opening-lookup",body,validStrictOpening); }
  @Post("opening/reconcile") @HttpCode(200) @Header("Cache-Control","no-store")
  openingReconcile(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"opening-reconcile",body,validStrictOpening); }
  @Post("strict/quote") @HttpCode(200) @Header("Cache-Control","no-store")
  quote(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"quote",body,validStrictQuote); }
  @Post("strict/prepare") @HttpCode(200) @Header("Cache-Control","no-store")
  prepare(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"prepare",body,validStrictPrepare); }
  @Post("strict/lookup") @HttpCode(200) @Header("Cache-Control","no-store")
  lookup(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"lookup",body,validStrictPrepare); }

  @Post("strict/settle") @HttpCode(200) @Header("Cache-Control","no-store")
  settle(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"settle",body,validStrictPrepare); }

  @Post("strict/drawer/read") @HttpCode(200) @Header("Cache-Control","no-store")
  drawerRead(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"drawer-read",body,validStrictDrawerRead); }

  private read(req:AuthenticatedRequest,op:Operation) {
    if (req.body!==undefined && !exact(req.body,[]))
      throw new ApiProblem("INVALID_REQUEST","Strict reads accept no arguments",400);
    return this.command(req,op,{});
  }
  private typed(req:AuthenticatedRequest,op:Operation,body:unknown,valid:(v:unknown)=>boolean) {
    if (!valid(body)) throw new ApiProblem("INVALID_REQUEST","Invalid strict evidence request",400);
    return this.command(req,op,body);
  }
  private async command(req:AuthenticatedRequest,op:Operation,data:unknown) {
    if (!strictCatalogDrawerReadEnabled || !strictCatalogDrawerReadActive() ||
        !(req.socket instanceof TLSSocket) || !req.socket.authorized)
      throw new ApiProblem("DISABLED","Strict C01 drawer read unavailable",404);
    const staff=req.staff, expiry=verifiedBearerExpiry(staff);
    if (!staff || typeof expiry!=="number" || !Number.isSafeInteger(expiry) || expiry<=0 || Date.now()/1000>=expiry)
      throw new ApiProblem("INVALID_SESSION","The staff session is invalid or expired",401);
    if (Object.keys(req.query).length!==0)
      throw new ApiProblem("INVALID_REQUEST","Strict requests accept no query arguments",400);
    try {
      const [row]=await this.db.guardedQuery(
        "SELECT public.strict_drawer_read_command($1,$2,$3,$4,$5,$6::bigint,$7,$8) AS result",
        [this.config.installationId,staff.host,staff.id,staff.sessionVersion,req.socket.getPeerCertificate().fingerprint256,expiry,op,data]);
      return row.result;
    } catch(error) {
      throw problemForDatabaseError(error) ?? new ApiProblem("UNAVAILABLE","Strict C01 drawer read unavailable",503);
    }
  }
}
