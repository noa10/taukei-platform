import { Body, Controller, Header, Inject, Param, Post, Req } from "@nestjs/common";
import { ApiExcludeController } from "@nestjs/swagger";
import { RequireAuth } from "./auth.decorators";
import { AuthenticatedRequest } from "./auth.guard";
import { APP_CONFIG, AppConfig, syntheticShiftCloseEnabled } from "./config";
import { DatabaseService } from "./database.service";
import { ApiProblem } from "./errors";

@ApiExcludeController()
@Controller("synthetic/shifts")
@RequireAuth("bearer")
export class SyntheticShiftCloseController {
  constructor(@Inject(APP_CONFIG) private readonly config: AppConfig, private readonly db: DatabaseService) {}

  @Post(":shiftId/close")
  @Header("Cache-Control", "no-store")
  async close(@Req() request: AuthenticatedRequest, @Param("shiftId") shiftId: string, @Body() body: unknown) {
    if (!syntheticShiftCloseEnabled() || this.config.nodeEnv !== "test")
      throw new ApiProblem("DISABLED", "Synthetic shift close is unavailable", 404);
    if (!/^[a-zA-Z0-9_-]{1,100}$/.test(shiftId) || !body || typeof body !== "object" || Array.isArray(body))
      throw new ApiProblem("VALIDATION_ERROR", "Invalid shift count", 400);
    const input = body as Record<string, unknown>;
    if (Object.keys(input).sort().join(",") !== "countedSen,eventId" ||
        typeof input.eventId !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(input.eventId) ||
        typeof input.countedSen !== "number" || !Number.isInteger(input.countedSen) || input.countedSen < 0 || input.countedSen > 2147483647)
      throw new ApiProblem("VALIDATION_ERROR", "Invalid shift count", 400);
    const s = request.staff!;
    const [row] = await this.db.guardedQuery<{ result: object | null }>(
      "SELECT public.synthetic_shift_close($1,$2,$3,$4,$5,$6,$7,$8,$9) AS result",
      [s.installationId,s.host,s.id,s.sessionVersion,s.sessionHash,this.config.testClockIso ?? new Date().toISOString(),shiftId,input.eventId,input.countedSen]);
    if (!row?.result) throw new ApiProblem("SHIFT_CLOSE_CONFLICT", "Shift cannot be closed", 409);
    return row.result;
  }
}
