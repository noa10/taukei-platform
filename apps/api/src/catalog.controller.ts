import {Body, Controller, Get, Header, HttpCode, Inject, Post, Req} from "@nestjs/common";
import {createHash} from "node:crypto";
import {TLSSocket} from "node:tls";
import {ApiExcludeController} from "@nestjs/swagger";
import {RequireAuth} from "./auth.decorators";
import {AuthenticatedRequest} from "./auth.guard";
import {APP_CONFIG, staffCatalogEnabled, practiceCashEnabled, openingEvidenceEnabled, openingEvidenceActive, AppConfig} from "./config";
import {DatabaseService} from "./database.service";
import {ApiProblem, problemForDatabaseError} from "./errors";

function exact(value: unknown, keys: string[]): value is Record<string, unknown> {
  return !!value && typeof value === "object" && !Array.isArray(value) &&
    Object.keys(value).length === keys.length && keys.every(key => Object.hasOwn(value,key));
}
const id = (v: unknown) => typeof v === "string" && /^[a-zA-Z0-9_-]{1,100}$/.test(v);
const requestId = (v:unknown) => typeof v === "string" && /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(v);
function validOpeningScope(scope: unknown): boolean {
  const identity = (v: unknown) => typeof v === "string" && v.length > 0 &&
    v.length <= 256 && !/[\x00-\x1f\x7f]/.test(v);
  return exact(scope,["installationId","outletId","staffId","sessionVersion","deviceFingerprint"]) &&
    identity(scope.installationId) && identity(scope.outletId) && identity(scope.staffId) &&
    typeof scope.sessionVersion === "number" && Number.isInteger(scope.sessionVersion) &&
    scope.sessionVersion > 0 && scope.sessionVersion <= 2147483647 &&
    typeof scope.deviceFingerprint === "string" && scope.deviceFingerprint.length === 95 &&
    /^[0-9A-F]{2}(?::[0-9A-F]{2}){31}$/.test(scope.deviceFingerprint);
}
function validOpening(data: unknown): data is Record<string, unknown> {
  return exact(data,["intentId","shiftId","openingSen","expectedScope"]) && requestId(data.intentId) &&
    id(data.shiftId) && typeof data.openingSen==="number" && Number.isInteger(data.openingSen) &&
    data.openingSen >= 0 && data.openingSen <= 99999999 && validOpeningScope(data.expectedScope);
}
export function validCart(data: unknown): boolean {
  return exact(data,["requestId","shiftId","items"]) && id(data.shiftId) &&
    requestId(data.requestId) &&
    Array.isArray(data.items) && data.items.length > 0 && data.items.length <= 50 &&
    data.items.every(i => exact(i,["productId","quantity","modifiers"]) && id(i.productId) &&
      typeof i.quantity === "number" && Number.isInteger(i.quantity) && i.quantity >= 1 && i.quantity <= 99 &&
      Array.isArray(i.modifiers) && i.modifiers.length <= 10 && i.modifiers.every(id) &&
      new Set(i.modifiers).size === i.modifiers.length);
}

