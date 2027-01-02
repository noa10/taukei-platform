import {Body, Controller, Get, Header, HttpCode, Inject, Post, Req} from "@nestjs/common";
import {ApiExcludeController} from "@nestjs/swagger";
import {TLSSocket} from "node:tls";
import {RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {verifiedBearerExpiry} from "./auth.service";
import {APP_CONFIG, AppConfig, strictCatalogPrepareActive, strictCatalogPrepareEnabled} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem, problemForDatabaseError} from "./errors";

const exact = (value: unknown, keys: string[]): value is Record<string, unknown> =>
  !!value && typeof value==="object" && !Array.isArray(value) &&
  Object.keys(value).length===keys.length && keys.every(k=>Object.hasOwn(value,k));
const id = (v:unknown) => typeof v==="string" && /^[a-zA-Z0-9_-]{1,100}$/.test(v);
const uuid = (v:unknown) => typeof v==="string" && /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(v);
const digest = (v:unknown) => typeof v==="string" && /^[a-f0-9]{64}$/.test(v);
const integer = (v:unknown,min:number,max=2147483647) => typeof v==="number" && Number.isSafeInteger(v) && v>=min && v<=max;
function scope(v:unknown):boolean {
  const identity = (x:unknown) => typeof x==="string" && x.length>0 && x.length<=256 && !/[\x00-\x1f\x7f]/.test(x);
  return exact(v,["installationId","outletId","staffId","sessionVersion","deviceFingerprint"]) &&
    identity(v.installationId) && identity(v.outletId) && identity(v.staffId) && integer(v.sessionVersion,1) &&
    typeof v.deviceFingerprint==="string" && /^(?:[A-F0-9]{2}:){31}[A-F0-9]{2}$/.test(v.deviceFingerprint);
}
export function validStrictOpening(v:unknown):boolean {
  return exact(v,["intentId","shiftId","openingSen","expectedScope"]) && uuid(v.intentId) &&
    id(v.shiftId) && integer(v.openingSen,0,99999999) && scope(v.expectedScope);
}
export function validStrictQuote(v:unknown):boolean {
  return exact(v,["requestId","shiftId","items","expectedScope"]) && uuid(v.requestId) && id(v.shiftId) &&
    scope(v.expectedScope) && Array.isArray(v.items) && v.items.length>=1 && v.items.length<=50 &&
    v.items.every(i=>exact(i,["productId","quantity","modifiers"]) && id(i.productId) &&
      integer(i.quantity,1,99) && Array.isArray(i.modifiers) && i.modifiers.length<=10 &&
      i.modifiers.every(id) && new Set(i.modifiers).size===i.modifiers.length);
}
export function validStrictPrepare(v:unknown):boolean {
  return exact(v,["intentId","requestId","shiftId","quoteFingerprint","totalSen","tenderedSen","changeSen","expectedScope"]) &&
    uuid(v.intentId) && uuid(v.requestId) && v.intentId!==v.requestId && id(v.shiftId) && digest(v.quoteFingerprint) &&
    integer(v.totalSen,1) && integer(v.tenderedSen,1) && integer(v.changeSen,0) &&
    (v.tenderedSen as number)-(v.totalSen as number)===v.changeSen && scope(v.expectedScope);
}
type Operation = "scope"|"catalog"|"opening-scope"|"opening"|"opening-lookup"|"opening-reconcile"|"quote"|"prepare"|"lookup";

// B1 issues only typed openings, frozen quotes and durable preparation.
// No operation authorizes collecting cash or posts a sale.
@ApiExcludeController()
@Controller("catalog")
@RequireAuth("bearer")
export class StrictCatalogPrepareController {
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
    if (!strictCatalogPrepareEnabled || !strictCatalogPrepareActive() ||
        !(req.socket instanceof TLSSocket) || !req.socket.authorized)
      throw new ApiProblem("DISABLED","Strict preparation unavailable",404);
    const staff=req.staff, expiry=verifiedBearerExpiry(staff);
    if (!staff || typeof expiry!=="number" || !Number.isSafeInteger(expiry) || expiry<=0 || Date.now()/1000>=expiry)
      throw new ApiProblem("INVALID_SESSION","The staff session is invalid or expired",401);
    if (Object.keys(req.query).length!==0)
      throw new ApiProblem("INVALID_REQUEST","Strict requests accept no query arguments",400);
    try {
      const [row]=await this.db.guardedQuery(
        "SELECT public.strict_prepare_command($1,$2,$3,$4,$5,$6::bigint,$7,$8) AS result",
        [this.config.installationId,staff.host,staff.id,staff.sessionVersion,req.socket.getPeerCertificate().fingerprint256,expiry,op,data]);
      return row.result;
    } catch(error) {
      throw problemForDatabaseError(error) ?? new ApiProblem("UNAVAILABLE","Strict preparation unavailable",503);
    }
  }
}
