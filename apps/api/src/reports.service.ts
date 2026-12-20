import { Inject, Injectable } from "@nestjs/common";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";
import { AuthedStaff } from "./auth.service";
import { ApiProblem } from "./errors";

export interface SalesExportRow {
  order_id: string;
  receipt_id: string;
  order_number: string;
  business_date: string;
  payment_method: string;
  total_sen: number;
  tendered_sen: number;
  change_sen: number;
  status: string;
  paid_at: string;
  cashier_id: string;
}

const CSV_HEADER = [
  "order_id",
  "receipt_id",
  "order_number",
  "business_date",
  "payment_method",
  "total_sen",
  "tendered_sen",
  "change_sen",
  "status",
  "paid_at",
  "cashier_id",
];

function csvCell(value: string | number): string {
  let text = String(value);
  if (/^[=+\-@\t\r]/.test(text)) text = `'${text}`;
  if (/[",\r\n]/.test(text)) text = `"${text.replaceAll('"', '""')}"`;
  return text;
}

export function salesCsv(rows: SalesExportRow[]): string {
  const lines = [CSV_HEADER.join(",")];
  for (const row of rows) {
    lines.push(
      [
        row.order_id,
        row.receipt_id,
        row.order_number,
        row.business_date,
        row.payment_method,
        row.total_sen,
        row.tendered_sen,
        row.change_sen,
        row.status,
        row.paid_at,
        row.cashier_id,
      ]
        .map(csvCell)
        .join(","),
    );
  }
  return `${lines.join("\n")}\n`;
}

@Injectable()
export class ReportsService {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly database: DatabaseService,
  ) {}

  async sales(staff: AuthedStaff, businessDate?: string): Promise<SalesExportRow[]> {
    if (staff.role !== "manager" && staff.role !== "owner") {
      throw new ApiProblem("ROLE_FORBIDDEN", "Manager or owner role is required", 403);
    }
    const now = this.config.testClockIso ? new Date(this.config.testClockIso) : new Date();
    return this.database.query<SalesExportRow>(
      `SELECT * FROM api_export_sales(
        $1::text, $2::text, $3::text, $4::integer, $5::text, $6::timestamptz
      ) WHERE $7::text IS NULL OR business_date = $7::text`,
      [
        staff.installationId,
        staff.host,
        staff.id,
        staff.sessionVersion,
        staff.sessionHash,
        now.toISOString(),
        businessDate ?? null,
      ],
    );
  }
}