@ApiExcludeController()
@Controller("catalog")
@RequireAuth("bearer")
export class CatalogController {
  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig, private readonly db: DatabaseService) {}

  @Get()
  @Header("Cache-Control","no-store")
  read(@Req() req: AuthenticatedRequest) {
    return this.command(req,"catalog",{});
  }

  @Get("prices")
  @Header("Cache-Control","no-store")
  prices(@Req() req: AuthenticatedRequest) {
    return this.command(req,"prices",{});
  }

  @Get("opening/scope")
  @Header("Cache-Control","no-store")
  openingScope(@Req() req: AuthenticatedRequest) {
    return this.command(req,"opening-scope",{});
  }

  @Post("menu")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  menu(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    const common=["productId","available","category"];
    const create=!!body && typeof body==="object" && Object.hasOwn(body,"name");
    const label=(v:unknown,max:number)=>typeof v==="string" && !!v.trim() &&
      v.length<=max && !/[\x00-\x1f\x7f]/.test(v);
    const positive=(v:unknown)=>typeof v==="number" && Number.isInteger(v) && v>0 && v<=2147483647;
    if (!exact(body,create?[...common,"name","priceSen"]:[...common,"revision"]) || !id(body.productId) ||
        typeof body.available!=="boolean" || !label(body.category,48) ||
        (create ? !label(body.name,80)||!positive(body.priceSen) : !positive(body.revision)))
      throw new ApiProblem("INVALID_ITEM","Invalid product",400);
    return this.command(req,create?"create":"publish",body);
  }

  @Post("price")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  price(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    const sen=(n:unknown)=>typeof n==="number" && Number.isInteger(n) && n>=0 && n<=2147483647;
    if (!exact(body,["productId","modifierId","expectedSen","priceSen"]) || !id(body.productId) ||
        !(body.modifierId===null || id(body.modifierId)) || !sen(body.expectedSen) || !sen(body.priceSen))
      throw new ApiProblem("INVALID_ITEM","Invalid price",400);
    return this.command(req,"price",body);
  }

  @Post("enroll")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  enroll(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["challenge"]) || typeof body.challenge !== "string" || !/^[a-f0-9]{64}$/.test(body.challenge))
      throw new ApiProblem("INVALID_REQUEST","Invalid enrollment",400);
    return this.command(req,"enroll",{digest:createHash("sha256").update(body.challenge).digest("hex")});
  }

  @Post("quote")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  quote(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!validCart(body)) throw new ApiProblem("INVALID_CART","Invalid cart",400);
    return this.command(req,"quote",body);
  }

  @Post("recover")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  recover(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["requestId","shiftId"]) || !requestId(body.requestId) || !id(body.shiftId))
      throw new ApiProblem("INVALID_REQUEST","Invalid recovery request",400);
    return this.command(req,"recover",body);
  }

  @Post("open")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  open(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["shiftId","openingSen"]) || !id(body.shiftId) ||
        typeof body.openingSen !== "number" || !Number.isInteger(body.openingSen) ||
        body.openingSen < 0 || body.openingSen > 99999999)
      throw new ApiProblem("INVALID_REQUEST","Invalid opening float",400);
    return this.command(req,"open",body);
  }

  @Post("opening")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  opening(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!validOpening(body)) throw new ApiProblem("INVALID_REQUEST","Invalid opening intent",400);
    return this.command(req,"opening",body);
  }

  @Post("opening/lookup")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  openingLookup(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!validOpening(body)) throw new ApiProblem("INVALID_REQUEST","Invalid opening intent",400);
    return this.command(req,"opening-lookup",body);
  }

  @Post("opening/reconcile")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  openingReconcile(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!validOpening(body)) throw new ApiProblem("INVALID_REQUEST","Invalid opening intent",400);
    return this.command(req,"opening-reconcile",body);
  }

  @Post("practice")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  practice(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["requestId","shiftId","tenderedSen"]) || !requestId(body.requestId) ||
        !id(body.shiftId) || typeof body.tenderedSen !== "number" || !Number.isInteger(body.tenderedSen) ||
        body.tenderedSen < 1 || body.tenderedSen > 2147483647)
      throw new ApiProblem("INVALID_REQUEST","Invalid practice tender",400);
    return this.command(req,"practice",body);
  }

  @Post("receipt")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  receipt(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["requestId","shiftId"]) || !requestId(body.requestId) || !id(body.shiftId))
      throw new ApiProblem("INVALID_REQUEST","Invalid receipt request",400);
    return this.command(req,"receipt",body);
  }

  @Post("reconcile")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  reconcile(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["requestId","shiftId"]) || !requestId(body.requestId) || !id(body.shiftId))
      throw new ApiProblem("INVALID_REQUEST","Invalid reconciliation request",400);
    return this.command(req,"reconcile",body);
  }

  @Post("dispatch")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  dispatch(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["requestId","shiftId","receiptId"]) || !requestId(body.requestId) ||
        !requestId(body.receiptId) || !id(body.shiftId))
      throw new ApiProblem("INVALID_REQUEST","Invalid dispatch request",400);
    return this.command(req,"dispatch",body);
  }

  @Post("consume")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  consume(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["requestId","shiftId","kind","target","attempt","orderNumber"]) ||
        !requestId(body.requestId) || !id(body.shiftId) || !requestId(body.attempt) ||
        !requestId(body.target) || (body.kind!=="receipt" && body.kind!=="kitchen") ||
        typeof body.orderNumber!=="string" || !/^[1-9][0-9]{0,18}$/.test(body.orderNumber))
      throw new ApiProblem("INVALID_REQUEST","Invalid printer attempt",400);
    return this.command(req,"consume",body);
  }

  @Post("inspection")
  @HttpCode(200)
  @Header("Cache-Control","no-store")
  inspection(@Req() req: AuthenticatedRequest,@Body() body: unknown) {
    if (!exact(body,["requestId","shiftId","kind","target","observed","attempt","orderNumber"]) ||
        !requestId(body.requestId) || !id(body.shiftId) || typeof body.orderNumber!=="string" || !/^[1-9][0-9]{0,18}$/.test(body.orderNumber) ||
        !requestId(body.attempt) || !requestId(body.target) ||
        (body.kind!=="receipt" && body.kind!=="kitchen") ||
        typeof body.observed!=="string" ||
        !["complete","missing","partial","duplicate","uncertain"].includes(body.observed))
      throw new ApiProblem("INVALID_REQUEST","Invalid paper inspection",400);
    return this.command(req,"inspection",body);
  }

  private async command(req: AuthenticatedRequest, op: string, data: unknown) {
    if (!staffCatalogEnabled || !(req.socket instanceof TLSSocket) || !req.socket.authorized)
      throw new ApiProblem("DISABLED","Catalog unavailable",404);
    if (["prices","price","create","publish"].includes(op) && process.env.TAUKEI_OWNER_PRICES!=="enabled")
      throw new ApiProblem("DISABLED","Price editor unavailable",404);
    const opening = op==="opening" || op==="opening-lookup" || op==="opening-reconcile" || op==="opening-scope";
    const practice = op==="open" || opening || op==="practice" || op==="receipt" || op==="reconcile" || op==="dispatch" || op==="inspection" || op==="consume";
    if (practice && !practiceCashEnabled)
      throw new ApiProblem("DISABLED","Practice unavailable",404);
    if (opening && !(openingEvidenceEnabled && openingEvidenceActive()))
      throw new ApiProblem("DISABLED","Opening evidence unavailable",404);
    const staff=req.staff!;
    const pin=req.socket.getPeerCertificate().fingerprint256;
    try {
      const [row]=await this.db.guardedQuery(practice ?
        "SELECT public.practice_cash($1,$2,$3,$4,$5,$6,$7) AS result" :
        "SELECT public.station_command($1,$2,$3,$4,$5,$6,$7) AS result",
        [this.config.installationId,staff.host,staff.id,staff.sessionVersion,pin,op,data]);
      return row.result;
    } catch(error) {
      throw problemForDatabaseError(error) ?? new ApiProblem("UNAVAILABLE","Catalog unavailable",503);
    }
  }
}
