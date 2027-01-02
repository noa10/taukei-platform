import {
  Body,
  Controller,
  Get,
  Header,
  Headers,
  HttpCode,
  Param,
  Post,
  Req,
} from "@nestjs/common";
import {
  ApiBadRequestResponse,
  ApiBearerAuth,
  ApiBody,
  ApiConflictResponse,
  ApiCreatedResponse,
  ApiForbiddenResponse,
  ApiHeader,
  ApiInternalServerErrorResponse,
  ApiNotFoundResponse,
  ApiOkResponse,
  ApiOperation,
  ApiParam,
  ApiTags,
  ApiUnauthorizedResponse,
  ApiUnprocessableEntityResponse,
} from "@nestjs/swagger";
import { SaleResponse } from "@taukei/contracts";
import { RequireAuth } from "./auth.decorators";
import { AuthenticatedRequest } from "./auth.guard";
import { ApiErrorDto, ApiProblem } from "./errors";
import { CreateSaleDto, SaleResponseDto } from "./sales.dto";
import { SalesService } from "./sales.service";

const SALE_RESPONSE_EXAMPLE: SaleResponse = {
  saleId: "00000000-0000-4000-8000-000000000001",
  receiptId: "00000000-0000-4000-8000-000000000002",
  orderId: "00000000-0000-4000-8000-000000000003",
  orderNumber: "1",
  businessDate: "2026-12-19",
  totalSen: 1500,
  tenderedSen: 2000,
  changeSen: 500,
  status: "paid",
  lines: [
    {
      lineNumber: 1,
      productId: "nasi-lemak-ayam",
      name: "Nasi Lemak Ayam",
      quantity: 1,
      unitPriceSen: 1500,
      modifiers: [{ id: "extra-ayam", name: "Extra Ayam", priceSen: 300 }],
      lineTotalSen: 1500,
    },
  ],
};

@ApiTags("sales")
@ApiBearerAuth("staffSession")
@Controller()
export class ReceiptCheckoutController {
  constructor(private readonly sales: SalesService) {}

  @Get("checkouts/:checkoutId")
  @RequireAuth("either")
  @Header("Cache-Control", "no-store")
  async getCheckout(
    @Req() request: AuthenticatedRequest,
    @Param("checkoutId") checkoutId: string,
  ): Promise<SaleResponse> {
    return this.sales.getCheckout(request.staff!, checkoutId);
  }
}

@ApiTags("sales")
@ApiBearerAuth("staffSession")
@ApiUnauthorizedResponse({ type: ApiErrorDto, description: "Invalid, expired or revoked staff session" })
@ApiForbiddenResponse({ type: ApiErrorDto, description: "Staff assignment unavailable or forbidden" })
@ApiInternalServerErrorResponse({ type: ApiErrorDto, description: "Internal server error" })
@Controller()
export class SalesController {
  constructor(private readonly sales: SalesService) {}

  @Post("sales")
  @RequireAuth("either")
  @HttpCode(201)
  @ApiOperation({
    summary: "Commit one cash sale",
    description:
      "Prices items from the current installation menu, atomically commits the sale and notification intent, and replays the original response for the same idempotency key and payload.",
  })
  @ApiHeader({
    name: "Idempotency-Key",
    required: true,
    description: "16–200 character request key chosen before transmission",
    schema: { type: "string", minLength: 16, maxLength: 200, example: "550e8400-e29b-41d4-a716-446655440000" },
  })
  @ApiBody({ type: CreateSaleDto })
  @ApiCreatedResponse({ description: "Sale committed or original result replayed", type: SaleResponseDto })
  @ApiBadRequestResponse({ type: ApiErrorDto, description: "Invalid idempotency key or request" })
  @ApiConflictResponse({ type: ApiErrorDto, description: "Same request key with altered payload or already-paid checkout" })
  @ApiUnprocessableEntityResponse({ type: ApiErrorDto, description: "Unavailable menu item, modifier, shift or insufficient cash" })
  async createSale(
    @Req() request: AuthenticatedRequest,
    @Headers("idempotency-key") idempotencyKey: string | undefined,
    @Body() body: CreateSaleDto,
  ): Promise<SaleResponse> {
    if (!idempotencyKey || idempotencyKey.length < 16 || idempotencyKey.length > 200) {
      throw new ApiProblem(
        "INVALID_IDEMPOTENCY_KEY",
        "Idempotency-Key must contain 16 to 200 characters",
        400,
      );
    }
    return this.sales.createSale(request.staff!, body, idempotencyKey);
  }

  @Get("checkouts/:checkoutId")
  @RequireAuth("either")
  @Header("Cache-Control", "no-store")
  @ApiOperation({ summary: "Resolve a committed or uncertain checkout" })
  @ApiParam({ name: "checkoutId", schema: { type: "string", example: "checkout-synthetic-001" } })
  @ApiOkResponse({ description: "Original sale result", type: SaleResponseDto })
  @ApiNotFoundResponse({ type: ApiErrorDto, description: "Checkout does not exist or the caller is not authorized to read it" })
  async getCheckout(
    @Req() request: AuthenticatedRequest,
    @Param("checkoutId") checkoutId: string,
  ): Promise<SaleResponse> {
    return this.sales.getCheckout(request.staff!, checkoutId);
  }
}
