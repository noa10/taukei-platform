import {Body, Controller, Get, Header, HttpCode, Inject, Post, Req} from "@nestjs/common";
import {ApiExcludeController} from "@nestjs/swagger";
import {TLSSocket} from "node:tls";
import {RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {verifiedBearerExpiry} from "./auth.service";
import {APP_CONFIG, AppConfig, strictCatalogDrawerWitnessActive, strictCatalogDrawerWitnessEnabled} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem, problemForDatabaseError} from "./errors";

import {validStrictDrawerCount} from "./strict-catalog-drawer-count.controller";
import {validStrictDrawerRead} from "./strict-catalog-drawer-read.controller";
import {validStrictOpening, validStrictPrepare} from "./strict-catalog-prepare.controller";

const exact = (value: unknown, keys: string[]): value is Record<string, unknown> =>
  !!value && typeof value==="object" && !Array.isArray(value) &&
  Object.keys(value).length===keys.length && keys.every(k=>Object.hasOwn(value,k));

type Operation = "scope"|"opening-lookup"|"lookup"|"drawer-read"|"drawer-count-lookup"|"drawer-witness"|"drawer-witness-lookup";

export function validStrictDrawerWitness(v:unknown):boolean {
  if (!exact(v,["witnessId","countId","shiftId","observedRevision","countProposalFingerprint","priorPermitSetDigest","expectedScope"]) ||
      typeof v.witnessId!=="string" || !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(v.witnessId) ||
      v.witnessId===v.countId || !validStrictDrawerCount({countId:v.countId,shiftId:v.shiftId,countedSen:0,observedRevision:v.observedRevision,expectedScope:v.expectedScope})) return false;
  const digest=(x:unknown)=>typeof x==="string" && /^[a-f0-9]{64}$/.test(x);
  return digest(v.countProposalFingerprint) && digest(v.priorPermitSetDigest);
}
@ApiExcludeController()
@Controller("catalog")
@RequireAuth("bearer")
export class StrictCatalogDrawerWitnessController {
  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig, private readonly db: DatabaseService) {}

  @Get("strict/scope") @Header("Cache-Control","no-store") scope(@Req() req:AuthenticatedRequest) { return this.read(req,"scope"); }
  @Post("opening/lookup") @HttpCode(200) @Header("Cache-Control","no-store")
  openingLookup(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"opening-lookup",body,validStrictOpening); }
  @Post("strict/lookup") @HttpCode(200) @Header("Cache-Control","no-store")
  lookup(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"lookup",body,validStrictPrepare); }
  @Post("strict/drawer/read") @HttpCode(200) @Header("Cache-Control","no-store")
  drawerRead(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"drawer-read",body,validStrictDrawerRead); }
  @Post("strict/drawer/count/lookup") @HttpCode(200) @Header("Cache-Control","no-store")
  drawerCountLookup(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"drawer-count-lookup",body,validStrictDrawerCount); }
  @Post("strict/drawer/witness") @HttpCode(200) @Header("Cache-Control","no-store")
  drawerWitness(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"drawer-witness",body,validStrictDrawerWitness); }
  @Post("strict/drawer/witness/lookup") @HttpCode(200) @Header("Cache-Control","no-store")
  drawerWitnessLookup(@Req() req:AuthenticatedRequest,@Body() body:unknown) { return this.typed(req,"drawer-witness-lookup",body,validStrictDrawerWitness); }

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
    if (!strictCatalogDrawerWitnessEnabled || !strictCatalogDrawerWitnessActive() ||
        !(req.socket instanceof TLSSocket) || !req.socket.authorized)
      throw new ApiProblem("DISABLED","Strict C03 drawer witness unavailable",404);
    const staff=req.staff, expiry=verifiedBearerExpiry(staff);
    if (!staff || typeof expiry!=="number" || !Number.isSafeInteger(expiry) || expiry<=0 || Date.now()/1000>=expiry)
      throw new ApiProblem("INVALID_SESSION","The staff session is invalid or expired",401);
    if (Object.keys(req.query).length!==0)
      throw new ApiProblem("INVALID_REQUEST","Strict requests accept no query arguments",400);
    try {
      const [row]=await this.db.guardedQuery(
        "SELECT public.strict_drawer_witness_command($1,$2,$3,$4,$5,$6::bigint,$7,$8) AS result",
        [this.config.installationId,staff.host,staff.id,staff.sessionVersion,req.socket.getPeerCertificate().fingerprint256,expiry,op,data]);
      return row.result;
    } catch(error) {
      throw problemForDatabaseError(error) ?? new ApiProblem("UNAVAILABLE","Strict C03 drawer witness unavailable",503);
    }
  }
}
