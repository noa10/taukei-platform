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
import { ApiErrorDto, ApiProblem } from "./errors";
import { ReportsService, salesCsv } from "./reports.service";

function parseDay(value: unknown): string {
  if (typeof value === "string" && /^(?!0000)\d{4}-\d{2}-\d{2}$/.test(value)) {
    const date = new Date(value + "T00:00:00Z");
    if (Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === value) {
      return value;
    }
  }
  throw new ApiProblem("INVALID_BUSINESS_DATE", "Expected a valid YYYY-MM-DD businessDate", 400);
}

@ApiExcludeController()
@ApiTags("reports")
@Controller("reports")
export class ReportsController {
  constructor(private readonly reports: ReportsService) {}

  @Get("sales")
  @RequireAuth("either")
  async dailySales(@Req() request: AuthenticatedRequest, @Res() response: Response): Promise<void> {
    const businessDate = parseDay(request.query.businessDate);
    const rows = await this.reports.sales(request.staff!, businessDate);
    response.setHeader("Cache-Control", "no-store");
    response.json({
      businessDate,
      saleCount: rows.length,
      transactions: request.query.include === "transactions" ? rows.map(row => ({
        receiptId: row.receipt_id,
        orderNumber: row.order_number,
        cashierId: row.cashier_id,
        paidAt: row.paid_at,
        totalSen: row.total_sen,
        tenderedSen: row.tendered_sen,
        changeSen: row.change_sen,
      })).reverse() : undefined,
      totalSen: rows.reduce((sum, row) => sum + row.total_sen, 0),
      tenderedSen: rows.reduce((sum, row) => sum + row.tendered_sen, 0),
      changeSen: rows.reduce((sum, row) => sum + row.change_sen, 0),
    });
  }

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
    const day = request.query.businessDate;
    const businessDate = day === undefined ? undefined : parseDay(day);
    const csv = salesCsv(await this.reports.sales(request.staff!, businessDate));
    const date = businessDate ?? new Date().toISOString().slice(0, 10);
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
