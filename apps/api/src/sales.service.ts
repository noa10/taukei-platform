import { createHash } from "node:crypto";
import { Inject, Injectable } from "@nestjs/common";
import {
  CreateSaleRequest,
  SaleResponse,
} from "@taukei/contracts";
import { APP_CONFIG, AppConfig } from "./config";
import { DatabaseService } from "./database.service";
import { AuthedStaff } from "./auth.service";
import { ApiProblem } from "./errors";

export function saleFingerprint(staffId: string, request: CreateSaleRequest): string {
  const canonical = {
    staffId,
    checkoutId: request.checkoutId,
    shiftId: request.shiftId,
    items: request.items.map((item) => ({
      productId: item.productId,
      quantity: item.quantity,
      modifierIds: [...(item.modifierIds ?? [])].sort(),
    })),
    payment: {
      method: request.payment.method,
      tenderedSen: request.payment.tenderedSen,
    },
  };
  return createHash("sha256").update(JSON.stringify(canonical), "utf8").digest("hex");
}

@Injectable()
export class SalesService {
  constructor(
    @Inject(APP_CONFIG) private readonly config: AppConfig,
    private readonly database: DatabaseService,
  ) {}

  now(): Date {
    return this.config.testClockIso ? new Date(this.config.testClockIso) : new Date();
  }

  async createSale(
    staff: AuthedStaff,
    request: CreateSaleRequest,
    idempotencyKey: string,
  ): Promise<SaleResponse> {
    const rows = await this.database.guardedQuery<{ sale: SaleResponse }>(
      `SELECT api_create_sale_scoped(
        $1::text, $2::text, $3::text, $4::integer, $5::text,
        $6::text, $7::text, $8::text, $9::text, $10::jsonb,
        $11::text, $12::integer, $13::timestamptz
      ) AS sale`,
      [
        staff.installationId,
        staff.host,
        staff.id,
        staff.sessionVersion,
        staff.sessionHash,
        request.checkoutId,
        request.shiftId,
        idempotencyKey,
        saleFingerprint(staff.id, request),
        JSON.stringify(request.items),
        request.payment.method,
        request.payment.tenderedSen,
        this.now().toISOString(),
      ],
    );
    if (!rows[0]?.sale) {
      throw new ApiProblem("SALE_NOT_COMMITTED", "The sale transaction returned no result", 500);
    }
    return rows[0].sale;
  }

  async getCheckout(staff: AuthedStaff, checkoutId: string): Promise<SaleResponse> {
    const rows = await this.database.query<{ sale: SaleResponse }>(
      `SELECT api_get_checkout_scoped(
        $1::text, $2::text, $3::text, $4::text, $5::integer, $6::text, $7::timestamptz
      ) AS sale`,
      [
        staff.installationId,
        staff.host,
        checkoutId,
        staff.id,
        staff.sessionVersion,
        staff.sessionHash,
        this.now().toISOString(),
      ],
    );
    if (!rows[0]?.sale) {
      throw new ApiProblem("CHECKOUT_NOT_FOUND", "No committed checkout exists for this caller", 404);
    }
    return rows[0].sale;
  }
}
