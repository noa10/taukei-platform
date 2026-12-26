import { Body, Headers, Controller, Get, Header, Inject, Param, Post, Req } from "@nestjs/common";
import { ApiExcludeController } from "@nestjs/swagger";
import { RequireAuth } from "./auth.decorators";
import { AuthenticatedRequest } from "./auth.guard";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";
import { ApiProblem } from "./errors";

import { CreateSaleDto } from "./sales.dto";
import { saleFingerprint } from "./sales.service";

@ApiExcludeController()
@Controller("cash")
@RequireAuth("bearer")
export class CashController {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly db: DatabaseService,
  ) {}

  private context(request: AuthenticatedRequest) {
    const s = request.staff!;
    return [s.installationId, s.host, s.id, s.sessionVersion, s.sessionHash,
      this.config.testClockIso ?? new Date().toISOString()];
  }

  @Get("shift/:shiftId")
  @Header("Cache-Control", "no-store")
  async shift(@Req() request: AuthenticatedRequest, @Param("shiftId") shiftId: string) {
    const [row] = await this.db.query<{ok:boolean}>(
      "SELECT api_cash_shift($1,$2,$3,$4,$5,$6,$7) AS ok", [...this.context(request), shiftId]);
    if (!row?.ok) throw new ApiProblem("SHIFT_UNAVAILABLE", "Open cashier shift required", 403);
    const { id: staffId, role, merchantId, outletId, installationId } = request.staff!;
    return { staffId, role, merchantId, outletId, installationId, shiftId };
  }

  private async intent(req: AuthenticatedRequest, action: string, id: string, key?: string,
    sale?: CreateSaleDto, revision?: string, reason?: string) {
    if (!/^[A-Za-z0-9_-]{1,128}$/.test(id) || (key && (key.length < 16 || key.length > 200))) {
      throw new ApiProblem("VALIDATION_ERROR", "Invalid checkout or key", 400);
    }
    const [row] = await this.db.guardedQuery<{result:object}>(
      "SELECT api_cash_intent($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) AS result",
      [...this.context(req), action, id, sale?.shiftId, key,
        sale && saleFingerprint(req.staff!.id, sale), sale?.payment.tenderedSen, revision, reason]);
    if (!row?.result) throw new ApiProblem("CASH_CONFLICT", "Keep checkout on hold", 409);
    return row.result;
  }

  @Post("intents")
  @Header("Cache-Control", "no-store")
  prepare(@Req() req: AuthenticatedRequest, @Headers("idempotency-key") key: string,
    @Body() sale: CreateSaleDto) {
    if (!key) throw new ApiProblem("INVALID_IDEMPOTENCY_KEY", "Key required", 400);
    // The register quote and settlement contract cover this one basket.
    const item = sale.items[0];
    if (sale.items.length !== 1 || item.productId !== "nasi-lemak-ayam" ||
        item.quantity !== 1 || item.modifierIds?.length !== 1 ||
        item.modifierIds[0] !== "extra-ayam" || sale.payment.tenderedSen < 1500) {
      throw new ApiProblem("CASH_CONFLICT", "Unsupported register basket or tender", 409);
    }
    return this.intent(req, "prepare", sale.checkoutId, key, sale);
  }

  @Get("intents/:id")
  @Header("Cache-Control", "no-store")
  inspect(@Req() req: AuthenticatedRequest, @Param("id") id: string,
    @Headers("idempotency-key") key?: string) {
    return this.intent(req, "inspect", id, key);
  }

  @Post("intents/:id/release")
  @Header("Cache-Control", "no-store")
  release(@Req() req: AuthenticatedRequest, @Param("id") id: string,
    @Body() body: Record<string, unknown>) {
    if (!["manager","owner"].includes(req.staff!.role))
      throw new ApiProblem("ROLE_FORBIDDEN", "Manager required", 403);
    const {revision, reason, cashCollected, installationId} = body ?? {};
    if (cashCollected !== false || installationId !== req.staff!.installationId ||
        typeof revision !== "string" || revision.length !== 36 ||
        typeof reason !== "string" || reason.trim().length < 8 || reason.length > 240 || reason.includes("\0"))
      throw new ApiProblem("VALIDATION_ERROR", "Verify site, revision and no cash collected", 400);
    return this.intent(req, "release", id, undefined, undefined, revision, reason.trim());
  }

  @Get("reviews/:id")
  @Header("Cache-Control", "no-store")
  async review(@Req() req: AuthenticatedRequest, @Param("id") id: string) {
    if (!["manager","owner"].includes(req.staff!.role))
      throw new ApiProblem("ROLE_FORBIDDEN", "Manager required", 403);
    const [row] = await this.db.query<{result:object | null}>(
      "SELECT api_paid_review($1,$2,$3,$4,$5,$6,$7) AS result", [...this.context(req), id]);
    return { review: row.result };
  }

  @Post("confirm")
  @Header("Cache-Control", "no-store")
  async confirm(@Req() request: AuthenticatedRequest, @Body() input: Record<string, unknown>) {
    const {role} = request.staff!;
    if (role !== "manager" && role !== "owner") {
      throw new ApiProblem("ROLE_FORBIDDEN", "Manager required", 403);
    }
    const {checkoutId, receiptId, reason} = input ?? {};
    if (typeof checkoutId !== "string" || !checkoutId || checkoutId.length > 128 ||
        typeof receiptId !== "string" || !receiptId || receiptId.length > 128 ||
        typeof reason !== "string" || reason.trim().length < 8 || reason.length > 240 || reason.includes("\0")) {
      throw new ApiProblem("VALIDATION_ERROR", "Provide checkout, receipt and reason", 400);
    }
    const [row] = await this.db.guardedQuery<{ok:boolean}>(
      "SELECT api_confirm_cash($1,$2,$3,$4,$5,$6,$7,$8,$9) AS ok",
      [...this.context(request), checkoutId, receiptId, reason.trim()]);
    if (!row?.ok) throw new ApiProblem("CASH_CONFLICT", "Keep payment on hold", 409);
    return { checkoutId, receiptId, decision: "confirmed_paid" };
  }

  private async drawer(req: AuthenticatedRequest, id: string, action: string,
    event?: string, amount?: number, reason?: string, observed?: string) {
    if (process.env.NODE_ENV === "production" || process.env.TAUKEI_STRICT !== "required" || process.env.TAUKEI_DRAWER !== "synthetic" || !process.env.TAUKEI_MTLS_PINS)
      throw new ApiProblem("DRAWER_DISABLED", "Drawer rehearsal disabled", 404);
    if (!["manager","owner"].includes(req.staff!.role))
      throw new ApiProblem("ROLE_FORBIDDEN", "Manager required", 403);
    const [row] = await this.db.guardedQuery<{result:object | null}>(
      "SELECT api_drawer($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12) AS result",
      [...this.context(req), id, action, event, amount, reason, observed]);
    if (!row?.result) throw new ApiProblem("DRAWER_CONFLICT", "Check drawer and pending sales", 409);
    return row.result;
  }

  @Get("drawer/:id/report.csv")
  @Header("Cache-Control", "no-store")
  @Header("Content-Type", "text/csv; charset=utf-8")
  @Header("Content-Disposition", "attachment; filename=drawer.csv")
  async drawerReport(@Req() req: AuthenticatedRequest, @Param("id") id: string) {
    const snapshot = await this.drawer(req,id,"read") as Record<string,unknown>;
    const fields = ["openingSen","webSen","counterSen","cashSalesSen","movementSen",
      "expectedSen","countedSen","varianceSen"];
    if (!["balanced","hold","resolved"].includes(String(snapshot.state)) ||
        fields.some(key => !Number.isSafeInteger(snapshot[key])))
      throw new ApiProblem("DRAWER_INCOMPLETE","Completed channel count required",409);
    return [...fields,"state"].join(",") + "\r\n" +
      [...fields.map(key => snapshot[key]),snapshot.state].join(",") + "\r\n";
  }

  @Get("drawer/:id")
  @Header("Cache-Control", "no-store")
  readDrawer(@Req() req: AuthenticatedRequest, @Param("id") id: string) {
    return this.drawer(req,id,"read");
  }

  @Post("drawer/:id")
  @Header("Cache-Control", "no-store")
  recordDrawer(@Req() req: AuthenticatedRequest, @Param("id") id: string,
    @Body() input: Record<string, unknown>) {
    const {installationId, kind, eventId, amountSen, reason, observed} = input ?? {};
    if (typeof observed !== "string" || !/^[0-9]{1,19}:[0-9]{1,19}$/.test(observed) || installationId !== req.staff!.installationId || (kind !== "movement" && kind !== "count" && kind !== "propose" && kind !== "witness" && kind !== "retire") ||
        typeof eventId !== "string" || !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(eventId) ||
        typeof amountSen !== "number" || !Number.isInteger(amountSen) || Math.abs(amountSen)>2147483647 ||
        typeof reason !== "string" || reason.includes("\0") || reason.trim().length<8 || reason.length>240)
      throw new ApiProblem("VALIDATION_ERROR", "Invalid drawer event", 400);
    return this.drawer(req,id,kind,eventId,amountSen,reason.trim(),observed);
  }
}
