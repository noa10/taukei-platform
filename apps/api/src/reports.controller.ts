import { Controller, Get, Req, Res } from "@nestjs/common";
import {
  ApiExcludeController,
  ApiForbiddenResponse,
  ApiOkResponse,
  ApiOperation,
  ApiTags,
  ApiUnauthorizedResponse,
} from "@nestjs/swagger";
import { Response } from "express";
import { RequireAuth } from "./auth.decorators";
import { AuthenticatedRequest } from "./auth.guard";
import { ApiErrorDto } from "./errors";
import { ReportsService } from "./reports.service";

@ApiExcludeController()
@ApiTags("reports")
@Controller("reports")
export class ReportsController {
  constructor(private readonly reports: ReportsService) {}

  @Get("sales.csv")
  @RequireAuth("either")
  @ApiOperation({
    summary: "Export outlet sales as CSV",
    description: "Manager and owner only. Rows are restricted to the authenticated installation outlet.",
  })
  @ApiOkResponse({ description: "CSV attachment", schema: { type: "string", format: "binary" } })
  @ApiForbiddenResponse({ type: ApiErrorDto })
  @ApiUnauthorizedResponse({ type: ApiErrorDto })
  async exportSales(
    @Req() request: AuthenticatedRequest,
    @Res() response: Response,
  ): Promise<void> {
    const csv = await this.reports.exportSales(request.staff!);
    const date = new Date().toISOString().slice(0, 10);
    response.setHeader("Content-Type", "text/csv; charset=utf-8");
    response.setHeader(
      "Content-Disposition",
      `attachment; filename="sales-${request.staff!.installationId}-${date}.csv"`,
    );
    response.setHeader("Cache-Control", "no-store");
    response.setHeader("Pragma", "no-cache");
    response.send(csv);
  }
}
