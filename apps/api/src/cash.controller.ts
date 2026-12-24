import { Body, Controller, Get, Header, Inject, Param, Post, Req } from "@nestjs/common";
import { ApiExcludeController } from "@nestjs/swagger";
import { RequireAuth } from "./auth.decorators";
import { AuthenticatedRequest } from "./auth.guard";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";
import { ApiProblem } from "./errors";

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
    const [row] = await this.db.query<{ok:boolean}>(
      "SELECT api_confirm_cash($1,$2,$3,$4,$5,$6,$7,$8,$9) AS ok",
      [...this.context(request), checkoutId, receiptId, reason.trim()]);
    if (!row?.ok) throw new ApiProblem("CASH_CONFLICT", "Keep payment on hold", 409);
    return { checkoutId, receiptId, decision: "confirmed_paid" };
  }
}
