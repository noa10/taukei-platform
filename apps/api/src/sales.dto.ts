import { ApiProperty, ApiPropertyOptional } from "@nestjs/swagger";
import { Type } from "class-transformer";
import {
  ArrayMaxSize,
  ArrayMinSize,
  IsArray,
  IsDefined,
  IsObject,
  Matches,
  IsIn,
  IsInt,
  IsString,
  Length,
  Max,
  Min,
  ValidateIf,
  ValidateNested,
} from "class-validator";

export class SaleItemDto {
  @ApiProperty({ example: "nasi-lemak-ayam" })
  @IsString()
  @Length(1, 100)
  productId: string;

  @ApiProperty({ type: "integer", example: 1, minimum: 1, maximum: 99 })
  @IsInt()
  @Min(1)
  @Max(99)
  quantity: number;

  @ApiPropertyOptional({ example: ["extra-ayam"], type: [String] })
  @ValidateIf((item: SaleItemDto) => item.modifierIds !== undefined)
  @IsArray()
  @ArrayMaxSize(25)
  @IsString({ each: true })
  @Length(1, 100, { each: true })
  modifierIds?: string[];
}

export class CashPaymentDto {
  @ApiProperty({ enum: ["cash"], example: "cash" })
  @IsIn(["cash"])
  method: "cash";

  @ApiProperty({ type: "integer", example: 2000, minimum: 0, maximum: 2_000_000_000, description: "Amount tendered in Malaysian sen" })
  @IsInt()
  @Min(0)
  @Max(2_000_000_000)
  tenderedSen: number;
}

export class CreateSaleDto {
  @ApiProperty({ example: "checkout-synthetic-001", description: "Durable client-generated checkout identifier" })
  @IsString()
  @Matches(/^[A-Za-z0-9_-]{1,128}$/)
  checkoutId: string;

  @ApiProperty({ example: "shift-synthetic-001" })
  @IsString()
  @Length(1, 100)
  shiftId: string;

  @ApiProperty({ type: [SaleItemDto], minItems: 1, maxItems: 100 })
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(100)
  @IsObject({ each: true })
  @ValidateNested({ each: true })
  @Type(() => SaleItemDto)
  items: SaleItemDto[];

  @ApiProperty({ type: CashPaymentDto })
  @IsDefined()
  @IsObject()
  @ValidateNested()
  @Type(() => CashPaymentDto)
  payment: CashPaymentDto;
}

export class SaleModifierResponseDto {
  @ApiProperty()
  id: string;

  @ApiProperty()
  name: string;

  @ApiProperty({ type: "integer" })
  priceSen: number;
}

export class SaleReceiptLineResponseDto {
  @ApiProperty({ type: "integer" })
  lineNumber: number;

  @ApiProperty()
  productId: string;

  @ApiProperty()
  name: string;

  @ApiProperty({ type: "integer" })
  quantity: number;

  @ApiProperty({ type: "integer", description: "Base price plus selected modifiers, in integer sen" })
  unitPriceSen: number;

  @ApiProperty({ type: [SaleModifierResponseDto] })
  modifiers: SaleModifierResponseDto[];

  @ApiProperty({ type: "integer" })
  lineTotalSen: number;
}

export class SaleResponseDto {
  @ApiProperty({ format: "uuid" })
  saleId: string;

  @ApiProperty({ format: "uuid" })
  receiptId: string;

  @ApiProperty({ format: "uuid" })
  orderId: string;

  @ApiProperty({ description: "Installation-local human-readable order number" })
  orderNumber: string;

  @ApiProperty({ format: "date", example: "2026-12-19", description: "Kuala Lumpur business date" })
  businessDate: string;

  @ApiProperty({ type: "integer", description: "Server-calculated total in integer sen" })
  totalSen: number;

  @ApiProperty({ type: "integer" })
  tenderedSen: number;

  @ApiProperty({ type: "integer" })
  changeSen: number;

  @ApiProperty({ enum: ["paid"] })
  status: string;

  @ApiProperty({ type: [SaleReceiptLineResponseDto] })
  lines: SaleReceiptLineResponseDto[];
}
